# wingsuit

An open computer-use agent for macOS, built to be fast and cheap. You tell it what you want, by voice or text, and it operates your Mac: it reads the screen, clicks, types and moves between apps.

It is a clean-room answer to OpenAI's [Skydive](https://openai.com/index/meet-skydive/). OpenAI published what Skydive does and how much faster it is, but no architecture, protocol or API. Wingsuit starts from those public claims and from models anyone can call today.

> **Status: early.** The core loop is tested. The macOS layers compile but have not been run live yet. See [What works today](#what-works-today) before relying on anything.

## The idea in one minute

A classic computer-use agent runs a strict cycle: take a screenshot, send it to a model, wait for one action, perform it, sleep, repeat. Every action costs a full model round trip and every round trip carries a picture.

Wingsuit changes the shape of that cycle:

| Classic loop | Wingsuit |
|---|---|
| Screenshot every turn | The screen as text, from the accessibility tree. A screenshot only when the text is not enough |
| One action per model reply | Many actions per reply, up to the next point where the model has to look |
| Act after the reply finishes | Each action runs the moment its line arrives |
| Sleep a fixed time after acting | Watch the screen stream and continue once it is still |
| JSON tool calls | One short text line per action (`click 12`) |
| Ask a large model if each action is safe | Local rules first; a small decision model only for unclear cases |
| Cloud speech recognition | On-device speech model |

## Try it without any setup

```sh
swift build
.build/debug/wingsuit demo
```

`demo` runs the real loop against a simulated desktop and a simulated model, once in classic shape and once in wingsuit shape. It needs no permissions, keys or network. On the same five-action task it prints 6 turns and 8.9 s for classic, 3 turns and 2.4 s for wingsuit. Those timings are inputs to a simulation. They show what the loop's shape is worth, not real-world speed.

```sh
swift test        # 22 tests
```

## Run it on your Mac

Requirements: macOS 14 or later, Apple Silicon, Swift 6 (Xcode 16 or later).

```sh
.build/debug/wingsuit doctor --request   # opens the macOS permission prompts
export ANTHROPIC_API_KEY=...             # or OPENAI_API_KEY + WINGSUIT_MODEL
.build/debug/wingsuit see                # print what the agent perceives, with timings
.build/debug/wingsuit run "open Notes and write a haiku about gravity" --trace trace.json
.build/debug/wingsuit listen             # hold Right Option, speak, release
```

Permissions are granted to the app that launches wingsuit, usually your terminal.

| Permission | Used for | Required |
|---|---|---|
| Accessibility | reading the element tree, pressing controls, posting input | yes |
| Screen Recording | screenshots, knowing when the screen has settled | no, it falls back to the tree |
| Input Monitoring | yielding to your mouse, Esc-Esc to stop, push-to-talk | recommended |
| Microphone | `listen` | only for voice |

While it runs: **move the mouse or type and it pauses**. **Esc twice stops it.** Steps that look hard to undo wait for **Option+Y**; Esc declines, and so does 30 seconds of silence.

### Models

| Variable | Meaning |
|---|---|
| `ANTHROPIC_API_KEY` | Use Claude. Default model `claude-haiku-5-5`, chosen for speed and price; thinking is off and effort is low |
| `OPENAI_API_KEY`, `WINGSUIT_MODEL`, `OPENAI_BASE_URL` | Any Chat Completions server: OpenAI, Gemini's compatibility endpoint, Groq, Cerebras, OpenRouter, a local server |
| `WINGSUIT_MODEL` | Override the model id |
| `GEMINI_API_KEY` | Turns on the safety gate's second tier with `gemini-decision-2` |
| `TYPESAFE_API_KEY`, `WINGSUIT_DECIDER=jev` | Use Jev for the second tier instead |

Screen contents and your task text are sent to whichever model provider you configure. Speech never leaves the Mac.

## Architecture

One Swift package, one target per layer. Dependencies point one way: the command-line tool uses the Mac, voice and model layers, and all of them use the core. The core has no macOS interface code in it, which is why the loop can be tested with no permissions.

| Layer | What it does | Code |
|---|---|---|
| Voice | Speech to a task, on device (Parakeet via FluidAudio, the engine the Hex app used) | `Sources/WingsuitVoice` |
| Perception | Accessibility tree as text with stable element numbers; a continuous screen stream for screenshots and settle detection | `Sources/WingsuitMac/AXReader.swift`, `ScreenWatcher.swift` |
| Core loop | Observe, stream the plan, check each line, gate it, act, wait for the screen | `Sources/WingsuitCore/Pilot.swift` |
| Planner models | Any model that streams text | `Sources/WingsuitModels/Planners.swift` |
| Safety gate | Tier 1 local rules, tier 2 decision model (Gemini Decision or Jev) | `Sources/WingsuitCore/Gate.swift`, `Sources/WingsuitModels/Deciders.swift` |
| Watchdog | Your input always outranks the agent's | `Sources/WingsuitMac/Watchdog.swift` |
| Action | Accessibility press and set-value first, synthetic mouse and keyboard as fallback | `Sources/WingsuitMac/Hands.swift` |
| Overlay | Shows where the agent is acting and what it is waiting for | `Sources/WingsuitMac/Overlay.swift` |
| Trace | Times every phase of every turn | `Sources/WingsuitCore/Trace.swift` |

The deep dive lives in four interactive reports under [`docs/reports`](docs/reports). Open them in a browser:

1. `01-architecture-map.html`: the layers, and one command followed through all of them
2. `02-latency-cost-lab.html`: a simulator for where time and money go
3. `03-perception-action-lab.html`: how the agent sees and acts
4. `04-safety-gate-lab.html`: the gate, the decision models, and who is in charge

The series plan is in [`docs/SERIES.md`](docs/SERIES.md).

## What works today

| Part | State |
|---|---|
| Core loop, action format, tree text and diffs, safety rules, fast path | 22 unit tests pass |
| On-device transcription | Measured on an Apple M2: a 4.1 s spoken command transcribed correctly in 120 to 146 ms |
| Claude and Chat Completions clients, Gemini Decision and Jev clients | Written from the vendors' documentation; not yet run against the live APIs |
| Accessibility reader, screen stream, input, watchdog, overlay | Compile; not yet run live, because the session that built them had no macOS permissions |
| Microphone capture, push-to-talk | Not yet run |
| A real task, end to end, on a real desktop | Not yet done. This is the next milestone |

Known gaps: single display only; the safety word lists are English heuristics and have not been red-teamed; when the loop cancels a reply early, the provider's output-token count for that reply is lost; Claude's prompt cache needs a minimum prefix size that the system prompt alone may not reach.

## How this differs from Skydive

Skydive streams live desktop video and raw audio into a model trained for that, on a private inference stack. No public API offers that today, so wingsuit gets its speed a different way: it avoids sending pixels at all when it can, and it removes model round trips rather than making each one faster. Where a task is purely visual (a canvas, a game, a video) Skydive's approach has an advantage that wingsuit does not match.

## License

MIT. FluidAudio is Apache-2.0; the Parakeet model has its own license.
