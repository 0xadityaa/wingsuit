# Architecture

Wingsuit v2 is a nine-package [Blood](https://github.com/anomalyco/blood) workspace that compiles to one native binary. The core decides what to do and whether it is allowed. Everything that touches an operating system, a network or a process sits behind a service the core receives from outside.

- [Packages](#packages)
- [Execution engine](#execution-engine)
- [Services and capabilities](#services-and-capabilities)
- [Vision kernels](#vision-kernels)
- [Persistent Claude planner](#persistent-claude-planner)
- [Voice pipeline](#voice-pipeline)
- [Platforms and FFI](#platforms-and-ffi)

## Packages

Arrows point from a package to what it depends on. `cli` depends on every package; its remaining edges are left out to keep the diagram readable.

```mermaid
flowchart LR
    cli["cli<br/>commands, MCP, wiring"]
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
| [`core`](pkg/core) | Action language, pilot loop, safety gate, recipes, audit chain | 28 |
| [`cli`](pkg/cli) | Commands, MCP server, platform selection | 28 |
| [`voice`](pkg/voice) | Speech detection, speculative turns, recognition engines | 26 |
| [`platform_mac`](pkg/platform_mac) | Accessibility, capture, input and overlay on macOS | 23 |
| [`browser`](pkg/browser) | DOM snapshots and input over CDP; remote body protocol | 16 |
| [`models`](pkg/models) | Streaming planners and decision models | 16 |
| [`vision`](pkg/vision) | Frame comparison, secret masking, numbered marks | 11 |
| [`bench`](pkg/bench) | Benchmark suites, graders, Daytona commands | 10 |
| [`platform_linux`](pkg/platform_linux) | X11 capture and input on Linux | 7 |
| **Total** | | **165** |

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

Recipes never store screen coordinates, drags or steps that contain secrets. Voice turns do not use recipes.

### Tier 2: instant grammar

Commands such as "scroll down", common shortcuts and clicks on a named control are parsed locally, in several languages.

### Tier 3: streaming model

1. **Observe.** Send the screen as numbered text. Later turns send only what changed.
2. **Stream.** Parse each line as its newline arrives, up to 12 actions per turn by default.
3. **Gate and act.** Review every action against the current screen, then perform it.
4. **Settle.** Continue when the screen is still, for at most 1.5 s.
5. **Check.** `expect "Saved"` looks for new text for up to 1 s. If it appears, the run can finish in the same reply.

A screenshot is added for canvases, sparse trees, visual tasks and stalled runs. Only the newest one stays in the conversation, and older turns are compacted after turn 8. A run stops after 30 turns by default.

The pilot is in [`pkg/core/pilot.blood`](pkg/core/pilot.blood).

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

## Vision kernels

The kernels work directly on RGBA frames.

| Kernel | Used for |
|---|---|
| `sparse_diff_count`, `frame_changed` | Deciding whether the screen has settled |
| `mask_secure_elements` | Blacking out secret fields before a frame leaves the machine |
| `annotate_som` | Drawing numbered marks on a screenshot |
| `verify_vertical_scroll` | Confirming that a scroll moved the content |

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

## Voice pipeline

Silence has two deadlines, and work starts before either.

| After speech stops | What happens |
|---:|---|
| 180 ms | Start recognition, read the screen and warm the planner, all speculatively |
| 240 ms | End the turn if the transcript is an instant command |
| 520 ms | End the turn for everything else |

If you start talking again, the speculative work is discarded and nothing is performed. See [docs/voice.md](docs/voice.md) for latency and its limits.

## Platforms and FFI

One source tree builds for both systems. Each platform package has a Blood interface over a small native shim, and a stub stands in where the native libraries are missing.

| | macOS | Linux X11 | Browser over CDP |
|---|---|---|---|
| Screen as text | Accessibility tree | No | DOM snapshot |
| Screenshots | ScreenCaptureKit | X11 | CDP |
| Input | Accessibility, then CGEvent | XTest | CDP |
| Settling | Screen stream | Frame comparison | Page state |
| Stop | Esc twice, or a file | `SIGUSR1`, or a file | A file |

- On macOS, `ws_mac_*` functions come from an Objective-C shim. Linux links a C stub instead.
- On Linux, `ws_linux_*` functions come from a C shim. The same file compiles without X11 on macOS.
- `cli` detects the host when it starts and provides the matching layer.

**Remote bodies** split a run in two. `wingsuit body-server` sits next to the browser and performs actions; the controller keeps the planner, gate, approvals and audit log. See [docs/daytona-cloud.md](docs/daytona-cloud.md).

`pkg/models/realtime.blood` contains WebSocket clients for realtime models. It is a library only, and no command uses it yet.
