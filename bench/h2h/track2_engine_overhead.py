from common import *

d = dict(
    meta=meta(),
    method="Freefall simulator wall time with zero model and endpoint delay settings. Freefall reports relative to nominal speech end, so early completion can be negative (including strict scroll). Even strict includes transport, audio streaming and simulator logic. Wingsuit native-wall excludes those stages. Opensky process wall includes all 20 fixtures. Wingsuit simulated except vision and native-wall rows.",
)
d["wingsuit"] = wing("speed", "--runs", "20", publish=True)
args = "--endpoint release:0 --stt-ms 0 --ttft-ms 0 --decide-ms 0 --jitter 0"
d["freefall"] = ff(args)
d["freefall_strict"] = ff(args + " --exec-ms 0 --render-ms 0 --ax-ms 0")
for key in ("freefall", "freefall_strict"):
    if d[key]["code"] or not d[key]["report"]:
        raise RuntimeError(d[key])
d["desktop"] = []
for i in range(20):
    start = time.perf_counter()
    r = run(["node", "scripts/desktop-bench.js"], O)
    r["ms"] = (time.perf_counter() - start) * 1000
    d["desktop"].append(r)
d["desktop_ms"] = stats([x["ms"] for x in d["desktop"]])
microbench(d)
summarize_engine(d)
strict = dict(method="", freefall=d["freefall_strict"], wingsuit={})
summarize_engine(strict)
d["strict_scenarios"] = strict["scenarios"]
save("engine_overhead", d)
