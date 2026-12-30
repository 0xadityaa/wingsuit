"""Run each track with python3 -B from the checkout. Requires macOS, a built
dist/wingsuit, ~/.blood/bin/blood, Python 3.12, Node 22 and (track 4) a signed-in
Claude and Codex CLIs. Track 4 sends public fixtures to both and may incur charges.

Set up fresh peer directories with:
mkdir -p /tmp/h2h-peers
cd /tmp/h2h-peers
git clone https://github.com/walidboulanouar/freefall
git -C freefall checkout 548a00995765f6f5c8c3d8b6a3b9ddf98026ba88
git clone https://github.com/saadkamal/opensky
git -C opensky checkout ab4f793fb03511b06a722cbc26268b79dd7d8322
python3 -m venv freefall/.venv
freefall/.venv/bin/pip install -e ./freefall

For disk comparisons use shallow clones at these commits like the baseline.
No npm install needed. Each run overwrites its named receipt.
"""

import hashlib, json, math, os, platform, re, socket, statistics, subprocess as sp, tempfile, time
from pathlib import Path

B = Path(__file__).resolve().parent
W = B.parents[1]
R = W / "bench/results/h2h"
R.mkdir(parents=True, exist_ok=True)
F = Path("/tmp/h2h-peers/freefall")
O = F.parent / "opensky"
P = str(F / ".venv/bin/python")
A = str(W / "dist/wingsuit")


def run(cmd, cwd=W, **kw):
    p = sp.run(cmd, cwd=cwd, text=True, capture_output=True, **kw)
    return dict(cmd=cmd, code=p.returncode, stdout=p.stdout, stderr=p.stderr)


def save(name, data):
    (R / (name + ".json")).write_text(
        json.dumps(data, indent=2, ensure_ascii=False) + "\n"
    )


def meta():
    return dict(
        date=time.strftime("%FT%T%z"),
        mac=platform.platform(),
        chip=run(["sysctl", "-n", "machdep.cpu.brand_string"])["stdout"].strip(),
        peer_shas={
            d.name: run(["git", "rev-parse", "HEAD"], d)["stdout"].strip()
            for d in [F, O]
        },
        binary_bytes=Path(A).stat().st_size,
        binary_sha256=hashlib.sha256(Path(A).read_bytes()).hexdigest(),
        python=run([P, "-V"])["stdout"],
        node=run(["node", "-v"])["stdout"],
    )


def stats(xs):
    if xs:
        return dict(
            n=len(xs),
            min=min(xs),
            p50=statistics.median(xs),
            p95=sorted(xs)[math.ceil(0.95 * len(xs)) - 1],
            max=max(xs),
        )


def port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def ff(args):
    with tempfile.TemporaryDirectory(dir=F) as t:
        r = run(
            [
                P,
                "scripts/bench_speed.py",
                *args.split(),
                "--runs",
                "20",
                "--scratch",
                t,
                "--port",
                str(port()),
            ],
            F,
        )
        r["report"] = [json.loads(f.read_text()) for f in Path(t).glob("*result*.json")]
        return r


def wing(suite, *args, publish=False):
    with tempfile.TemporaryDirectory(dir=R) as t:
        out = R.parent / "v2-blood" / (suite + ".json") if publish else Path(t) / "out.json"
        r = run(
            [A, "bench", "--suite", suite, *args, "--out", str(out)],
            env=dict(os.environ, HOME=t),
        )
        if r["code"]:
            raise RuntimeError(r)
        if out.exists():
            r["report"] = json.loads(out.read_text())
        return r


def peer_stats(xs):
    # Same linear interpolation as Freefall's pct().
    if not xs:
        return None
    s = sorted(xs)

    def pct(p):
        n = (len(s) - 1) * p
        return s[int(n)] + (n - int(n)) * (s[math.ceil(n)] - s[int(n)])

    return dict(
        n=len(xs), p50=pct(0.5), p90=pct(0.9), p95=pct(0.95), min=s[0], max=s[-1]
    )


def summarize_engine(d):
    d["method"] += (
        " Freefall uses linear percentiles with default client delays in scenarios and zero client delays in strict_scenarios. Other p95 nearest rank. Guard measures needsReview only. Workflow includes validation and disk save."
    )
    for report in d["freefall"]["report"]:
        d["scenarios"] = {}
        for name, rows in report["results"].items():
            timings = {
                k: peer_stats([r[k] for r in rows if r[k] is not None])
                for k in [
                    "endpoint_ms",
                    "feedback_ms",
                    "pointer_ms",
                    "action_ms",
                    "answer_ms",
                    "done_ms",
                ]
            }
            d["scenarios"][name] = dict(
                **timings,
                planner_turns=statistics.mean(r["planner_turns"] for r in rows),
                model_frames=statistics.mean(r["model_frames"] for r in rows),
                success=sum(r["ok"] for r in rows),
            )
    groups = {}
    for row in d["wingsuit"].get("report", {}).get("records", []):
        label = row["mode"] + "/" + row["task"]
        if row["task"] == "voice":
            label += "/" + str(row["asr_ms"])
        groups.setdefault(label, []).append(row)
    d["wing_groups"] = {
        k: dict(
            ms=stats([r["wallMs"] for r in rows]),
            success=sum(r["success"] for r in rows),
        )
        for k, rows in groups.items()
    }


def launch_totals(d):
    for report in d["launch"]["report"]:
        d["launch_ms"] = {
            k: peer_stats(
                [r[k] for r in report["results"]["launch"] if r.get(k) != None]
            )
            for k in ["listening_ms", "session_ms", "ready_ms"]
        }


def microbench(d):
    with tempfile.TemporaryDirectory(dir=O) as t:
        d["micro"] = run(
            [
                "node",
                "-e",
                """
    const {needsReview}=require('./app/controls/guard'),{workflow}=require('./app/workflows');
    (async()=>{for(let i=0;i<20;i++){
    const directory=require('fs').mkdtempSync(process.argv[1]+'/trial')
    let start=process.hrtime.bigint()
    let review=needsReview({action:'click',text:'Next'})
    let guard_us=Number(process.hrtime.bigint()-start)/1000
    start=process.hrtime.bigint()
    let result=await workflow('save workflow advance ["expect selected Page 1","click Next","wait for selected Page 2"]',{directory})
    console.log(JSON.stringify({guard_us,review,workflow_save_us:Number(process.hrtime.bigint()-start)/1000,result}))
    }})()""",
                t,
            ],
            O,
        )
        samples = list(map(json.loads, d["micro"]["stdout"].splitlines()))
        for k in ["guard_us", "workflow_save_us"]:
            d[k] = stats([r[k] for r in samples])
