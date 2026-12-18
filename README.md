# wingsuit

An open computer-use agent for macOS, built to be fast and cheap. You tell it what you want, by voice or text, and it operates an app for you: it reads the screen, presses, types and moves through menus. It can do that on an app that is not in front, without taking your keyboard, pointer or focus.

It is a clean-room answer to OpenAI's [Skydive](https://openai.com/index/meet-skydive/). OpenAI published what Skydive does and how much faster it is, but no architecture, protocol or API. Wingsuit starts from those public claims and from models anyone can call today, and measures what each idea is worth.

![The HUD after a run](docs/img/done.png)

## Results

RESULTS_TABLE

Each row adds one idea to the row above it, with the same model on the same tasks. The full breakdown, per task and per run, is in the [benchmark report](docs/reports/05-benchmark.html) and in [`bench/RESULTS.md`](bench/RESULTS.md); the raw runs are in [`bench/results`](bench/results).

Read these with care:

- **This is our own benchmark**, 18 tasks we wrote. It is not OSWorld and is not comparable with numbers other projects publish. No other agent has been run on these tasks yet.
- **The model was reached through a subscription command-line tool**, which adds start-up time to every run. Direct API calls have not been measured.
- **The screenshot-only row ran in front; the other rows ran in the background.** A screenshot-and-click agent only works when its window is frontmost.
- **Times are medians of the runs that passed.** Read the pass count next to each one.

## The idea in one minute

A classic computer-use agent runs a strict cycle: take a screenshot, send it to a model, wait for one action, perform it, sleep, repeat. Every action costs a full model round trip and every round trip carries a picture.

| Classic loop | Wingsuit |
|---|---|
| Screenshot every turn | The screen as text, from the accessibility tree. A screenshot only when the text is not enough |
| One action per model reply | Many actions per reply, up to the next point where the model has to look |
| Act after the reply finishes | Each action runs the moment its line arrives |
| Sleep a fixed time after acting | Continue as soon as the screen is still |
| JSON tool calls | One short text line per action (`click 12`) |
| Ask a model on every repeat of a task | Replay the steps that worked last time, with no model, and fall back to the model if the screen has changed |
| Take over the screen | Press and type through accessibility, in an app that stays in the background |
| Ask a large model if each action is safe | Local rules first; a small decision model only for unclear cases |
| Cloud speech recognition | On-device speech model |

## Try it

Requirements: macOS 14 or later, Apple Silicon, Swift 6 (Xcode 16 or later).

```sh
swift build
.build/debug/wingsuit demo        # simulated desktop and model: no permissions, keys or network
swift test                        # 28 tests
```

### Run it on your Mac

```sh
.build/debug/wingsuit doctor --request      # opens the macOS permission prompts

# No API key needed if you have Claude Code or Codex installed and signed in:
export WINGSUIT_MODEL=claude-cli:haiku

.build/debug/wingsuit run "work out 17 times 23" --app Calculator --background
.build/debug/wingsuit run "work out 17 times 23" --app Calculator --background   # second time: replays, no model
.build/debug/wingsuit see --app Finder      # print what the agent perceives, with timings
.build/debug/wingsuit bench --suite hangar --modes script   # 12 tasks, no model, about 20 s
```

Permissions are granted to the app that launches wingsuit, usually your terminal.

| Permission | Used for | Required |
|---|---|---|
| Accessibility | reading the element tree, pressing controls, sending input | yes |
| Screen Recording | screenshots; knowing when the screen has settled | no, it falls back to the tree |
| Input Monitoring | yielding to your mouse, Esc-Esc to stop, ⌥Y to approve, push-to-talk | recommended |
| Microphone | voice | only for voice |

### The app

```sh
scripts/make-app.sh && open dist/Wingsuit.app
```

| Key | Does |
|---|---|
| ⌃⌥Space | Open the command bar over whatever app is in front |
| hold Right ⌥ | Say the task instead of typing it |
| ⌥Y / Esc | Allow or decline a step that needs your OK |
| Esc Esc | Stop |

![The command bar](docs/img/command-bar.png)

Steps that look hard to undo (send, delete, pay, submit) stop and wait for you. Saved recipes ask again every time they replay.

![A step waiting for approval](docs/img/approval.png)

### Models

A model is named `provider:model`, with `--model` or `WINGSUIT_MODEL`.

| Provider | Example | Needs |
|---|---|---|
| `claude-cli` | `claude-cli:haiku` | Claude Code installed and signed in. No key |
| `codex-cli` | `codex-cli:gpt-6-luna` | Codex installed and signed in. No key |
| `anthropic` | `anthropic:claude-haiku-5-5` | `ANTHROPIC_API_KEY` |
| `openai`, `gemini`, `groq`, `cerebras`, `openrouter` | `groq:<model id>` | that provider's key variable (`wingsuit doctor` lists them) |
| `ollama`, `lmstudio` | `ollama:<model name>` | a local server; nothing leaves the Mac |

The safety gate's second tier turns on with `GEMINI_API_KEY` (`gemini-decision-2`) or `TYPESAFE_API_KEY` (Jev).

Screen contents and your task text are sent to whichever model provider you choose. Speech never leaves the Mac.

## Architecture

One Swift package, one target per layer. Dependencies point one way: the tools use the Mac, voice and model layers, and all of them use the core. The core has no macOS interface code in it, which is why the loop can be tested with no permissions.

| Layer | What it does | Code |
|---|---|---|
| Core loop | Observe, stream the plan, check each line, gate it, act, wait for the screen | `Sources/WingsuitCore/Pilot.swift` |
| Recipes | Record a run that worked; replay it with no model; hand over to the model when it stops fitting | `Sources/WingsuitCore/Recipe.swift` |
| Audit log | Every action, its target, the gate's verdict and who approved it, in a hash-chained file | `Sources/WingsuitCore/Recipe.swift` |
| Perception | Accessibility tree as text with stable element numbers; screen stream for settle detection; per-window screenshots for covered windows | `Sources/WingsuitMac/AXReader.swift`, `ScreenWatcher.swift` |
| Action | Accessibility press, focus-and-type, popup options, menu-bar commands; synthetic pointer only as a last resort | `Sources/WingsuitMac/Hands.swift`, `MacEnvironment.swift` |
| Safety gate | Tier 1 local rules, tier 2 decision model | `Sources/WingsuitCore/Gate.swift`, `Sources/WingsuitModels/Deciders.swift` |
| Watchdog | Your input outranks the agent's; approval keys never leak into the app | `Sources/WingsuitMac/Watchdog.swift` |
| Planner models | Any model that streams text, by API or through a subscription tool | `Sources/WingsuitModels` |
| Voice | Speech to a task, on device (Parakeet via FluidAudio) | `Sources/WingsuitVoice` |
| App | Command bar, HUD, menu-bar item | `Sources/WingsuitApp` |
| Benchmark | `wingsuit bench` and Hangar, the test app it drives | `Sources/wingsuit/Bench.swift`, `Sources/hangar` |

The deep dive lives in five reports under [`docs/reports`](docs/reports). Open them in a browser:

1. `01-architecture-map.html`: the layers, and one command followed through all of them
2. `02-latency-cost-lab.html`: a simulator for where time and money go
3. `03-perception-action-lab.html`: how the agent sees and acts
4. `04-safety-gate-lab.html`: the gate, the decision models, and who is in charge
5. `05-benchmark.html`: the measured results, every run inspectable

The series plan is in [`docs/SERIES.md`](docs/SERIES.md).

## The benchmark

```sh
swift build
.build/debug/wingsuit bench --models claude-cli:haiku --modes tree,settle,batch,wingsuit,replay --runs 3
.build/debug/wingsuit bench --models claude-cli:haiku --modes classic      # takes over the screen while it runs
python3 scripts/report.py                                                  # rebuilds the report and RESULTS.md
```

- **Hangar** (`Sources/hangar`) is a small SwiftUI app with 12 scenes: forms, toggles, a popup, a stepper, a three-step wizard, a confirmation sheet, a 30-row table, a canvas with no accessibility, and a dialog that interrupts half-way. It writes its state to a file, and that file is what gets graded.
- **Real apps**: TextEdit, Calculator, Finder, System Settings, Safari (a local web form) and Dictionary. Each is graded by the screen's text, a file on disk, or the agent's answer. An app you already have open is never touched; the task is skipped.
- **Modes** are an ablation ladder: `classic`, `tree`, `settle`, `batch`, `wingsuit`, then `replay` (a saved recipe, no model) and `script` (a reference solution, to check the harness itself).

## What works today

| Part | State |
|---|---|
| Core loop, recipes, audit log, gate | 28 unit tests pass |
| Live on macOS, in the background | Measured: see Results |
| Claude through Claude Code, Codex through the Codex CLI | Run live |
| Anthropic and Chat Completions API clients, Gemini Decision and Jev clients | Written from the vendors' documentation; **not yet run against the live APIs** (no keys were available) |
| The app: command bar, HUD, approval, replay | Run live |
| Voice in the app, push-to-talk | Transcription measured (4.1 s of speech in 120 to 146 ms on an M2); microphone capture and push-to-talk **not yet run** |
| The safety gate's second tier | **Not yet run live**; every benchmark run used local rules only |

Known gaps: single display only; the safety word lists are English heuristics and have not been red-teamed; a sheet that belongs to a covered window is missing from background screenshots; recipes replay actions, not answers, so a question ("what version is this?") is better asked with `--no-recipe`; a recipe matches the task text exactly, with no parameters yet.

## How this differs from Skydive

Skydive streams live desktop video and raw audio into a model trained for that, on a private inference stack. No public API offers that today, so wingsuit gets its speed a different way: it avoids sending pixels when it can, removes model round trips rather than making each one faster, and stops asking the model at all for work it has done before. Where a task is purely visual (a canvas, a game, a video) Skydive's approach has an advantage that wingsuit does not match.

## License

MIT. FluidAudio is Apache-2.0; the Parakeet model has its own license.
