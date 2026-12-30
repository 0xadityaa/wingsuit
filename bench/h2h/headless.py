"""Python 3.12 with peer imports available, Node and Blood. No GUI or driver."""

import json, shutil, sys, tempfile
from pathlib import Path
from common import W, F, O, S, T, meta, run, sanitized_json

sys.dont_write_bytecode = True
sys.path[:0] = [str(F / "src"), str(T / "bridge"), str(T / "qa/replay")]


def emit(scores):
    data = meta()
    data.update(
        source=run(["git", "rev-parse", "HEAD"])["stdout"].strip(),
        method="Blood source probe in scratch workspace. Binary hash for provenance only.",
        scores=scores,
    )
    print(sanitized_json(data))


def node(code, rows):
    r = run(
        [
            "node",
            "-e",
            'const rows=JSON.parse(require("fs").readFileSync(0,"utf8"));' + code,
        ],
        O,
        input=json.dumps(rows),
    )
    if r["code"]:
        raise RuntimeError(r["stderr"])
    return json.loads(r["stdout"])


def quote(x):
    return json.dumps(x, ensure_ascii=False).replace("$", "$$")


def probe(body, helpers="", files=None):
    with tempfile.TemporaryDirectory() as tmp:
        t = Path(tmp)
        for name in ("workspace.blood", "package.lock"):
            shutil.copy2(W / name, t)
        shutil.copytree(W / "pkg", t / "pkg")
        cli = t / "pkg/cli"
        for path in cli.glob("*.blood"):
            if path.name != "package.blood":
                path.unlink()
        (cli / "main.blood").write_text(
            "namespace cli\n"
            + helpers
            + "\npub fn main() -> u8 needs { std.sys.Stdio, std.sys.Clock, std.sys.Fs } {\n"
            + body
            + "\n0u8\n}\n"
        )
        for name, buf in (files or {}).items():
            (t / name).write_bytes(buf)
        blood = shutil.which("blood") or str(Path.home() / ".blood/bin/blood")
        for cmd in (
            [
                blood,
                "--db",
                str(t / "db"),
                "build",
                "cli.main",
                "--release",
                "-o",
                "probe",
            ],
            ["./probe"],
        ):
            r = run(cmd, t)
            if r["code"]:
                raise RuntimeError((r["stderr"] + r["stdout"])[:1400])
        return r["stderr"].splitlines()
