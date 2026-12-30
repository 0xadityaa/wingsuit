# Architecture

Wingsuit v2 is a nine-package [Blood](https://github.com/anomalyco/blood) workspace that compiles to one native binary. The core decides what to do and whether it is allowed. Everything that touches an operating system, a network or a process sits behind a service the core receives from outside.

- [Packages](#packages)
- [Execution engine](#execution-engine)
- [Services and capabilities](#services-and-capabilities)
- [Safety gate](#safety-gate)
- [Acting on the right control](#acting-on-the-right-control)
- [Vision kernels](#vision-kernels)
- [Persistent Claude planner](#persistent-claude-planner)
- [Token and size budget](#token-and-size-budget)
- [Voice pipeline](#voice-pipeline)
- [Live sessions](#live-sessions)
- [MCP server](#mcp-server)
- [Local daemon](#local-daemon)
- [Desktop app (Tauri v2)](#desktop-app-tauri-v2)
- [Local files](#local-files)
- [Platforms and FFI](#platforms-and-ffi)
- [Contracts, diagnostics and packages](#contracts-diagnostics-and-packages)

## Packages

Arrows point from a package to what it depends on. `cli` depends on every package; its remaining edges are left out to keep the diagram readable.

```mermaid
flowchart LR
    cli["cli<br/>commands, MCP, daemon, wiring"]
    bench["bench<br/>suites, graders, Daytona"]
    mac["platform_mac<br/>AX, ScreenCaptureKit"]
    linux["platform_linux<br/>X11, XTest"]
    browser["browser<br/>CDP, body server"]
    models["models<br/>planners, deciders"]
    voice["voice<br/>VAD, speech recognition"]
    vision["vision<br/>diff, masks, marks"]
    core["core<br/>pilot, gate, recipes, audit"]

    cli --> bench
    cli --> mac
    cli --> linux
    bench --> browser
    bench --> models
    bench --> voice
    bench --> vision
    bench --> core
    browser --> vision
    browser --> core
    mac --> vision
    mac --> core
    linux --> vision
    linux --> core
    models --> core
    voice --> core
    vision --> core
```

| Package | Responsibility | Tests |
|---|---|---:|
| [`core`](pkg/core) | Action language, pilot loop, instant grammar, safety gate, recipes, workflows, events, audit chain | 106 |
| [`cli`](pkg/cli) | Commands, chat, live, MCP server, daemon, configuration, privacy, diagnostics | 80 |
| [`voice`](pkg/voice) | Speech detection, speculative turns, spoken stop, echo filter, recognition engines | 40 |
| [`platform_mac`](pkg/platform_mac) | Accessibility, capture, input, overlay and speech on macOS | 26 |
| [`browser`](pkg/browser) | DOM snapshots, tabs and input over CDP; remote body protocol | 25 |
| [`models`](pkg/models) | Streaming planners, realtime models, decision models, local server discovery | 30 |
| [`vision`](pkg/vision) | Frame comparison, scroll checks, secret masking, numbered marks | 17 |
| [`bench`](pkg/bench) | Benchmark suites, graders, Daytona commands | 17 |
| [`platform_linux`](pkg/platform_linux) | X11 capture and input on Linux | 10 |
| **Total** | | **351** |

All 351 Blood tests pass on macOS (plus 19 Rust tests in [`apps/desktop/src-tauri/`](apps/desktop/src-tauri)). The last Linux x86-64 run was on a Wave 8 build, with 235 passes and 1 macOS-only skip; Waves 9–10 have not run there yet.

## Execution engine

A run tries the cheapest tier that fits. Every tier sends its actions through the same safety gate.

```mermaid
flowchart LR
    task([Task]) --> recipe{"Saved recipe?"}
    recipe -->|yes| replay["Tier 1: replay<br/>no model"]
    recipe -->|no| simple{"Simple command?"}
    replay -->|screen changed| model
    simple -->|yes| instant["Tier 2: instant grammar<br/>no model"]
    simple -->|no| model["Tier 3: streaming model"]
    replay --> gate{{"Safety gate"}}
    instant --> gate
    model --> gate
    gate --> act["Act, then wait for the screen"]
    act -->|more to do| model
    act --> finish([Done])
```

### Tier 1: recipe replay

A clean run is saved under its app and normalised task. Replay finds each control again by semantic key, then by a unique role and label, then by a clearly best fuzzy match. If no control fits, the model takes over from the current screen.

Recipes never store screen coordinates, drags or steps that contain secrets. Voice turns, chats and runs with attached text do not use recipes.

**Workflows** ([`workflow.blood`](pkg/core/workflow.blood)) are named recipes with `{{variables}}`. A variable is always a whole `fill`, `select`, `type`, `expect` or `url` value. It is put into the parsed action, never into the line, so quotes or line breaks in a value cannot add an action. All values are checked before the first step. An imported file is parsed and written out again line by line, and refused if any step is unclear. A workflow stops when a step no longer fits, unless you pass `--fallback`.

### Tier 2: instant grammar

Commands such as "scroll down", common shortcuts and clicks on a named control are parsed locally, in several languages. The grammar reads the whole request and declines when it is not sure:

- **Requests with more than one part** go to the model, not half-done.
- **Browser shortcuts** such as "reload" run only when a browser is in front.
- **Spoken corrections** are applied first, in [`corrections.blood`](pkg/core/corrections.blood): "open Safari, actually open Notes" opens Notes. A word such as "actually" counts as a correction only after a pause, right before a new command, or between two opposites, and never inside text to be typed.

### Tier 3: streaming model

1. **Observe.** Send the screen as numbered text. Later turns send only what changed.
2. **Stream.** Parse each line as its newline arrives, up to 12 actions per turn by default.
3. **Gate and act.** Review every action against the current screen, then perform it.
4. **Settle.** Continue when the screen is still, for at most 1.5 s.
5. **Check.** `expect "Saved"` looks for new text for up to 1 s, and `expect "!Loading"` waits for text to go. If the check passes, the run can finish in the same reply.

A screenshot is added for canvases, sparse trees, visual tasks and stalled runs. A run stops after 30 turns by default. What stays in the conversation is covered under [Token and size budget](#token-and-size-budget).

The pilot is in [`pkg/core/pilot.blood`](pkg/core/pilot.blood).

### Modes that send no input

`point`, `--guide` and `--dry-run` are fields in `PilotConfig`, checked in the one function that every step passes through. The prompt also explains them, but nothing depends on the model obeying.

| Mode | Behaviour |
|---|---|
| Point | Finds the control by name or number, and asks a model only if that fails |
| Guide | Allows `point`, `say` and `done`. Input is refused, and its target is highlighted instead |
| Dry run | Runs the gate on each step and reports `allow`, `confirm` or `block`, with the reason |

A dry run needs more than skipping the action. Four other paths could still have an effect:

| Path | What a dry run does |
|---|---|
| Starting the app | Looks only at an app that is already running |
| `hover` | Counts it as input, because it moves the real pointer |
| Saving a recipe | Never saves one, because nothing happened |
| Replaying a recipe | Judges each saved step against the current screen, or against its saved label if it is not there yet. It does not hand over to a model |

The CLI prints one line per step. MCP returns the same verdicts from `wingsuit_act` and `wingsuit_run`.

## Services and capabilities

Blood functions declare what they need. The caller must provide it, and the compiler rejects the call otherwise.

| Core service | Provides |
|---|---|
| `Environment` | Observe, act and settle on a desktop or browser |
| `Planner` | Stream action lines from a model |
| `Decider` | Judge an action the local rules cannot |
| `InterruptSvc` | Kill switch and human input |
| `OverlaySvc` | Status and approval |
| `ClockSvc` | Time, real or virtual |
| `AuditSink` | Append to the audit log |

This has three practical effects:

- **`core` holds no operating-system grant.** It reaches files, the network or a screen only through a service it is given.
- **The same pilot runs everywhere.** A real Mac, a remote browser and a simulated desktop with a virtual clock are different layers under one loop.
- **Native code is limited to two packages.** `cli` allows FFI only for `platform_mac` and `platform_linux`.

Capabilities limit Blood code, not native code. A C or Objective-C shim runs with all of the process's privileges, so FFI permission is not a sandbox.

## Safety gate

[`gate.blood`](pkg/core/gate.blood) reviews every action. Its rules draw on two smaller modules:

| Module | What it holds |
|---|---|
| [`lexicon.blood`](pkg/core/lexicon.blood) | Word tables in 12 languages, and how they are matched: risky verbs, money, access, admin roles, network exposure, lost backups, and words that refuse or undo an action |
| [`exfil.blood`](pkg/core/exfil.blood) | Secrets on their way out: card numbers, IBANs, keys and passwords, typed where others can read them or packed into a web address |

Your own rules and the MCP `--allow-app` list are applied in the same place, after the built-in rules.

- **Context counts.** A button that only agrees, such as "Continue" or "OK", is judged by the text around it and the window title.
- **Refusals are not risks.** "Don't delete" and "Order history" name a risky word without doing it.
- **The tables are constants.** Checking a label allocates only that label's folded text.

See [docs/safety-and-verification.md](docs/safety-and-verification.md) for behaviour and limits.

## Acting on the right control

A page can change while a model thinks. "Beta" can become "Pay" in the same place.

- **Before acting**, the pilot reads the screen again if the element was last read more than 1.5 s ago, and compares what its ID means now with what it meant when the line was chosen.
- **In a browser**, the check also runs in the live page just before input, with the same role, name and visibility rules as the snapshot. It runs again after the pointer moves, because a hover can swap a button.
- **On a mismatch**, the action fails with `ERR_RELABELLED` before any input reaches the page, and the planner is told what changed.

**Swatches.** Small unlabelled controls report their background colour, so the text view shows `color=#1e90ff` where it used to show nothing. A canvas that is a plain strip of solid swatches is split into one button per colour. Mixed artwork still needs a screenshot.

**Scrolls.** A scroll reports a `ScrollOutcome`:

| Outcome | Meaning |
|---|---|
| `Moved` | The content was seen to move |
| `Still` | It was checked, and nothing moved |
| `Unknown` | The environment could not tell, so it claims neither |

## Vision kernels

The kernels work directly on RGBA frames.

| Kernel | Used for |
|---|---|
| `sparse_diff_count`, `frame_changed` | Deciding whether the screen has settled |
| `mask_secure_elements` | Blacking out secret fields before a frame leaves the machine |
| `annotate_som` | Drawing numbered marks on a screenshot |
| `verify_vertical_scroll`, `verify_vertical_scroll_at` | Confirming that a scroll moved the content |

`verify_vertical_scroll_at` is anchored to the pointer. It finds the moving region in a strip around that point, so a small embedded list is judged by itself and not lost in a still page.

**What the zero-allocation budget covers.** A function marked `@budget(max_heap_allocs: 0)` traps at run time on its first heap allocation. It is not a compile-time proof. Tests wrap two hot paths in that budget:

- `vision.frame_changed`, which includes `sparse_diff_count`
- voice capture and pumping, which also has `max_buffer_copies: 0`

The budget does **not** cover masking, scroll verification or `annotate_som`, which allocates its label text. Timings are in [BENCHMARKS.md](BENCHMARKS.md#vision-kernels).

## Persistent Claude planner

Before Wave 5, `claude-cli` started a new process for every turn. `ClaudeCliPlanner` now keeps one alive for the whole run and exchanges streaming JSON over its pipes.

- **Warm start.** The process launches before the first screen read, so the two overlap.
- **Small follow-ups.** Later turns send only the new message, because the process already holds the conversation.
- **Clean failure.** A turn that fails, times out or is cancelled kills the process. The next turn starts a new one with the full history.
- **No built-in tools.** Claude Code runs with its tools, settings and session storage turned off. It can only return text.

The child process is a linear `IoChild`. A linear value must be consumed exactly once, so the compiler refuses code that forgets to close it.

## Token and size budget

### Tokens

| Technique | What it does |
|---|---|
| Diffs by length | A diff is sent only when it is shorter than the whole screen |
| Ranges | Removed elements take one line: `- [4-9, 12]` |
| Notes once | Only new memory notes are sent. All of them are repeated after compaction |
| Compaction in blocks | From turn 8, old turns are rewritten only every 6 turns, first at turn 14, so the cached prefix stays the same in between |
| At most two screenshots | The first turn's and the newest one. The first goes at the first compaction |
| No duplicate pictures | An identical screenshot becomes "(screenshot unchanged)", unless the model asked to look |
| Three Anthropic cache breakpoints | The system prompt, the first message and the newest message |
| 1280-pixel limit | Linux screenshots are now resized too |

When a macOS or browser snapshot is cut short, its header says "more elements not shown". On Linux X11, the first turn says that there are no element IDs and which actions will not work, so the model does not waste a turn on them.

In four rounds beside a Wave 8 build, input tokens fell by 10.6% and cost by 12.0% on average, which is **not statistically conclusive**. See [the comparison](BENCHMARKS.md#hangar-on-a-local-chrome-wave-9) and [what is only estimated](BENCHMARKS.md#token-use-on-the-anthropic-api).

### Binary size

The compiler emits a separate copy of the run loop for each combination of services it runs with. `RoutedCliPlanner`, in [`providers.blood`](pkg/cli/providers.blood), puts `claude-cli`, `codex-cli`, `opencode-cli`, `agy-cli` and "no planner" behind one layer, so they share a copy.

| Build | Bytes | MiB |
|---|---:|---:|
| Wave 8 | 10,188,997 | 9.72 |
| Wave 9, final | 9,695,061 | 9.25 |

That is 493,936 bytes less, with every Wave 9 feature included. We attribute it mainly to the shared planner; no receipt breaks it down. To keep it that way, a new option should be a field in `RunArgs` or `PilotConfig`, not a new layer.

## Voice pipeline

Silence has two deadlines, and work starts before either.

| After speech stops | What happens |
|---:|---|
| 180 ms | Start recognition and read the screen, both speculatively |
| 240 ms | End the turn if the transcript is an instant command, but not dictation |
| 520 ms | End the turn for everything else |

The planner is warmed once the turn has ended. If you start talking again, the speculative work is discarded and nothing is performed. Saying "stop", "cancel" or "abort" by itself stops a run. See [docs/voice.md](docs/voice.md) for latency and its limits.

With `--speak`, macOS reads each outcome aloud. `ReplyEchoState` records what was said and when, so Wingsuit does not act on its own voice.

## Live sessions

`wingsuit live` opens a WebSocket to Gemini Live or OpenAI Realtime and gives the model one tool, `act(lines)`. Those lines run through the same function as `wingsuit_act`, so the gate, approvals, audit log and stop key all apply.

- **No action runs twice.** `RealtimeCallIds` drops a call whose ID was already seen, because OpenAI can report one twice.
- **Screenshots are sent only when the screen changes,** at most once a second.
- **An interruption cancels** any calls still waiting.
- **Silence ends the session** after 60 s, or `--idle-timeout`.

It has been tested offline only. See [docs/voice.md](docs/voice.md#live-sessions) for its limits.

## MCP server

`wingsuit mcp` serves 10 tools over stdio, or 7 with `--read-only`. The [README](README.md#mcp-server) lists them.

One task reads requests while the main thread owns the screen and the planner. `wingsuit_status` and `wingsuit_stop` are therefore answered during a run, and `wait: false` returns a run ID at once. X11 is not safe to use from two threads, so on a Linux desktop calls run one at a time. A stop lasts until the server restarts, so a client cannot undo yours.

## Local daemon

`wingsuit daemon` runs the same engine behind HTTP, server-sent events and an approvals endpoint, powering the [Tauri v2 desktop app](#desktop-app-tauri-v2). It also runs headless.

| Route | What it does |
|---|---|
| `GET /v1/health` | Version, and whether a run is active |
| `POST /v1/runs` | Start `{"task": "…", "mode": "act"}`; `mode` can also be `guide` or `dry-run`. Returns 202 and a run ID, or 409 if one is active |
| `GET /v1/runs/ID` | State, turns, actions and outcome |
| `POST /v1/runs/ID/stop` | Stop it |
| `GET /v1/events` | Events as they happen; `Last-Event-ID` resumes from the last 256 |
| `POST /v1/approvals/ID` | Answer an `approval.needed` event with `{"allow": true}` or `false`, once. No answer in 60 s means no |

```sh
wingsuit daemon --cdp 9222

# In another terminal:
TOKEN="$(cat ~/.wingsuit/daemon.token)"
curl -s -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  -d '{"task": "delete the Q3 draft", "mode": "dry-run"}' http://127.0.0.1:7833/v1/runs
curl -N -H "Authorization: Bearer $TOKEN" http://127.0.0.1:7833/v1/events
```

| Protection | Behaviour |
|---|---|
| Address | `127.0.0.1` only. No option changes that |
| Token | Always required, as a bearer token or `X-Wingsuit-Token`. A generated one is saved with mode `0600` in `~/.wingsuit/daemon.token`; `--token` sets your own |
| `Origin` header | Refused with 403, so a web page cannot call it |
| `Host` header | Must be `localhost`, `127.0.0.1` or `[::1]`, which stops DNS rebinding |
| `POST` | Needs `application/json` and a length; at most 1 MiB |
| Streams | At most two at a time, so control requests always get through |

Any program that can read the token can use the daemon, including its approvals. It does not run on a Linux X11 desktop; use `--cdp` or `--remote-body` there.

## Desktop app (Tauri v2)

[`apps/desktop/`](apps/desktop) pairs a lean Rust Tauri v2 shell (`3.34 MiB` arm64 executable with `--features custom-protocol`) with a React 19 + TypeScript + Tailwind frontend:

- **Supervisor & transport (`src-tauri/src/daemon.rs`):** uses only `std::net::TcpStream` for loopback `127.0.0.1` HTTP/1.1 + SSE (no `reqwest`, `tokio`, `hyper`, or `openssl`). Spawns `wingsuit daemon` without putting tokens in argv, reads `~/.wingsuit/daemon.token` (`0600`), reconnects `/v1/events` with `Last-Event-ID`, and kills/reaps managed children on stop or quit.
- **IPC boundary (`src-tauri/src/commands.rs`):** 14 typed commands (`daemon_status`, `daemon_start`, `daemon_stop`, `run_start`, `run_stop`, `run_get`, `approval_reply`, `cli_query`, `toggle_hud`, `hide_hud`, `open_control_center`, `set_hud_height`, `open_macos_settings`, `app_info`) and 4 events (`daemon-event`, `daemon-status`, `shortcut-toggle`, `navigate`). `cli_query` and `open_macos_settings` enforce strict allow-lists with zero shell interpolation.
- **Dual-window UI (`src/views/`):** floating translucent Spotlight HUD (`?view=hud`, `CmdOrCtrl+Alt+Space`) with mode switcher, approval countdown card, and Dry-Run verdict → **"Run it for real"**, plus a 5-section Control Center (`Overview`, `Workflows & Recipes`, `Models & Local`, `Safety & Privacy`, `Permissions & Doctor`) styled with Concept B branding and Levi-inspired 8-column micro status tile grids and a 3-state verification inspector.

## Local files

Everything is in `~/.wingsuit`, a folder that only you can open (mode `0700`).

| File | Holds |
|---|---|
| `config.json` | Defaults, app tips and safety rules; never a key |
| `recipes.json`, `workflows.json` | Saved steps |
| `audit.jsonl` | The hash-chained action log |
| `daemon.token` | The daemon's last generated token |
| `prices.json` | Your own [token prices](docs/providers.md#token-prices), if you add them |
| `stop` | Create it to stop a run |

## Platforms and FFI

One source tree builds for both systems. Each platform package has a Blood interface over a small native shim, and a stub stands in where the native libraries are missing.

| | macOS | Linux X11 | Browser over CDP |
|---|---|---|---|
| Screen as text | Accessibility tree | No | DOM snapshot |
| Screenshots | ScreenCaptureKit | X11 | CDP |
| Choosing a target | `--app`, `--window`, `--display` | The front window | `--tab` |
| Input | Accessibility, then CGEvent | XTest; `open` and `url` through `xdg-open` | CDP |
| Settling | Screen stream | Frame comparison | Page state |
| Stop | Esc twice, or a file | `SIGUSR1`, or a file | A file |

- On macOS, `ws_mac_*` functions come from an Objective-C shim. Linux links a C stub instead.
- On Linux, `ws_linux_*` functions come from a C shim. The same file compiles without X11 on macOS.
- `cli` detects the host when it starts and provides the matching layer.
- The real X11 code compiles only where the X11 headers are installed. A Mac checks the stub, and Linux CI checks the rest. The Wave 9 changes to it have not been through CI yet.
- There is no native Windows or Wayland body.

**Remote bodies** split a run in two. `wingsuit body-server` sits next to the browser and performs actions; the controller keeps the planner, gate, approvals and audit log. See [docs/daytona-cloud.md](docs/daytona-cloud.md).

## Contracts, diagnostics and packages

**Golden vectors.** [`contract.json`](bench/vectors/contract.json) holds 384 inputs and expected answers for the action language, line breaks, key combinations, instant grammar, gate, safety rules, workflows, events and MCP server. [`contract_tests.blood`](pkg/cli/contract_tests.blood) runs each against the real code. The answers are written in [`generate_vectors.py`](bench/vectors/generate_vectors.py), never copied from what the program printed, and CI fails if the two files disagree.

**Diagnostics.** `wingsuit doctor --json` prints `{healthy, checks}` for other programs and exits with 1 when something needs fixing. It says which keys are set, never their values. `--save-frame FILE` saves one picture with detected password fields blacked out, and sends no input. `--report FILE` writes the JSON without key values, your user name or home folders. `doctor` also looks for Ollama, LM Studio and llama.cpp on this computer, and lists their models.

**Events.** `--events-json`, on `run`, `point` and `workflow run`, writes one JSON object per line from `run.started` to `run.finished`. Each has a version, sequence number, run ID and time. Text for people moves to standard error.

**Release packages.** CI builds, tests and packs the Linux x86-64 and macOS arm64 binaries. A final job verifies each archive against the checksum its own platform wrote, then publishes both with one `SHA256SUMS` file as a workflow artifact.

**Brand.** [`brand/`](brand) holds the Precision Cursor Wing logo as a colour mark, dark and single-colour variants, a wordmark, the README banner and a 1024-pixel icon.
