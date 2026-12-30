from common import *
import base64, signal, shutil


def node(js, arg=None):
    r = run(
        [
            "node",
            "-e",
            "const {controls,score,fixture}=require('./scripts/pointing'),fs=require('fs');"
            + js,
        ],
        O,
        input=json.dumps(arg),
    )
    if r["code"]:
        raise RuntimeError(r)
    return json.loads(r["stdout"])


controls = node("console.log(JSON.stringify(controls))")


def score(rows):
    return node(
        """console.log(JSON.stringify(JSON.parse(fs.readFileSync(0)).map(({screen,point})=>{
    let [,target,box]=controls.find(c=>c[0]===screen), png=fs.readFileSync(fixture(screen)), s=score(png,box,point);
    let [l,t,r,b]=box,{x,y}=s;
    return {screen,target,box,point,...s,center_error_px:point?Math.hypot(x-(l+r)/2,y-(t+b)/2):null,box_error_px:point?Math.hypot(Math.max(l-x,0,x-r),Math.max(t-y,0,y-b)):null}
    })))""",
        rows,
    )


def summarize(rows):
    scored = score(rows)
    return dict(
        hits=sum(s["hit"] for s in scored),
        ms=stats([r["ms"] for r in rows]),
        scores=scored,
        raw=rows,
    )


d = dict(
    meta=meta(),
    published=run(["node", "scripts/results.js"], O),
    historical={},
)
root = O / "docs/benchmarks"
for path in sorted(root.glob("*.jsonl")):
    rows = [json.loads(l) for l in path.read_text().splitlines() if l]
    if path.stem == "gemini":
        d["gemini"] = rows
    if len(rows) == 8 and all("screen" in r and "point" in r for r in rows[1:]):
        d["historical"][path.stem] = dict(setup=rows[0], **summarize(rows[1:]))
cmd = [
    "claude",
    "-p",
    "--model",
    "haiku",
    "--tools",
    "",
    "--strict-mcp-config",
    "--setting-sources",
    "",
    "--no-session-persistence",
    "--input-format",
    "stream-json",
    "--output-format",
    "stream-json",
    "--verbose",
]

previous = json.loads((R / "pointing_h2h.json").read_text())
cold = previous.get("runs", {}).get("cold_png")
if not cold:
    cold = dict(previous["haiku"], meta=previous["meta"], cmd=previous["cmd"],
                method=previous["method"])
cold["model"] = "claude-cli:haiku"
d["runs"] = {"cold_png": cold}
d["method"] = (
    "Direct CLI adapters, same normalized prompt. Original Opensky score on original PNG bytes. "
    "Haiku uses one session per encoding, with a text warmup excluded from fixture stats. Timed from request write "
    "through result, excluding image conversion. JPEG via macOS sips quality 70, long edge capped "
    "at 1280 (all fixtures smaller). Codex includes fresh process launch and exit. "
    "Claude usage is per turn, total_cost_usd is cumulative. Totals exclude warmup. Null cost or tokens means unreported. Gemini lacks points."
)
for baseline in d["historical"].values():
    baseline.update(tokens=None, reported_usd=None)

codex = ["codex", "exec", "--json", "--skip-git-repo-check", "--ephemeral",
         "-s", "read-only", "-m", "gpt-6-luna", "-c", 'model_reasoning_effort="low"', "-i"]

def ask(proc, content):
    payload = dict(type="user", message=dict(role="user", content=content))
    data = json.dumps(payload) + "\n"
    start = time.perf_counter()
    proc.stdin.write(data)
    proc.stdin.flush()
    signal.alarm(120)
    try:
        for line in proc.stdout:
            event = json.loads(line)
            if event["type"] == "result":
                if event.get("is_error"):
                    raise RuntimeError(event.get("result"))
                return dict(ms=(time.perf_counter()-start)*1000,
                            **{k:event.get(k) for k in
                               ("result","usage","total_cost_usd","modelUsage")})
        raise RuntimeError("Claude exited before result")
    finally:
        signal.alarm(0)

def timeout(*_):
    raise TimeoutError("Claude response timeout")

signal.signal(signal.SIGALRM, timeout)

def probe(name, home, env):
    rows = []
    jpeg = name.endswith("jpeg")
    proc = None
    info = dict(cmd=cmd if name.startswith("warm") else codex + ["<PNG>", "-"])
    try:
        if name.startswith("warm"):
            proc = sp.Popen(cmd, cwd=home, env=env, stdin=sp.PIPE, stdout=sp.PIPE, text=True)
            info["warmup"] = ask(proc, [dict(type="text",text="Reply only OK.")])
        for screen, target, _ in controls:
            path = root / "screenshots" / (screen + ".png")
            prompt = f"Locate the center of the {target} in this screenshot. Return only [x,y] normalized to 0–1000 on each axis, origin top left."
            if jpeg:
                out = home / (screen + ".jpg")
                sp.run(["sips","-s","format","jpeg","-s","formatOptions","70",str(path),"--out",str(out)],
                       stdout=sp.DEVNULL,check=True)
                path = out
            data = path.read_bytes()
            if proc:
                source = dict(type="base64", media_type="image/jpeg" if jpeg else "image/png",
                              data=base64.b64encode(data).decode())
                row = ask(proc, [dict(type="image",source=source),dict(type="text",text=prompt)])
            else:
                start = time.perf_counter()
                r = run(codex+[str(path),"-"],home,env=env,input=prompt+"\n",timeout=180)
                elapsed = (time.perf_counter()-start)*1000
                if r["code"]:
                    raise RuntimeError(r["stderr"][-700:],r["stdout"][-500:])
                events = [json.loads(line) for line in r["stdout"].splitlines()]
                messages = [e["item"]["text"] for e in events if e["type"]=="item.completed"
                            and e["item"]["type"]=="agent_message"]
                row = dict(ms=elapsed,result=messages[-1] if messages else "",
                           usage=next((e["usage"] for e in events if e["type"]=="turn.completed"),None))
            m = re.search(r"\[\s*(\d+)\s*,\s*(\d+)\s*\]",row["result"])
            row.update(screen=screen,prompt=prompt,sha256=hashlib.sha256(data).hexdigest(),
                       point=list(map(int,m.groups())) if m else None)
            rows.append(row)
            print(name,screen,row["point"],round(row["ms"]),row.get("total_cost_usd"),flush=True)
    finally:
        if proc:
            proc.stdin.close()
            try:
                proc.wait(timeout=10)
            except sp.TimeoutExpired:
                proc.kill()
                proc.wait()
    result = dict(**info,**summarize(rows))
    result["model"] = "claude-cli:haiku" if proc else "codex-cli:gpt-6-luna"
    result["tokens"] = {k:sum(r["usage"][k] for r in rows) for k,v in (rows[0]["usage"] or {}).items()
                        if type(v) is int} or None
    result["reported_usd"] = (rows[-1]["total_cost_usd"] - info["warmup"]["total_cost_usd"]
                              if proc else None)
    d["runs"][name] = result
    save("pointing_h2h",d)

with tempfile.TemporaryDirectory() as tmp:
    home = Path(tmp)
    for folder in (".claude",".codex",".opencode",".local",".config"):
        (home / folder).symlink_to(Path.home() / folder)
    # macOS resolves Claude CLI login through the keychain under HOME.
    (home / "Library").mkdir()
    (home / "Library/Keychains").symlink_to(Path.home() / "Library/Keychains")
    if (Path.home() / ".claude.json").exists():
        shutil.copy2(Path.home() / ".claude.json", home / ".claude.json")
    env = dict(os.environ,HOME=tmp)
    work = home / "work"
    work.mkdir()
    for name in ("warm_png","warm_jpeg","codex_png"):
        probe(name,work,env)
