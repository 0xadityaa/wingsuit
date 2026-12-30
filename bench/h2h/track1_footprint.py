from common import *
import http.client, signal


def measure(cmd, cwd, server=False):
    rows = []
    with tempfile.TemporaryDirectory(dir=R) as home:
        for i in range(20):
            addr = port()
            args = ["/usr/bin/time", "-l", *cmd] + (
                ["--port", str(addr)] if server else []
            )
            start = time.perf_counter()
            p = sp.Popen(
                args,
                cwd=cwd,
                env=dict(os.environ, HOME=home),
                stdout=sp.PIPE,
                stderr=sp.PIPE,
                text=True,
            )
            error = None
            if server:
                while time.perf_counter() - start < 5 and p.poll() is None:
                    c = http.client.HTTPConnection("127.0.0.1", addr, timeout=0.2)
                    try:
                        status = c.request("GET", "/health") or c.getresponse().status
                        if status == 200:
                            break
                        error = str(status)
                    except OSError as e:
                        error = str(e)
                    finally:
                        c.close()
                    time.sleep(0.0005)
                else:
                    raise RuntimeError(error, p.poll())
                elapsed = time.perf_counter() - start
                os.kill(
                    int(sp.check_output(["pgrep", "-P", str(p.pid)])), signal.SIGTERM
                )
            out, err = p.communicate(timeout=15)
            if not server:
                elapsed = time.perf_counter() - start
            rss = re.search(r"(\d+)\s+maximum resident set size", err)
            rows.append(
                dict(
                    ms=elapsed * 1000,
                    rss_MiB=int(rss[1]) / 2**20 if rss else None,
                    stdout=out,
                    stderr=err,
                    exit=p.returncode,
                    cmd=args,
                )
            )
    return dict(
        ms=stats([x["ms"] for x in rows]),
        rss_MiB=stats([x["rss_MiB"] for x in rows if x["rss_MiB"]]),
        raw=rows,
    )


d = dict(
    meta=meta(),
    method="Fresh processes, warm filesystem permitted, includes time wrapper. p95 nearest rank. Body timed to HTTP 200 then child SIGTERM. du -sk allocated MiB inclusive of .git and nested dependencies. No packaged apps or system runtimes.",
    disk_MiB={
        str(f): int(sp.check_output(["du", "-sk", f]).split()[0]) / 1024
        if f.exists()
        else None
        for f in [Path(A), F, F / ".venv", O, O / "node_modules"]
    },
)
for name, cmd, cwd in [
    ("version", [A, "--version"], W),
    ("demo", [A, "demo"], W),
    ("body", [A, "body-server"], W),
    ("freefall_help", [P, "-m", "freefall", "--help"], F),
    ("opensky_module", ["node", "app/headless/cli.js", "--help"], O),
    (
        "opensky_help",
        [
            "node",
            "-e",
            "require('./app/headless/cli').main({argv:['--help']}).then(c=>process.exitCode=c)",
        ],
        O,
    ),
    ("desktop", ["node", "scripts/desktop-bench.js"], O),
]:
    d[name] = measure(cmd, cwd, name == "body")
    print(
        name, d[name]["ms"], d[name]["rss_MiB"], d[name]["raw"][0]["exit"], flush=True
    )
    save("footprint", d)
d["launch"] = ff("--launch")
print(d["launch"]["stdout"][-450:], d["launch"]["stderr"][-400:])
launch_totals(d)
save("footprint", d)
