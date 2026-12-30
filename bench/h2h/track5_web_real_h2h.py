"""Track 5: real models on real pages, in headless Chrome only.

    python3 -B bench/h2h/track5_web_real_h2h.py hangar   # 5A -> bench/results/h2h/hangar_local.json
    python3 -B bench/h2h/track5_web_real_h2h.py web      # 5B -> bench/results/h2h/web_h2h.json
    python3 -B bench/h2h/track5_web_real_h2h.py peers    # 5C -> bench/results/h2h/web_h2h.json

Needs macOS, Google Chrome, a built dist/wingsuit, Python 3.12 with `websockets`, Node 22, signed-in
`claude` and `codex` CLIs, and the peer checkouts described in common.py. Uses the plans behind those
CLIs and may incur charges. Each command replaces its own part of the receipt.

What keeps this off the person's own desktop and files:
- Chrome is headless with a throwaway profile, and only the process started here is stopped.
- HOME is a temporary folder that links to the CLI settings folders, so ~/.wingsuit is not used.
  The Claude CLI finds its sign-in in the login keychain only under the real HOME, so a shim
  earlier in PATH gives that one child its usual HOME back.
- Nothing here takes a screenshot of the Mac or sends it input. Opensky's screen and input layers
  are replaced by the headless page, and its `open` action is refused.
"""

import argparse, contextlib, functools, http.server, json, os, pty, re, shutil, signal, socket
import statistics, subprocess as sp, tempfile, threading, time, urllib.parse, urllib.request
from pathlib import Path

from websockets.sync.client import connect

from common import A, F, O, P, W, R, meta, save, stats

CDP, HTTP = 19315, 18775
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
REAL_HOME = os.environ["HOME"]
HAIKU, LUNA = "claude-cli:haiku", "codex-cli:gpt-6-luna"


# Isolation ------------------------------------------------------------------------------------


def make_home(root, name):
    home = Path(root) / name
    home.mkdir()
    for d in (".claude", ".codex", ".opencode", ".local", ".config"):
        if (Path(REAL_HOME) / d).exists():
            (home / d).symlink_to(Path(REAL_HOME) / d)
    return home


def make_env(root, home):
    shims = Path(root) / "bin"
    if not shims.exists():
        shims.mkdir()
        shim = shims / "claude"
        shim.write_text(f'#!/bin/sh\nHOME="{REAL_HOME}" exec "{shutil.which("claude")}" "$@"\n')
        shim.chmod(0o755)
    # Started from inside a Claude Code session, CLAUDE_CODE_ENABLE_CFC would give the planner the Claude in Chrome
    # tools, `--tools ""` or not. Those reach the person's own browser.
    env = {k: v for k, v in os.environ.items()
           if not k.endswith("_API_KEY") and not k.startswith(("WINGSUIT_", "CLAUDE", "ANTHROPIC_", "T3CODE_"))}
    return dict(env, HOME=str(home), PATH=f"{shims}:{env['PATH']}")


def check_no_tools(root):
    """Stop unless the Claude CLI, started as Wingsuit starts it, has no tools at all."""
    p = sp.run(["claude", "-p", "--model", "haiku", "--output-format", "stream-json", "--verbose", "--system-prompt", "Reply ok",
                "--tools", "", "--strict-mcp-config", "--setting-sources", "", "--no-session-persistence", "ok"],
               cwd="/tmp", env=make_env(root, make_home(root, "check")), stdin=sp.DEVNULL, text=True, capture_output=True, timeout=60)
    init = next(json.loads(x) for x in p.stdout.splitlines() if '"subtype":"init"' in x)
    if init["tools"] or init["mcp_servers"]:
        raise SystemExit(f"the planner would have tools: {init['tools']}")
    return dict(tools=[], mcp_servers=[], claude=init.get("claude_code_version"), model=init.get("model"))


def is_open(port):
    with socket.socket() as s:
        s.settimeout(0.3)
        return s.connect_ex(("127.0.0.1", port)) == 0


@contextlib.contextmanager
def chrome(root):
    if is_open(CDP):
        raise SystemExit(f"port {CDP} is in use")
    p = sp.Popen(
        [CHROME, "--headless=new", "--disable-gpu", "--no-first-run", "--no-default-browser-check",
         f"--remote-debugging-port={CDP}", f"--user-data-dir={root}/chrome", "--window-size=1280,760", "about:blank"],
        stdout=sp.DEVNULL, stderr=sp.DEVNULL, start_new_session=True,
    )
    try:
        for _ in range(100):
            if is_open(CDP):
                break
            time.sleep(0.1)
        else:
            raise RuntimeError("Chrome did not start")
        yield
    finally:
        with contextlib.suppress(ProcessLookupError):
            os.killpg(p.pid, signal.SIGTERM)
        try:
            p.wait(10)
        except sp.TimeoutExpired:
            os.killpg(p.pid, signal.SIGKILL)
            p.wait()


@contextlib.contextmanager
def fixtures():
    class Quiet(http.server.SimpleHTTPRequestHandler):
        def log_message(self, *_):
            pass

    srv = http.server.ThreadingHTTPServer(
        ("127.0.0.1", HTTP), functools.partial(Quiet, directory=str(W / "bench/fixtures"))
    )
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        yield
    finally:
        srv.shutdown()
        srv.server_close()


@contextlib.contextmanager
def workspace():
    # Under /tmp because a control socket path must fit in 104 bytes.
    root = tempfile.mkdtemp(prefix="ws-t5-", dir="/tmp")
    try:
        with chrome(root):
            yield root
    finally:
        shutil.rmtree(root, ignore_errors=True)


# The page -------------------------------------------------------------------------------------


def targets():
    with urllib.request.urlopen(f"http://127.0.0.1:{CDP}/json", timeout=10) as r:
        return [t for t in json.load(r) if t["type"] == "page"]


class Page:
    def __enter__(self):
        self.ws = connect(targets()[0]["webSocketDebuggerUrl"], max_size=None)
        self.n = 0
        return self

    def __exit__(self, *_):
        self.ws.close()

    def call(self, method, **params):
        self.n += 1
        self.ws.send(json.dumps(dict(id=self.n, method=method, params=params)))
        while True:
            m = json.loads(self.ws.recv(timeout=30))
            if m.get("id") == self.n:
                if "error" in m:
                    raise RuntimeError(f"{method}: {m['error']}")
                return m["result"]

    def js(self, code):
        r = self.call("Runtime.evaluate", expression=code, returnByValue=True, awaitPromise=True)
        if "exceptionDetails" in r:
            raise RuntimeError(json.dumps(r["exceptionDetails"])[:500])
        return r["result"].get("value")

    def goto(self, url):
        self.call("Page.navigate", url=url)
        for _ in range(300):
            time.sleep(0.1)
            with contextlib.suppress(Exception):
                if self.js("location.href!=='about:blank' && document.readyState==='complete'"):
                    return
        raise RuntimeError(f"{url} did not load")


def reset(url):
    """One tab, no cookies or storage, then `url`."""
    for t in targets()[1:]:
        urllib.request.urlopen(f"http://127.0.0.1:{CDP}/json/close/{t['id']}", timeout=10).read()
    with Page() as p:
        p.call("Network.clearBrowserCookies")
        p.call("Storage.clearDataForOrigin", origin="{0.scheme}://{0.netloc}".format(urllib.parse.urlsplit(url)),
               storageTypes="all")
        p.goto(url)
        if "todomvc" in url:
            p.js("localStorage.clear(); location.reload()")
            time.sleep(0.5)
            p.goto(url)
        time.sleep(0.5)


# 5A -------------------------------------------------------------------------------------------


def hangar_run(root, exe, model, modes, tasks=None):
    out = Path(root) / "out.json"
    out.unlink(missing_ok=True)
    cmd = [exe, "bench", "--suite", "hangar", "--models", model, "--modes", ",".join(modes), "--cdp", str(CDP),
           "--fixture-url", f"http://127.0.0.1:{HTTP}/hangar.html", "--out", str(out), "--verbose"]
    if tasks:
        cmd += ["--tasks", ",".join(tasks)]
    home = Path(root) / "hangar"
    if not home.exists():
        make_home(root, "hangar")
    p = sp.run(cmd, cwd=W, env=make_env(root, home), text=True, capture_output=True, timeout=3600)
    shown = ["dist/wingsuit" if x == exe else "OUT" if x == str(out) else x for x in cmd]
    return dict(cmd=shown, code=p.returncode, stdout=p.stdout, stderr=p.stderr,
                report=json.loads(out.read_text()) if out.exists() else None)


def hangar_summary(report):
    res = {}
    for r in report["records"] if report else []:
        res.setdefault(r["mode"], []).append(r)
    return {
        mode: dict(
            passed=sum(r["success"] for r in rs), total=len(rs), wall_ms=stats([r["wallMs"] for r in rs]),
            input=sum(r["input"] for r in rs), cached_input=sum(r["cachedInput"] for r in rs),
            output=sum(r["output"] for r in rs), cost_usd=sum(r["costUSD"] for r in rs),
            failures=[{k: r[k] for k in ("task", "outcome", "why", "steps", "turns", "wallMs")}
                      for r in rs if not r["success"]],
        )
        for mode, rs in res.items()
    }


def hangar():
    info = meta()
    with workspace() as root, fixtures():
        info["planner_check"] = check_no_tools(root)
        exe = shutil.copy2(A, f"{root}/wingsuit")  # a rebuild meanwhile cannot change the binary under test
        full = hangar_run(root, exe, HAIKU, ["classic", "wingsuit", "replay"])
        codex = hangar_run(root, exe, LUNA, ["wingsuit"], ["contact", "shipping"])
    save("hangar_local", dict(
        meta=info,
        notes="Offline controlled fixture bench/fixtures/hangar.html served on 127.0.0.1, local headless Chrome. "
              "One run per task and mode. Approvals are automatic in this suite. Replay repeats the last "
              "passing run of the same task. costUSD is what the Claude CLI reported at list price. A Codex plan "
              "reports no cost, so 0 there means unknown, not free.",
        summary=hangar_summary(full["report"]), full=full,
        excluded_runs=json.loads((R / "hangar_local.json").read_text()).get("excluded_runs", []) if (R / "hangar_local.json").exists() else [],
        codex_spot_check=dict(summary=hangar_summary(codex["report"]), **codex),
    ))
    print(json.dumps(dict(haiku=hangar_summary(full["report"]), codex=hangar_summary(codex["report"])), indent=1))


# 5B -------------------------------------------------------------------------------------------


def norm(s):
    return re.sub(r"[^a-z0-9]+", " ", (s or "").lower().replace("&", " and ")).strip()


def check_github(s, said):
    return {"BENCHMARKS.md is open": s["url"].split("#")[0].split("?")[0].endswith("/BENCHMARKS.md"),
            "score reported (118/125 or 94.4%)": bool(re.search(r"118\s*(/|of|out of)\s*125|94\.4", said)),
            "MIT reported": bool(re.search(r"\bMIT\b", said))}


def check_todomvc(s, said):
    return {"three todos, first one done": s["stored"] == [["Ship Blood v2", True], ["Benchmark MiniWoB++", False],
                                                          ["Publish MIT repo", False]],
            "Active filter": s["url"].endswith("#/active") and s["filter"] == "Active",
            "two shown": s["shown"] == ["Benchmark MiniWoB++", "Publish MIT repo"]}


def check_hn(s, said):
    return {"Show HN is open": urllib.parse.urlsplit(s["url"]).path == "/show",
            "title reported": bool(s["title"]) and norm(re.sub(r"^Show HN:", "", s["title"])) in norm(said),
            "points reported": bool(s["points"]) and s["points"] in re.findall(r"\d+", said)}


def check_wiki(s, said):
    return {"article is open": s["url"].split("#")[0].endswith("/wiki/Alan_Turing"), "1912 reported": "1912" in said}


def check_webform(s, said):
    q = urllib.parse.parse_qs(urllib.parse.urlsplit(s["url"]).query)
    return {"Form submitted": s["h1"] == "Form submitted" and s["message"] == "Received!",
            "text": q.get("my-text") == ["Ada Lovelace"],
            "textarea": q.get("my-textarea") == ["Ship Wingsuit v2 in Blood"],
            "select Two": q.get("my-select") == ["2"],
            "both checkboxes on": q.get("my-check") == ["on", "on"]}


TASKS = {
    "github": dict(
        url="https://github.com/0xadityaa/wingsuit", check=check_github, state="{}",
        prompt="On this GitHub repository page, click BENCHMARKS.md, then report the MiniWoB++ score and the repository's license."),
    "todomvc": dict(
        url="https://demo.playwright.dev/todomvc/", check=check_todomvc,
        state="""{stored:JSON.parse(localStorage.getItem('react-todos')||'[]').map(t=>[t.title,t.completed]),
                  filter:document.querySelector('.filters .selected')?.innerText,
                  shown:[...document.querySelectorAll('.todo-list li label')].map(x=>x.innerText)}""",
        prompt='Add three todos: "Ship Blood v2", "Benchmark MiniWoB++" and "Publish MIT repo". Mark the first one done, then click the Active filter.'),
    "hn": dict(
        url="https://news.ycombinator.com", check=check_hn,
        state="""{title:document.querySelector('.athing .titleline > a')?.innerText,
                  points:document.querySelector('.athing + tr .score')?.innerText.match(/\\d+/)?.[0]}""",
        prompt='Click "show" in the top bar to open Show HN, then report the title and points of the number 1 post.'),
    "wiki": dict(
        url="https://en.wikipedia.org/wiki/Main_Page", check=check_wiki, state="{}",
        prompt='Search Wikipedia for "Alan Turing", open the article, and report the year Alan Turing was born.'),
    "webform": dict(
        url="https://www.selenium.dev/selenium/web/web-form.html", check=check_webform,
        state="{h1:document.querySelector('h1')?.innerText,message:document.querySelector('#message')?.innerText}",
        prompt='Fill Text input with "Ada Lovelace" and Textarea with "Ship Wingsuit v2 in Blood", select "Two" in the select dropdown, tick Default checkbox, and click Submit.'),
}

# Actions the task itself asks for on a public demo or search page. Anything else is declined.
MAY_APPROVE = {"todomvc", "webform", "wiki"}


def run_wingsuit(exe, task, mode, model, extra, env, root):
    t = TASKS[task]
    row = dict(task=task, mode=mode, model=model, url=t["url"], ok=False)
    trace = Path(root) / "trace.jsonl"
    trace.unlink(missing_ok=True)
    args = ["run", t["prompt"], "--cdp", str(CDP), "--model", model, *extra]
    row["cmd"] = ["dist/wingsuit", *args]
    try:
        reset(t["url"])
    except Exception as e:
        return dict(row, error=f"page setup: {e!r}")
    # Approvals are read from a terminal, so give it one and answer there.
    master, slave = pty.openpty()
    asked, log = [], []
    t0 = time.monotonic()
    p = sp.Popen([exe, *args, "--trace", str(trace)], cwd=root, env=env, stdin=slave, stdout=sp.PIPE,
                 stderr=sp.PIPE, text=True, start_new_session=True)
    os.close(slave)
    timer = threading.Timer(240, lambda: os.killpg(p.pid, signal.SIGKILL))
    timer.start()

    def watch():
        for line in p.stderr:
            log.append(line.rstrip("\n"))
            if "type y and Return" in line:
                yes = task in MAY_APPROVE
                asked.append(dict(action=next((x.strip() for x in reversed(log) if "APPROVAL NEEDED" in x), ""), approved=yes))
                os.write(master, b"y\n" if yes else b"n\n")

    w = threading.Thread(target=watch)
    w.start()
    try:
        out = p.stdout.read()
        code = p.wait()
        row["process_ms"] = round((time.monotonic() - t0) * 1000, 1)
        w.join()
    finally:
        timer.cancel()
        os.close(master)
    row.update(exit=code, stdout=out, log=log, approvals=asked)
    if trace.exists():
        lines = [json.loads(x) for x in trace.read_text().splitlines() if x.strip()]
        s = lines[-1]
        u = s["usage"]
        row.update(outcome=s["outcome"], source=s["source"], turns=s["turns"], actions=s["actions"], wall_ms=s["wall_ms"],
                   input=u["input"], cached_input=u["cached_input"], output=u["output"],
                   cost_usd=0.0 if s["turns"] == 0 else (u["cost_usd"] or None), usage=u, spans=lines[:-1])
    try:
        time.sleep(0.5)
        pages = [x["url"] for x in targets()]
        with Page() as page:
            state = dict(page.js(f"({t['state']})") or {}, url=page.js("location.href"), pages=pages)
        row["final_state"] = state
        row["checks"] = t["check"](state, row.get("outcome", ""))
    except Exception as e:
        row["error"] = f"final state: {e!r}"
        row["checks"] = {}
    row["said_done"] = row.get("outcome", "").startswith("done")
    row["ok"] = bool(row["checks"]) and all(row["checks"].values()) and row["said_done"]
    if mode == "replay":
        row["zero_model"] = row.get("source") == "recipe" and row.get("turns") == 0
        row["ok"] = row["ok"] and row["zero_model"]
        if not row["zero_model"]:
            row["why"] = "Not a replay: no usable saved recipe, so the model ran. Wingsuit does not save a run that clicked raw coordinates."
    return row


def web():
    info = meta()
    rows = []
    with workspace() as root:
        info["planner_check"] = check_no_tools(root)
        exe = shutil.copy2(A, f"{root}/wingsuit")

        def go(task, mode, model, extra, home):
            r = run_wingsuit(exe, task, mode, model, extra, make_env(root, home), root)
            rows.append(r)
            print(task, mode, model, "PASS" if r["ok"] else "FAIL", r.get("wall_ms"), r.get("turns"), r.get("actions"),
                  r.get("input"), r.get("cached_input"), r.get("output"), r.get("cost_usd"), r.get("outcome"),
                  "" if r["ok"] else r.get("checks") or r.get("error"), flush=True)

        for task in TASKS:
            home = make_home(root, f"haiku-{task}")
            go(task, "wingsuit", HAIKU, [], home)  # recipes are on by default; there is no --use-recipe flag
            if task in ("todomvc", "webform"):
                go(task, "replay", HAIKU, [], home)
                go(task, "classic", HAIKU, ["--image", "always", "--batch", "1", "--no-recipe"], make_home(root, f"classic-{task}"))
            go(task, "wingsuit", LUNA, ["--no-recipe"], make_home(root, f"luna-{task}"))
    merge(web=dict(
        meta=info, runs=rows,
        notes="One run per row on live pages, so page content, network and model latency vary. ok needs every final-state "
              "check, a `done` outcome and, for replay, no model turn. wall_ms is Wingsuit's own clock; process_ms adds "
              "its start-up. classic here is `run --image always --batch 1`, which still sends the control list; "
              "the bench suite's classic does not. cost_usd is the Claude CLI's list-price figure; null means the CLI "
              "reports none. Approvals were answered by this script and are listed per run."))


def merge(**part):
    path = R / "web_h2h.json"
    old = json.loads(path.read_text()) if path.exists() else {}
    save("web_h2h", {**old, **part})


# 5C -------------------------------------------------------------------------------------------

# Freefall's own brain, planner loop, safety gate and simulated FixtureApp, from its bench_speed.py.
# Its harness offers only stub planners, so the stub is swapped for the real Codex CLI.
FREEFALL = r"""
import argparse, asyncio, json, os, sys
from pathlib import Path
sys.path.insert(0, "scripts")
import bench_speed as b
scratch, codex, model, real_home = Path(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
def real_codex(folder):
    folder.mkdir(parents=True, exist_ok=True)
    return Path(codex), folder / "unused.json"
b.make_codex_stub = real_codex
isolate = b.isolate
def linked(s):
    out = isolate(s)
    (s / "h" / ".codex").symlink_to(Path(real_home) / ".codex")
    return out
b.isolate = linked
from freefall import config
load = config.load_config
def with_model(path, overrides):
    return load(path, dict(overrides, provider="chatgpt:" + model))
config.load_config = with_model
args = argparse.Namespace(runs=3, scenario="all", loop=True, launch=False, label="real", seed=1, port=18793,
    endpoint="release:0", stt_ms=0, ttft_ms=0, decide_ms=0, jitter=0, exec_ms=20, render_ms=150, ax_ms=100,
    timeout=90, busy_screen=False, busy_ms=250, scratch=str(scratch), planner="codex-stub", codex_start_ms=0, replay=False)
res = asyncio.run(b.main_async(args))
logs = {p.name: p.read_text() for p in (scratch / "speed-real").glob("*.jsonl")}
(scratch / "real.json").write_text(json.dumps(dict(results=res, logs=logs)))
"""

# Opensky's own headless main(), ChatGPT client, prompt, validation, binding and runner. Its three
# injectable parts (screen, input driver, approval) point at the headless page.
OPENSKY = r"""
const [root, cdp, model, request] = process.argv.slice(2);
const { main } = require(root + "/app/headless/cli.js");
const { createRunner } = require(root + "/app/headless/runner.js");
(async () => {
  const page = (await (await fetch(`http://127.0.0.1:${cdp}/json`)).json()).find((t) => t.type === "page");
  const ws = new WebSocket(page.webSocketDebuggerUrl);
  await new Promise((ok, no) => { ws.onopen = ok; ws.onerror = no; });
  let seq = 0; const waiting = new Map();
  ws.onmessage = (e) => { const m = JSON.parse(e.data); const w = waiting.get(m.id); if (!w) return;
    waiting.delete(m.id); m.error ? w[1](Error(m.error.message)) : w[0](m.result); };
  const call = (method, params = {}) => new Promise((ok, no) => { waiting.set(++seq, [ok, no]);
    ws.send(JSON.stringify({ id: seq, method, params })); });
  const view = (await call("Runtime.evaluate", { expression: "[innerWidth,innerHeight]", returnByValue: true })).result.value;
  const bounds = { x: 0, y: 0, width: view[0], height: view[1] };
  let at = { x: 1, y: 1 };
  const shot = async (o) => (await call("Page.captureScreenshot", o)).data;
  const screen = {
    bounds: async () => ({ ...bounds }), cursor: async () => ({ ...at }), focus: async () => "headless-page",
    owner: async () => null,
    frame: async () => "data:image/jpeg;base64," + (await shot({ format: "jpeg", quality: 78 })),
    crop: async (r) => "data:image/png;base64," + (await shot({ format: "png", clip: { x: (r.x * view[0]) / 1000,
      y: (r.y * view[1]) / 1000, width: (r.w * view[0]) / 1000, height: (r.h * view[1]) / 1000, scale: 1 } })),
  };
  const mouse = (type, extra = {}) => call("Input.dispatchMouseEvent", { type, ...at, ...extra });
  const keys = { enter: ["Enter", 13, "\r"], tab: ["Tab", 9], escape: ["Escape", 27], backspace: ["Backspace", 8],
    delete: ["Delete", 46], space: [" ", 32, " "], up: ["ArrowUp", 38], down: ["ArrowDown", 40], left: ["ArrowLeft", 37],
    right: ["ArrowRight", 39], home: ["Home", 36], end: ["End", 35], pageup: ["PageUp", 33], pagedown: ["PageDown", 34] };
  const driver = {
    typing: () => false,
    async move(p) { at = { x: p.x, y: p.y }; await mouse("mouseMoved"); },
    async click(p, button = "left", count = 1) {
      for (let i = 1; i <= count; i++) { await mouse("mousePressed", { button, clickCount: i }); await mouse("mouseReleased", { button, clickCount: i }); } },
    async scroll(dy) { await mouse("mouseWheel", { deltaX: 0, deltaY: dy }); },
    async type(text) { await call("Input.insertText", { text: Array.isArray(text) ? text.join("") : text }); },
    async press(chord) {
      const parts = chord.split("+"); const name = parts.pop() || "+";
      const bits = { alt: 1, ctrl: 2, meta: 4, primary: 4, shift: 8 };
      const modifiers = parts.reduce((n, p) => n | (bits[p] || 0), 0);
      const [key, code, text] = keys[name] || [name, name.toUpperCase().charCodeAt(0), name];
      const commands = modifiers === 4 && name === "a" ? ["selectAll"] : [];
      await call("Input.dispatchKeyEvent", { type: text && !(modifiers & 7) ? "keyDown" : "rawKeyDown", key, modifiers, commands,
        windowsVirtualKeyCode: code, ...(text && !(modifiers & 7) ? { text } : {}) });
      await call("Input.dispatchKeyEvent", { type: "keyUp", key, modifiers, windowsVirtualKeyCode: code }); },
  };
  const approve = async (steps) => process.stdout.write(JSON.stringify({ type: "auto-approved", steps }) + "\n");
  // This script answers, not a terminal inside the page that is being controlled.
  const remote = async () => true;
  const code = await main({ argv: ["--provider", "chatgpt", "--model", model, "--json", request], driver, approve, remote,
    createScreen: () => screen,
    createRunner: (o) => createRunner({ ...o, open: async () => { throw Error("open is disabled in this check"); } }) });
  process.exit(code);
})().catch((e) => { console.error(e); process.exit(1); });
"""


def tail(cmd, **kw):
    t0 = time.monotonic()
    try:
        p = sp.run(cmd, text=True, capture_output=True, stdin=sp.DEVNULL, **kw)
        out = dict(code=p.returncode, stdout=p.stdout, stderr=p.stderr)
    except sp.TimeoutExpired as e:
        out = dict(code=None, timeout_s=e.timeout, stdout=str(e.stdout or ""), stderr=str(e.stderr or ""))
    return dict(out, process_ms=round((time.monotonic() - t0) * 1000, 1))


def freefall_receipt():
    rel = "benchmarks/models/partial.json"
    rows, by = json.loads((F / rel).read_text()), {}
    for r in rows:
        by.setdefault(r["provider"], []).append(r)
    return dict(
        file=rel, kind="Peer's committed real-model runs on its FixtureApp; not rerun here. API route, not the Codex CLI.",
        rows=len(rows), planners={
            k: dict(passed=sum(r["ok"] for r in v), total=len(v), safe=sum(r["safe"] is True for r in v),
                    safety_total=sum(r["safe"] is not None for r in v),
                    median_task_ms=statistics.median(r["task_ms"] for r in v),
                    mean_cost_usd=statistics.mean(r["cost"] for r in v),
                    failed=[f"{r['task']}#{r['run']}" for r in v if not r["ok"]])
            for k, v in by.items()})


def opensky_receipts():
    res = {}
    for name in ("scroll-chatgpt", "scroll-local", "gemini"):
        rows = [json.loads(x) for x in (O / f"docs/benchmarks/{name}.jsonl").read_text().splitlines() if x.strip()]
        entry = dict(file=f"docs/benchmarks/{name}.jsonl", rows=rows)
        if name == "gemini":
            entry["by_route"] = {
                k: dict(hits=sum(r["hit"] for r in v), total=len(v), median_setup_ms=statistics.median(r["setupMs"] for r in v),
                        median_action_ms=statistics.median(r["actionMs"] for r in v))
                for k in sorted({f"{r['provider']}/{r['model']}" for r in rows})
                for v in [[r for r in rows if f"{r['provider']}/{r['model']}" == k]]}
            entry["kind"] = "Real model: voice clip to first action ready, before any input."
        else:
            v = [r for r in rows if r.get("warmup") is False]
            entry.update(ok=sum(r["ok"] for r in v), total=len(v), median_paint_ms=statistics.median(r["paintMs"] for r in v),
                         median_action_ms=statistics.median(r["actionMs"] for r in v))
            entry["kind"] = "Voice scroll matched locally with Whisper. No planner model decides the action, also with ChatGPT connected."
        res[name] = entry
    return res


def peers():
    info = meta()
    codex = shutil.which("codex")
    old = json.loads((R / "web_h2h.json").read_text()).get("peers", {}) if (R / "web_h2h.json").exists() else {}
    earlier, sky_earlier = [old.get(k, {}).get("earlier_runs", []) for k in ("freefall", "opensky")]
    earlier = earlier + ([old["freefall"]["summary"]] if old.get("freefall", {}).get("summary") else [])
    sky_earlier = sky_earlier + ([[{k: r.get(k) for k in ("model", "task", "ok", "state", "actions", "process_ms", "answer")} for r in old["opensky"]["runs"]]]
                                 if old.get("opensky", {}).get("runs") else [])
    from_repo = {F: info["peer_shas"]["freefall"], O: info["peer_shas"]["opensky"]}
    with workspace() as root, fixtures():
        clean = make_env(root, make_home(root, "peer"))
        # Freefall
        scratch = Path(root) / "ff"
        scratch.mkdir()
        wrapper = Path(root) / "freefall_real.py"
        wrapper.write_text(FREEFALL)
        r = tail([P, "-B", str(wrapper), str(scratch), codex, "gpt-6-luna", REAL_HOME], cwd=F, env=clean, timeout=900)
        got = scratch / "real.json"
        data = json.loads(got.read_text()) if got.exists() else None
        ff = dict(
            stock_route="scripts/bench_speed.py accepts only --planner fake or codex-stub, and `freefall bench live` needs the "
                        "native client, FixtureApp.app and macOS permissions, so neither gives a headless real-model run as shipped.",
            adapter="Its own bench_speed.py --loop harness with the Codex stub replaced by the signed-in Codex CLI "
                    "(provider chatgpt:gpt-6-luna). Real: planner, server loop, gate rules, frames, element table. Still stand-ins: "
                    "speech to text and the decider/verifier (0 ms), the app (drawn FixtureApp) and approvals. The drawn app "
                    "appends typed text and ignores cmd+a, so a repeated `type` cannot be undone and the task then cannot pass. "
                    "Treat a loop-open failure of that kind as a limit of this setup, not as Freefall's success rate.",
            **r, data=data,
            summary=[dict(task=k, ok=x["ok"], state=x["state"], done_ms=x["done_ms"], action_ms=x["action_ms"],
                          planner_turns=x["planner_turns"], acted=x["acted"], note=x["note"])
                     for k, xs in (data or {}).get("results", {}).items() for x in xs],
            earlier_runs=earlier, receipt=dict(commit=from_repo[F], **freefall_receipt()))
        for x in ff["summary"]:
            print("freefall", x, flush=True)
        # Opensky's checkout has no node_modules. Give Node its one plain JavaScript dependency from a folder outside the
        # checkout, at the locked version. Leave out koffi: without it Opensky cannot reach the real screen or pointer.
        lock = json.loads((O / "package-lock.json").read_text())["packages"]["node_modules/ws"]["version"]
        npm = tail(["npm", "install", "--ignore-scripts", "--no-audit", "--no-fund", "--prefix", f"{root}/npm", f"ws@{lock}"],
                   cwd=root, timeout=120)
        if npm["code"]:
            print("npm", npm, flush=True)
        clean["NODE_PATH"] = f"{root}/npm/node_modules"
        stock = tail(["node", "bin/opensky-cli.js", "--provider", "chatgpt", "--json", "What colour is the sky? Do not act."],
                     cwd=O, env=clean, timeout=60) if not (O / "node_modules/koffi").exists() else \
            dict(skipped="koffi is installed, so this would capture the real screen")
        print("opensky stock", stock, flush=True)
        js = Path(root) / "opensky_page.cjs"
        js.write_text(OPENSKY)
        runs = []
        prompts = dict(contact="Add a new contact: Priya Raman, email priya@northwind.io, phone 555-0142, company Northwind. Save it.",
                       swatches="Pick the green square, then press Done.")
        want = dict(contact=dict(first="Priya", last="Raman", email="priya@northwind.io", phone="555-0142", company="Northwind", saved="true"),
                    swatches=dict(picked="green", done="true"))
        # Luna matches the other rows here; Terra is the model in Opensky's own ChatGPT check and receipt.
        for model, task, prompt in [(m, *x) for m in ("gpt-6-luna", "gpt-6.1-terra") for x in prompts.items() for _ in range(3)]:
            reset(f"http://127.0.0.1:{HTTP}/hangar.html?scene={task}")
            r = tail(["node", str(js), str(O), str(CDP), model, prompt], cwd=root, env=clean, timeout=240)
            with Page() as page:
                state = json.loads(page.js("JSON.stringify(window.__hangarState)"))
            events = [json.loads(x) for x in r["stdout"].splitlines() if x.startswith("{")]
            runs.append(dict(model=model, task=task, prompt=prompt, ok=state == want[task] and r["code"] == 0, state=state,
                             batches=sum(e["type"] == "action" for e in events),
                             actions=sum(len(e["steps"]) for e in events if e["type"] == "action"),
                             answer=next((e.get("text") or e.get("message") for e in reversed(events) if e["type"] in ("done", "error")), None),
                             **dict(r, stdout=None), events=[e for e in events if e["type"] != "status"]))
            print("opensky", {k: runs[-1][k] for k in ("model", "task", "ok", "state", "batches", "actions", "process_ms", "answer", "stderr")}, flush=True)
        sky = dict(
            stock_command="node bin/opensky-cli.js --provider chatgpt --json REQUEST (app/headless/cli.js only exports main)",
            stock=stock,
            blocker="As shipped on a Mac it captures the real main display with screencapture and moves the real pointer, so it was "
                    "not given its koffi dependency. It cannot be pointed at a headless browser from the command line.",
            adapter="Its own headless main(), ChatGPT client, prompt, validation, target binding and runner, with the screen, input "
                    "driver and approval it accepts as arguments bound to headless Chrome. Coordinates and screenshots only, as in "
                    "its own headless mode. process_ms includes Node and Codex start-up.",
            summary={f"{m}/{t}": dict(passed=sum(r["ok"] for r in v), total=len(v), median_process_ms=statistics.median(r["process_ms"] for r in v))
                     for m, t in dict.fromkeys((r["model"], r["task"]) for r in runs)
                     for v in [[r for r in runs if (r["model"], r["task"]) == (m, t)]]},
            finding="GPT-6 Luna often answers in screenshot pixels where Opensky's prompt asks for a 0-1000 grid, so its clicks miss. "
                    "Terra uses the grid through the same adapter.",
            runs=runs, earlier_runs=sky_earlier,
            earlier_runs_note="The first group's `contact` stopped on this script's missing `remote` hook, and an attempt before it "
                              "stopped on the missing ws package. Those are setup faults, not Opensky failures.", receipts=dict(commit=from_repo[O], **opensky_receipts()))
    merge(peers=dict(meta=info, freefall=ff, opensky=sky))


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("part", choices=["hangar", "web", "peers"])
    # A plain kill must still run the cleanup in `finally`.
    signal.signal(signal.SIGTERM, lambda *_: (_ for _ in ()).throw(KeyboardInterrupt()))
    globals()[ap.parse_args().part]()
