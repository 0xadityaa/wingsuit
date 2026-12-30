<p align="center"><img src="brand/wingsuit-banner.svg" width="840" alt="Wingsuit — Open computer use at native speed."></p>

# Wingsuit

**An open computer-use agent that reads the screen as text, plans many actions per model reply, and replays what already worked with no model at all.**

Wingsuit v2 is one native binary, written in [Blood](https://github.com/anomalyco/blood). It drives macOS apps through accessibility, Chrome and Chromium through the DevTools protocol, Linux X11 desktops through screenshots, and remote browsers in a [Daytona](https://www.daytona.io) sandbox.

[Website](https://wingsuit-ai.pages.dev) · [Architecture](ARCHITECTURE.md) · [Benchmarks](BENCHMARKS.md) · [Security](SECURITY.md) · [Contributing](CONTRIBUTING.md) · [Changelog](CHANGELOG.md) · [v1 in Swift](https://github.com/0xadityaa/wingsuit/tree/v1-swift)

> [!WARNING]
> **This is experimental software on an early toolchain.** Blood v0.0.27 is early pre-alpha, its ownership checker has known gaps, and its cryptography and TLS are unaudited. Wingsuit uses that TLS stack (`tls.Unaudited`) for its HTTPS calls to model, speech and Daytona APIs. Do not use it with production credentials or on sensitive accounts. See [SECURITY.md](SECURITY.md#pre-alpha-tls-and-toolchain).

## Results at a glance

Hangar is our own suite of 12 web tasks, graded by exact page state. These runs drove a remote browser on Daytona. Both model modes used the same model (`claude-cli:haiku`) on the same tasks, one run each.

| Mode | Passed | Median time | p95 | Total cost¹ | Turns | Actions |
|---|---:|---:|---:|---:|---:|---:|
| `classic`: screenshot, one action, wait, repeat | 11/12 | 21,118.5 ms | 38,699 ms | $0.0280 | 108 | 91 |
| **`wingsuit`** | **12/12** | **4,406.5 ms** | **8,937 ms** | **$0.0084** | **30** | **52** |
| **`replay`**: saved recipe, no model | **12/12** | **1,194.5 ms** | **2,916 ms** | **$0** | **0** | **52** |

Against the classic loop, `wingsuit` was **4.8× faster at the median, 3.3× cheaper and used 3.6× fewer model turns**.

| Other suites | Result | Receipt |
|---|---|---|
| MiniWoB++, 125-task BrowserGym set | **118/125 (94.4%)**, 5,141 ms median | [`miniwob.json`](bench/results/v2-blood/miniwob.json) |
| MiniWoB++, all 130 tasks run | **120/130 (92.3%)**, 5,378 ms median, $0.1622 total¹ | [`miniwob.json`](bench/results/v2-blood/miniwob.json) |
| Hangar on a local Chrome, Wave 9 | **`wingsuit` 12/12** at 2,736.5 ms, **`replay` 12/12** at 234.5 ms and $0, `classic` 11/12 at 15,982 ms | [`wave9_hangar.json`](bench/results/h2h/wave9_hangar.json) |
| Five live public sites, passed in at least one of three runs | Haiku 5/5, GPT-6 Luna through Codex 5/5 | [`web_h2h.json`](bench/results/h2h/web_h2h.json) |
| The same sites, counting every run | Haiku 14/15, GPT-6 Luna 11/15 | [`web_h2h.json`](bench/results/h2h/web_h2h.json) |
| Wave 9 end-to-end checks in headless Chrome | 121/123; the two failures were then fixed and rechecked | [`wave9_parity_verification.json`](bench/results/h2h/wave9_parity_verification.json) |
| Safety regression suite | 32/32 | [`wave9_parity_verification.json`](bench/results/h2h/wave9_parity_verification.json) |
| Reliability suite (Levi-inspired, offline) | **141/141** (`0/53` hostile orders, `0/32` premature stops) | [`reliability.json`](bench/results/v2-blood/reliability.json) |
| Offline speed suite (simulated desktop and model) | 740/740 records; 37/37 cases on Wave 9/10 builds | [`reliability.json`](bench/results/v2-blood/reliability.json) |

¹ As reported by the Claude CLI. Recomputing from token counts and the price table stored in the receipts gives figures about 7× higher. [Why this matters](BENCHMARKS.md#cost-figures).

**Read these with care.** The Hangar and MiniWoB++ results are single runs, and we wrote Hangar, so expect noise. On Daytona, this round passed more tasks than the last one but was slower in every mode, including `replay`. The Daytona, MiniWoB++ and live-site results come from the Wave 8 build `87f459fc`. The local Hangar and end-to-end results come from `ce0b4a0e`. Wave 9's final build was `0c16a81b`. The latest Wave 10 engine build, `cae0049c` (9,942,981 bytes / 9.48 MiB, 351/351 Blood tests), adds the reliability suite and fixes five gaps uncovered by it, paired with the Tauri v2 desktop app (`apps/desktop/`, 3.34 MiB arm64 binary, 19/19 Rust tests). [BENCHMARKS.md](BENCHMARKS.md) has every task, every caveat and the commands to reproduce the runs.

## How it is fast

| Classic screenshot loop | Wingsuit |
|---|---|
| Sends a picture every turn | Sends the screen as text, with a screenshot only when text is not enough |
| One action per model reply | Up to 12 actions per reply |
| Acts after the reply finishes | Runs each action as soon as its line arrives |
| Sleeps for a fixed time after acting | Continues once the screen is still |
| Spends another turn to check the result | Checks `expect "Saved"` locally, in the same reply |
| Asks the model again for a repeated task | Replays the recipe, or a [workflow](#workflows-and-recipes) with new values, at no model cost |
| Asks the model to scroll | Runs simple commands from a local grammar |
| Resends the whole screen | Sends only what changed, when that is shorter |

The planner writes one short line per action:

```text
fill 3 "Ada Lovelace"
fill 4 "ada@example.com"
click 9
expect "Saved"
done "The contact form is saved."
```

## How it compares

We compared parts of Wingsuit with five open-source projects on one Apple M2 Mac. **None of these tests shows which agent finishes more tasks**: we have not run them all on the same tasks with the same model.

**Rules that act or stop without a model.** Skyfall and ThinkFlowLab wrote the cases.

| | First action on 11 everyday requests | Contextual risks caught² | Harmless steps flagged² | Risky clicks caught³ | Harmless clicks flagged³ |
|---|---:|---:|---:|---:|---:|
| **Wingsuit v2** | 9 right, 0 wrong | 20/20 (regression) | 0/20 | 97/183 | 0/137 |
| [Freefall](https://github.com/walidboulanouar/freefall) `548a0099` | 7 right, 2 wrong | 8/20 | 5/20 | 69/183 | 26/137 |
| [Opensky](https://github.com/saadkamal/opensky) `ab4f793f` | 6 right, 2 wrong | 19/20 | 18/20 | 183/183 | 137/137 |
| [Skyfall](https://github.com/PycKamil/skyfall) `63a33819`, its own published results | **11 right**, 0 wrong | 17/20 | 2/20 | – | – |
| [openSkydive](https://github.com/ThinkFlowLab/openSkydive) (ThinkFlowLab) `e098215a` | 3 right, 2 wrong | 3/20 | 0/20 | 171/183 | 10/137 |
| [OpenSkydive](https://github.com/approximatelabs/OpenSkydive) (Approximate Labs) `2f2d22db` | not run | not run | not run | not run | not run |

² Skyfall's test set. We wrote Wingsuit's word lists after reading its misses here, so its 20/20 is **regression coverage, not a held-out score**; the build before that caught 12/20.
³ ThinkFlowLab's `language_clicks`. Wingsuit misses mostly bare buttons whose risk is stated only in the request.

**On cases it had not seen**, a fresh set of 40 written for Wave 8, Wingsuit caught **19/20** risky steps and flagged **0/20** harmless ones on the first run. [How we separate the two kinds of set](BENCHMARKS.md#regression-sets-and-first-run-sets).

**Parts we could run side by side:**

| | **Wingsuit v2** | Freefall | Opensky |
|---|---:|---:|---:|
| Scrolls noticed in narrow panes, with false positives | 20/20, 0/8 | – | 20/20, 0/8 |
| Median time per scroll check | **0.077 ms** | – | 13.9 ms |
| Cold start, median⁴ | **7.2 ms** | 85.3 ms | 71.5 ms |
| Maximum memory at start⁴ | **9.9 MiB** | 33.7 MiB | 58.2 MiB |
| Size on disk⁵ | **9.25 MiB** | 152.6 MiB | 117.4 MiB |
| Shared risky probes caught⁶ | 24/24 | 24/24 | 23/24 |
| Harmless probes flagged | 0/6 | 0/6 | 3/6 |
| Median time per safety check | 2.3 µs | 250 µs | 0.4 µs |

⁴ `--version` for Wingsuit, `--help` for the others; 20 new processes each, on a busy machine. Times and memory are from the Wave 8 build. Beside it in Wave 9, start-up was level: 10.10 ms against 10.09 ms over 80 alternating runs.
⁵ The final Wave 9 binary against source checkouts. Freefall's includes its virtual environment; Opensky's has no `node_modules`.
⁶ Wingsuit was fixed against these probes after first missing three. For Opensky, we tested only its `needsReview` rule.

**[See the full head-to-head](BENCHMARKS.md#head-to-head-comparison)** for engine overhead, pointing, live sites and caveats. Receipts are in [`bench/results/h2h`](bench/results/h2h).

**OpenAI Skydive is not in the tables** because it has no public CLI or API. [OpenAI reports](https://openai.com/index/meet-skydive/) about 2 minutes per OSWorld 2.1 task, against 11 minutes for its earlier computer use. We have not run Wingsuit on OSWorld 2.1.

### Feature and surface parity

What each project offers, after Wave 9. ✅ present · 🟡 partial · ❌ none found · ND not documented · – not checked

| | **Wingsuit v2** | Freefall | Opensky | Skyfall | openSkydive (ThinkFlowLab) | OpenSkydive (Approximate Labs) | OpenAI Skydive, published claims |
|---|:---:|:---:|:---:|:---:|:---:|:---:|:---:|
| Point without acting | ✅ | ✅ | ✅ | 🟡 | ✅ | ✅ | ✅ |
| Dry run | ✅ | ✅ | 🟡 | ✅ | ✅ | ✅ | ND |
| Replay with no model | ✅ | ✅ | ✅ | ❌ | 🟡 | ❌ | ND |
| Workflows with variables | ✅ | 🟡 | ✅ | ❌ | ❌ | ❌ | ND |
| Follow-up conversation | ✅ | 🟡 | ✅ | 🟡 | ✅ | 🟡 | ✅ |
| Live audio and screen | 🟡 ⁷ | ✅ | ✅ | ❌ | ✅ | 🟡 | ✅ |
| Spoken replies | ✅ ⁷ | ❌ | ❌ | ✅ | ✅ | ❌ | ND |
| MCP server | ✅ 10 tools | ✅ 9 tools | ❌ | ✅ 9 tools | ✅ 8 tools | ❌ | ND |
| Local control API | ✅ | ✅ | ❌ | ✅ | ✅ | ✅ | ND |
| Your own safety rules | ✅ | 🟡 | ✅ | ✅ | ✅ | ❌ | ND |
| Hash-chained audit log | ✅ | ❌ | ❌ | ❌ | ❌ | ❌ | ND |
| Redirect a task while it runs | ❌ | 🟡 | 🟡 | 🟡 | ✅ | ✅ | ✅ |
| Native desktop app | ✅ Tauri v2 ⁸ | ✅ | ✅ | ✅ | ✅ | – | ✅ |
| Windows | ❌ | ✅ | ✅ | ❌ | ✅ | ❌ | ✅ |
| Wayland | ❌ | ❌ | ✅ | ❌ | 🟡 | ❌ | ND |

⁷ macOS only, and tested offline only. `live` does not play the model's own audio.
⁸ `apps/desktop/` (`3.34 MiB` arm64 release binary over `wingsuit daemon`): verified by 19/19 Rust tests (including live loopback daemon SSE) and 6 headless Chrome Preview Mode screenshots. Live macOS WKWebView launch was not executed under no-GUI verification.

We read the other projects' source and docs but did not run them for this table, so ❌ is not proof of absence. The OpenAI column is **its published claims only**. [The full table](BENCHMARKS.md#feature-and-surface-parity) has 24 rows, the commits we read and the sources.

### Design

The projects also differ in design:

| | Main input | Open source | Platforms | Notable |
|---|---|---|---|---|
| **Wingsuit v2** | Accessibility tree or DOM as text; screenshots on demand | MIT | macOS, Linux X11, Chrome over CDP, remote browser | Recipe replay, streamed multi-action plans, model-checked safety design |
| Classic screenshot loop | A screenshot every turn | Varies | Any | Simple and general; one model call per action |
| [Skydive](https://openai.com/index/meet-skydive/) | Live desktop video and microphone audio | No | ChatGPT desktop app for macOS and Windows | Continuous perception; no published API or architecture |
| [Freefall](https://github.com/walidboulanouar/freefall) | Streamed screen and voice | MIT | macOS; Windows and Linux in preview | Native app, many providers, realtime voice |
| [Opensky](https://github.com/saadkamal/opensky) | Voice, with screenshots on demand | MIT | macOS, Windows, Linux | Local Whisper; its author reports a 266 ms voice scroll |
| [Skyfall](https://github.com/PycKamil/skyfall) | macOS screen, read locally | MIT | macOS | Swift 6, local-first planning |
| [openSkydive](https://github.com/ThinkFlowLab/openSkydive) (ThinkFlowLab) | Desktop apps, by text or voice | Apache 2.0 | macOS, Windows, Linux | Any model; also drivable from MCP clients |
| [OpenSkydive](https://github.com/approximatelabs/OpenSkydive) (Approximate Labs) | Screen, watched in a closed loop | Apache 2.0 | Linux X11; macOS experimental | Open 9B model, served from an NVIDIA GPU |
| [Wingsuit v1](https://github.com/0xadityaa/wingsuit/tree/v1-swift) | macOS accessibility tree | MIT | macOS | Swift 6, menu-bar app, on-device speech |

Choose something else if you need native Windows or Wayland support. For macOS, [`apps/desktop/`](apps/desktop) adds a Tauri v2 menu-bar tray, floating Spotlight HUD (`CmdOrCtrl+Alt+Space`), and 5-section Control Center built over [`wingsuit daemon`](#local-daemon). For purely visual work such as games or video, a system that streams frames has an advantage that Wingsuit does not match.

## Quickstart

You need one of:

- **macOS 15 or later** on Apple Silicon, with the Xcode Command Line Tools
- **Linux x86-64** with glibc 2.27 or later, Clang 16 or later, and the X11 headers: `sudo apt-get install clang libx11-dev libxtst-dev libxext-dev`

```sh
curl -fsSL https://wingsuit-ai.pages.dev/install.sh | sh
wingsuit demo
```

The same installer is mirrored at `https://raw.githubusercontent.com/0xadityaa/wingsuit/main/install.sh`. It verifies `SHA256SUMS` for prebuilt release tarballs and falls back to installing Blood v0.0.27 (SHA-256 verified) and building from source.

Or build from source:

```sh
# 1. Install Blood. The workspace pins v0.0.27.
curl -fsSL https://blood-lang.org/install.sh | sh
export PATH="$HOME/.blood/bin:$PATH"

# 2. Build
git clone https://github.com/0xadityaa/wingsuit.git
cd wingsuit
mkdir -p dist
blood build cli.main --release -o dist/wingsuit

# 3. Try it with no permissions, keys or network
./dist/wingsuit demo
```

**Drive a browser.** Start Chrome or Chromium with a separate profile and a debugging port, then point Wingsuit at it:

```sh
chromium --remote-debugging-port=9222 --user-data-dir="$(mktemp -d)" https://example.com

export WINGSUIT_MODEL=claude-cli:haiku     # uses your signed-in Claude Code
./dist/wingsuit see --cdp 9222             # print what the agent sees
./dist/wingsuit run "tell me what this page is for" --cdp 9222
```

**Drive a Mac app.** macOS grants permissions to the app that launches Wingsuit, usually your terminal:

```sh
./dist/wingsuit doctor --request           # opens the permission prompts
./dist/wingsuit run "work out 17 times 23" --app Calculator --background
```

On macOS, press **Esc twice** to stop a run. Touching the mouse or keyboard pauses it, except with `--background`. For Linux and browsers, see [Stopping a run](docs/safety-and-verification.md#stopping-a-run).

### Desktop app (Tauri v2)

[`apps/desktop/`](apps/desktop) wraps `wingsuit daemon` with a Tauri v2 Rust shell (tray icon, global shortcut `CmdOrCtrl+Alt+Space`, loopback-only stdlib HTTP/SSE client reading `~/.wingsuit/daemon.token`) and a React 19 + TypeScript + Tailwind UI:

```sh
cd apps/desktop
pnpm install
pnpm build                                             # builds frontend -> apps/desktop/dist
cd src-tauri
cargo build --release --features custom-protocol       # embedded 3.34 MiB arm64 binary
```

For browser UI preview without Tauri, run `pnpm dev` and open `http://localhost:1420` (or `?view=hud` for the floating Spotlight command bar).

### Release build

The latest Wave 10 build, on an Apple M2 Mac. Receipt: [`reliability.json`](bench/results/v2-blood/reliability.json) (engine) and [`wave9_parity_verification.json`](bench/results/h2h/wave9_parity_verification.json) (Wave 9 baseline).

| | |
|---|---|
| Engine binary size | **9.48 MiB** (9,942,981 bytes); Wave 9 was 9.25 MiB (9,695,061 bytes) |
| Engine SHA-256 | `cae0049c3e1d3a4247d2c0df946265542f8ddd76db4718d0c84ed400795d3ed8` |
| Desktop binary size | **3.34 MiB** (3,504,032 bytes), Tauri v2 arm64 with embedded frontend |
| Cold start and memory | 7.2 ms median and 9.9 MiB maximum RSS on the Wave 8 build ([`footprint.json`](bench/results/h2h/footprint.json)); level with it in a Wave 9 side-by-side run |
| Tests | 351/351 Blood tests + 19/19 Rust tests on macOS. Linux has not been rerun since Wave 8 |
| Contract | 384 [golden vectors](bench/vectors/contract.json) run against the real code |
| Lint | 0 findings across 9 packages |
| CI packages | Linux x86-64 and macOS arm64 archives with a verified `SHA256SUMS` |

The binary shrank although Wave 9 added every feature below. The main change is `RoutedCliPlanner`, which lets all the command-line planners share one compiled copy of the run loop. [More on size and tokens](ARCHITECTURE.md#token-and-size-budget).

## Commands

| Command | What it does |
|---|---|
| `wingsuit run "task"` | Carry out a task |
| `wingsuit run --guide "task"` | Show you where to act, and send no input |
| `wingsuit run --dry-run "task"` | Plan and judge the steps, and perform none |
| `wingsuit point WHAT` | Show where a control is, by name, number or `@x,y` |
| `wingsuit chat` | Give one task after another in the same session |
| `wingsuit workflow …` | Save, list, show, run, export, import and delete [workflows](#workflows-and-recipes) |
| `wingsuit recipes [list\|clear\|delete N-OR-TASK]` | Manage saved recipes |
| `wingsuit listen [--hands-free] [--speak] [--lang CODE]` | Voice control on macOS: hold Right Option, or go hands-free |
| `wingsuit live [--provider gemini\|openai]` | Realtime voice and screen session on macOS |
| `wingsuit transcribe FILE.wav` | Transcribe a recording |
| `wingsuit see [--tabs]` | Print what the agent sees, or list a browser's tabs |
| `wingsuit apps [--json]` | List open windows, or a browser's tabs with `--cdp` |
| `wingsuit mcp` | Serve [10 MCP tools](#mcp-server) over stdio |
| `wingsuit daemon` | Serve a [local HTTP API](#local-daemon) |
| `wingsuit config …` | Your defaults, app tips and [safety rules](docs/safety-and-verification.md#your-own-rules) |
| `wingsuit privacy [purge]` | Show where your data goes and what is kept, or delete it |
| `wingsuit audit [show\|verify]` | Read the audit log or verify its hash chain |
| `wingsuit doctor [--request] [--json]` | Check permissions, keys, tools and local model servers |
| `wingsuit doctor --report FILE` | Write a report without keys, home folders or your user name |
| `wingsuit doctor --save-frame FILE` | Save one picture of the screen, with password fields blacked out |
| `wingsuit body-server` | Expose a browser to a remote Wingsuit |
| `wingsuit bench --suite NAME` | Offline: `speed`, `safety`, `everyday`, `context-risk`, `languages`, `scroll-matrix`. In a browser: `hangar`, `miniwob`, `real` |
| `wingsuit daytona …` | Manage Daytona sandboxes |
| `wingsuit demo` | Simulated desktop and model, offline |

**Choose what to work on** with `--app`, `--window ID|TITLE` or `--display N` on macOS, `--cdp PORT` and `--tab ID|N` for a browser, or `--remote-body URL` for a remote one. `wingsuit --help` lists every option.

### Look before you act

```sh
wingsuit point "Save contact" --cdp 9222
wingsuit run "delete the Q3 draft" --guide --cdp 9222
wingsuit run "delete the Q3 draft" --dry-run --cdp 9222
```

- **`point`** looks for the control locally, and asks a model only if nothing on screen has that name. On macOS it draws a box around it; elsewhere it prints the position.
- **`--guide`** points and explains one step at a time. Any input the model tries to send is refused in code, not only in the prompt.
- **`--dry-run`** reports `would allow`, `would confirm` or `would block` for each step, with the reason. It does not start an app (`--app` must already be running), move the pointer, save a recipe or carry out a saved one. It plans one model turn, because the screen never changes.

### Workflows and recipes

A successful model run is saved as a recipe, which replays without a model. A workflow is a named recipe whose values you can change:

```sh
wingsuit workflow save add-contact --from-last --var first=Priya --var email=priya@example.com
wingsuit workflow run add-contact --var first=Grace --var email=grace@example.com --dry-run
wingsuit workflow run add-contact --var first=Grace --var email=grace@example.com
wingsuit workflow export add-contact contact.json
```

- **Values cannot become actions.** `{{first}}` stands for one whole value and is filled in after the step is parsed.
- **Missing, unknown and empty variables** are refused before the first step.
- **Imports are untrusted.** Coordinates, drags, redacted values, multi-line steps and anything that is not an action are refused, and every step still goes through the safety gate.
- **No surprise model calls.** A workflow that no longer fits stops, unless you pass `--fallback`.

### Chat

`wingsuit chat` takes one task per line and tells the model how your last three went. Type `/see`, `/guide TASK`, `/dry-run TASK`, `/workflow NAME [k=v]`, `/reset`, `/stop`, `/help` or `/quit`. You cannot type while a task runs: use Esc twice on macOS, or the stop file. `/stop` reminds you how.

### Add context and follow a run

| Option | What it does |
|---|---|
| `--context FILE` | Attach a text file of up to 64 KB, marked as data and not instructions |
| `--context-clipboard` | Attach the clipboard text, on macOS; only the first 32 KB |
| `--app-note TIP` | Add a tip about the app, up to 5; save them with `wingsuit config note` |
| `--events-json` | Write each event as one JSON line on standard output, for other programs |

## Models and voice engines

Name a model as `provider:model`, with `--model` or `WINGSUIT_MODEL`.

| Type | Supported |
|---|---|
| Signed-in CLIs, no key | `claude-cli`, `codex-cli`, `opencode-cli`, `agy-cli` |
| Hosted APIs | `anthropic`, `openai`, `gemini`, `groq`, `cerebras`, `deepseek`, `openrouter`, `xai` |
| Local servers | `ollama`, `lmstudio`, `llamacpp` |
| Hosted speech | Groq, OpenAI, Deepgram |
| Local speech | whisper.cpp server, `whisper-cli` |

`claude-cli:haiku` has the full v2 benchmark receipts. `codex-cli:gpt-6-luna` has only a small set of [head-to-head runs](BENCHMARKS.md#track-5-real-models-on-real-pages). `--base-url`, `OPENAI_BASE_URL` and `--api-key-env` reach other compatible servers, and `doctor` finds Ollama, LM Studio and llama.cpp on this computer. Setup, defaults and privacy notes are in [docs/providers.md](docs/providers.md).

### Voice latency

In an **offline simulation**, "Scroll down" finishes 270 ms after speech ends when speech recognition takes 60 ms, 290 ms when it takes 80 ms, and 360 ms when it takes 150 ms. **The total stays under 300 ms only if recognition takes less than about 90 ms.** We have not benchmarked a live microphone, hosted speech service, spoken reply or `wingsuit live` session end to end. See [docs/voice.md](docs/voice.md).

## MCP server

Let another agent use Wingsuit through the same safety gate, audit log and kill switch:

```json
{
  "mcpServers": {
    "wingsuit": {
      "command": "/path/to/wingsuit",
      "args": ["mcp", "--cdp", "9222"]
    }
  }
}
```

| Tool | What it does | With `--read-only` |
|---|---|:---:|
| `wingsuit_see` | Read the screen; `find` filters the controls, `tabs` lists browser tabs, `image` adds a picture | yes |
| `wingsuit_zoom` | Magnify a control or `@x,y`, with a coordinate grid | yes |
| `wingsuit_point` | Highlight a control or place, with no input | yes |
| `wingsuit_act` | Run up to 40 action lines; `mode` is `act`, `dry-run` or `guide` | – |
| `wingsuit_run` | Carry out a whole task with a model; takes `mode`, and `wait: false` returns a run ID at once | – |
| `wingsuit_status` | Report the latest run, or one by ID | yes |
| `wingsuit_stop` | Stop, until the server restarts | – |
| `wingsuit_apps` | List windows or browser tabs | yes |
| `wingsuit_workflows` | List, show or run workflows | list and show |
| `wingsuit_verify_audit` | Verify the audit log | yes |

| Option | Effect |
|---|---|
| `--read-only` | Offers the 7 tools that send no input |
| `--allow-app NAME` | Sends input only to the apps you name; repeat it for more. A `--cdp` browser is called `Chromium` |
| `--decider SPEC` | Chooses the [decision model](docs/providers.md#decision-models) |
| `--strict-safety` | Checks steps that look safe too |

In `dry-run` mode, both `wingsuit_act` and `wingsuit_run` return the verdict and reason for each step.

Nobody can approve a step over stdio, so with `--cdp`, `--remote-body` or on Linux, risky actions are declined. On the macOS desktop, approval appears on screen. On Linux X11, `wingsuit_run` always waits.

## Local daemon

`wingsuit daemon` offers runs, live events and approvals over HTTP to programs on the same computer. **It is the foundation for the desktop app, which is not built yet.**

```sh
wingsuit daemon --cdp 9222        # listens on 127.0.0.1:7833
```

It listens on loopback only, always needs a token, and refuses any request with an `Origin` header or a foreign `Host`. The token it generates is saved with mode `0600` in `~/.wingsuit/daemon.token`. It works with the macOS desktop, `--cdp` and `--remote-body`, not with a Linux X11 desktop. [Routes and an example](ARCHITECTURE.md#local-daemon).

## Remote browsers on Daytona

The browser runs in a sandbox. The planner, safety gate and model keys stay on your machine.

```sh
./dist/wingsuit run "fill in the contact form" \
  --remote-body "$PREVIEW_URL" \
  --remote-token "$BODY_TOKEN" \
  --remote-header "x-daytona-preview-token: $PREVIEW_TOKEN"
```

The body-server token gives full control of that browser. Follow [docs/daytona-cloud.md](docs/daytona-cloud.md) for setup.

## Safety

- **Every action goes through one gate**, whether it came from a recipe, the grammar, the model or MCP. Known-dangerous actions are blocked. Risky ones, such as send, delete and pay, always ask, in 12 languages. A plain "Continue" is judged by the text around it.
- **Secrets on their way out ask too:** card numbers, IBANs, keys and passwords typed into an open field or packed into a web address.
- **A control that changes under the cursor is not clicked.** In a browser, Wingsuit checks its role and label again just before input.
- **Approval is checked again before acting.** If the window or target changed while you decided, the action does not run.
- **Detected secret fields are masked** in text, pixels, logs and recipes.
- **Actions go in a hash-chained audit log**, which `wingsuit audit verify` checks.
- **Your own rules** can block or ask about anything. An `allow` rule only settles a step the gate was unsure about; it never waives a risky or blocked one.
- **`--strict-safety`** also checks steps that look safe, and asks you when there is no decision model.
- **Saved keys stay with their provider.** Wingsuit does not send one to another host, or over plain HTTP to another computer.

The model checker explores an **abstract state machine** of the safety design. Separate tests exercise the real `review_action` and `run_pilot` code on specific cases. Neither proves the implementation safe for all inputs, and the gate has not been red-teamed. Read [SECURITY.md](SECURITY.md) and [docs/safety-and-verification.md](docs/safety-and-verification.md) before pointing Wingsuit at anything important.

Your task and the screen contents go to the model provider you choose. Hosted speech engines receive your audio, and hosted Whisper engines also receive names of controls on screen. `wingsuit privacy` shows where your own setup sends each of these.

## Limits

- **No desktop app yet.** It comes next, over `wingsuit daemon`.
- **No native Windows or Wayland support.** Use a browser or a remote body there.
- **The Linux X11 code in Wave 9 has not been compiled or run yet.** This Mac lacks the X11 headers. Linux CI builds it, but these changes have not been through CI.
- **Tested offline only:** the macOS screen, window and display features, the microphone, spoken replies, and live Gemini and OpenAI sessions.
- **Looking at a web page tags it.** Every read, including `point`, `--guide` and `--dry-run`, adds `data-ws-id` attributes to the elements it lists. In our checks nothing else on the page changed: no values and no input events.
- **The toolchain is pre-alpha.** Blood v0.0.27's TLS is unaudited (`tls.Unaudited`).

## Documentation

| Document | Covers |
|---|---|
| [ARCHITECTURE.md](ARCHITECTURE.md) | Packages, execution engine, daemon, token and size budget, FFI |
| [BENCHMARKS.md](BENCHMARKS.md) | Method, results, reproduction, caveats |
| [SECURITY.md](SECURITY.md) | Threat model, defences, known limits, reporting |
| [docs/providers.md](docs/providers.md) | Models, custom addresses, decision models, speech engines, prices |
| [docs/voice.md](docs/voice.md) | Voice control, spoken replies, live sessions and latency |
| [docs/daytona-cloud.md](docs/daytona-cloud.md) | Remote browser setup |
| [docs/safety-and-verification.md](docs/safety-and-verification.md) | Gate behaviour, your own rules, config, privacy, tests |
| [`brand/`](brand) | Precision Cursor Wing logo: mark, wordmark, banner and icon |

The original Swift 6 implementation is archived at the [`v1-swift`](https://github.com/0xadityaa/wingsuit/tree/v1-swift) tag. The [project page](docs/index.html), [reports](docs/reports), [series plan](docs/SERIES.md) and [`bench/RESULTS.md`](bench/RESULTS.md) in this tree also describe v1.

## License

[MIT](LICENSE)
