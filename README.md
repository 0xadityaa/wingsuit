<p align="center"><img src="brand/wingsuit-banner.svg" width="840" alt="Wingsuit — Open computer use at native speed."></p>

# Wingsuit

**An open computer-use agent that reads the screen as text, plans many actions per model reply, and replays what already worked with no model at all.**

Wingsuit v2 is one native binary, written in [Blood](https://github.com/anomalyco/blood). It drives macOS apps through accessibility, Chrome and Chromium through the DevTools protocol, Linux X11 desktops through screenshots, and remote browsers in a [Daytona](https://www.daytona.io) sandbox.

[Architecture](ARCHITECTURE.md) · [Benchmarks](BENCHMARKS.md) · [Security](SECURITY.md) · [Contributing](CONTRIBUTING.md) · [Changelog](CHANGELOG.md) · [v1 in Swift](https://github.com/0xadityaa/wingsuit/tree/v1-swift)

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
| Hangar on a local Chrome | `wingsuit` 11/12 at 2,465.5 ms, `replay` 11/12, `classic` 11/12 at 11,666 ms | [`hangar_local.json`](bench/results/h2h/hangar_local.json) |
| Five live public sites, passed in at least one of three runs | Haiku 5/5, GPT-6 Luna through Codex 5/5 | [`web_h2h.json`](bench/results/h2h/web_h2h.json) |
| The same sites, counting every run | Haiku 14/15, GPT-6 Luna 11/15 | [`web_h2h.json`](bench/results/h2h/web_h2h.json) |
| Safety regression suite | 32/32 | [`safety.json`](bench/results/v2-blood/safety.json) |
| Offline speed suite (simulated desktop and model) | 740/740 | [`speed.json`](bench/results/v2-blood/speed.json) |

¹ As reported by the Claude CLI. Recomputing from token counts and the price table stored in the receipts gives figures about 7× higher. [Why this matters](BENCHMARKS.md#cost-figures).

**Read these with care.** The Hangar and MiniWoB++ results are single runs, and we wrote Hangar, so expect noise. On Daytona, this round passed more tasks than the last one but was slower in every mode, including `replay`. The live results come from build `87f459fc`; the final build `ee6e1b0d` has only offline ones. [BENCHMARKS.md](BENCHMARKS.md) has every task, every caveat and the commands to reproduce the runs.

## How it is fast

| Classic screenshot loop | Wingsuit |
|---|---|
| Sends a picture every turn | Sends the screen as text, with a screenshot only when text is not enough |
| One action per model reply | Up to 12 actions per reply |
| Acts after the reply finishes | Runs each action as soon as its line arrives |
| Sleeps for a fixed time after acting | Continues once the screen is still |
| Spends another turn to check the result | Checks `expect "Saved"` locally, in the same reply |
| Asks the model again for a repeated task | Replays the recipe, and returns to the model if the screen has changed |
| Asks the model to scroll | Runs simple commands from a local grammar |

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
| Size on disk⁵ | **9.72 MiB** | 152.6 MiB | 117.4 MiB |
| Shared risky probes caught⁶ | 24/24 | 24/24 | 23/24 |
| Harmless probes flagged | 0/6 | 0/6 | 3/6 |
| Median time per safety check | 2.3 µs | 250 µs | 0.4 µs |

⁴ `--version` for Wingsuit, `--help` for the others; 20 new processes each, on a busy machine.
⁵ A compiled binary against source checkouts. Freefall's includes its virtual environment; Opensky's has no `node_modules`.
⁶ Wingsuit was fixed against these probes after first missing three. For Opensky, we tested only its `needsReview` rule.

**[See the full head-to-head](BENCHMARKS.md#head-to-head-comparison)** for engine overhead, pointing, live sites and caveats. Receipts are in [`bench/results/h2h`](bench/results/h2h).

**OpenAI Skydive is not in the tables** because it has no public CLI or API. [OpenAI reports](https://openai.com/index/meet-skydive/) about 2 minutes per OSWorld 2.1 task, against 11 minutes for its earlier computer use. We have not run Wingsuit on OSWorld 2.1.

The projects also differ in design:

| | Main input | Open source | Platforms | Notable |
|---|---|---|---|---|
| **Wingsuit v2** | Accessibility tree or DOM as text; screenshots on demand | MIT | macOS, Linux X11, Chrome over CDP, remote browser | Recipe replay, streamed multi-action plans, model-checked safety design |
| Classic screenshot loop | A screenshot every turn | Varies | Any | Simple and general; one model call per action |
| [Skydive](https://openai.com/index/meet-skydive/) | Live desktop video and microphone audio | No | ChatGPT desktop app for macOS | Continuous perception; no published API or architecture |
| [Freefall](https://github.com/walidboulanouar/freefall) | Streamed screen and voice | MIT | macOS; Windows and Linux in preview | Native app, many providers, realtime voice |
| [Opensky](https://github.com/saadkamal/opensky) | Voice, with screenshots on demand | MIT | macOS, Windows, Linux | Local Whisper; its author reports a 266 ms voice scroll |
| [Skyfall](https://github.com/PycKamil/skyfall) | macOS screen, read locally | MIT | macOS | Swift 6, local-first planning |
| [openSkydive](https://github.com/ThinkFlowLab/openSkydive) (ThinkFlowLab) | Desktop apps, by text or voice | Apache 2.0 | macOS, Windows, Linux | Any model; also drivable from MCP clients |
| [OpenSkydive](https://github.com/approximatelabs/OpenSkydive) (Approximate Labs) | Screen, watched in a closed loop | Apache 2.0 | Linux X11; macOS experimental | Open 9B model, served from an NVIDIA GPU |
| [Wingsuit v1](https://github.com/0xadityaa/wingsuit/tree/v1-swift) | macOS accessibility tree | MIT | macOS | Swift 6, menu-bar app, on-device speech |

Choose something else if you need a finished desktop app: v2 is a command-line tool and does not include v1's menu-bar app. For purely visual work such as games or video, a system that streams frames has an advantage that Wingsuit does not match.

## Quickstart

You need one of:

- **macOS 15 or later** on Apple Silicon, with the Xcode Command Line Tools
- **Linux x86-64** with glibc 2.27 or later, Clang 16 or later, and the X11 headers: `sudo apt-get install clang libx11-dev libxtst-dev libxext-dev`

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

### Release build

Measured on an Apple M2 Mac. Size, cold start and memory come from [`footprint.json`](bench/results/h2h/footprint.json).

| | |
|---|---|
| Binary size | 9.72 MiB (10,188,997 bytes) |
| Cold start (`--version`, 20 runs) | 7.2 ms median, 6.6 ms minimum |
| Engine loop, no model or screen ([`speed.json`](bench/results/v2-blood/speed.json)) | `search` 0.016 ms, `click` 0.012 ms, `form-10` 0.046 ms |
| Memory | 9.9 MiB maximum RSS, 1.67 MiB peak footprint |
| Tests | 240/240 on macOS; 235 passed and 1 macOS-only skip on Linux x86-64, from a slightly earlier Wave 8 build |
| Contract | 293 [golden vectors](bench/vectors/contract.json) run against the real parser, grammar, gate and MCP server |
| Lint | 0 findings across 9 packages |
| CI packages | Linux x86-64 and macOS arm64 archives with a verified `SHA256SUMS` |

## Commands

| Command | What it does |
|---|---|
| `wingsuit demo` | Simulated desktop and model, offline |
| `wingsuit doctor [--request]` | Check permissions, keys and tools |
| `wingsuit doctor --json` | The same as JSON; exits with 1 if something needs fixing |
| `wingsuit doctor --save-frame FILE` | Save one picture of the screen, with password fields blacked out |
| `wingsuit see` | Print what the agent sees |
| `wingsuit run "task"` | Carry out a task |
| `wingsuit listen [--live]` | Voice control on macOS: hold Right Option, or go hands-free with `--live` |
| `wingsuit transcribe FILE.wav` | Transcribe a recording |
| `wingsuit mcp` | Serve MCP tools over stdio |
| `wingsuit body-server` | Expose a browser to a remote Wingsuit |
| `wingsuit bench --suite NAME` | Offline: `speed`, `safety`, `everyday`, `context-risk`, `languages`, `scroll-matrix`. In a browser: `hangar`, `miniwob`, `real` |
| `wingsuit recipes [list\|clear]` | Manage saved recipes |
| `wingsuit audit [show\|verify]` | Read the audit log or verify its hash chain |
| `wingsuit daytona …` | Manage Daytona sandboxes |

`see`, `run`, `listen`, `mcp` and `bench` accept `--cdp PORT` for a local browser or `--remote-body URL` for a remote one. Run `wingsuit --help` for every option.

## Models and voice engines

Name a model as `provider:model`, with `--model` or `WINGSUIT_MODEL`.

| Type | Supported |
|---|---|
| Signed-in CLIs, no key | `claude-cli`, `codex-cli`, `opencode-cli`, `agy-cli` |
| Hosted APIs | `anthropic`, `openai`, `gemini`, `groq`, `cerebras`, `deepseek`, `openrouter`, `xai` |
| Local servers | `ollama`, `lmstudio`, `llamacpp` |
| Hosted speech | Groq, OpenAI, Deepgram |
| Local speech | whisper.cpp server, `whisper-cli` |

`claude-cli:haiku` has the full v2 benchmark receipts. `codex-cli:gpt-6-luna` has only a small set of [head-to-head runs](BENCHMARKS.md#track-5-real-models-on-real-pages). Setup, defaults and privacy notes are in [docs/providers.md](docs/providers.md).

### Voice latency

In an **offline simulation**, "Scroll down" finishes 270 ms after speech ends when speech recognition takes 60 ms, 290 ms when it takes 80 ms, and 360 ms when it takes 150 ms. **The total stays under 300 ms only if recognition takes less than about 90 ms.** We have not benchmarked a live microphone or hosted speech service end to end. See [docs/voice.md](docs/voice.md).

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

| Tool | What it does |
|---|---|
| `wingsuit_see` | Return the current screen, optionally with an image |
| `wingsuit_act` | Run up to 40 action lines |
| `wingsuit_run` | Carry out a whole task; needs a model |
| `wingsuit_verify_audit` | Verify the audit log |

Nobody can approve a step over stdio, so with `--cdp`, `--remote-body` or on Linux, risky actions are declined. On the macOS desktop, approval appears on screen.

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

The model checker explores an **abstract state machine** of the safety design. Separate tests exercise the real `review_action` and `run_pilot` code on specific cases. Neither proves the implementation safe for all inputs, and the gate has not been red-teamed. Read [SECURITY.md](SECURITY.md) and [docs/safety-and-verification.md](docs/safety-and-verification.md) before pointing Wingsuit at anything important.

Your task and the screen contents go to the model provider you choose. Hosted speech engines receive your audio.

## Documentation

| Document | Covers |
|---|---|
| [ARCHITECTURE.md](ARCHITECTURE.md) | Packages, execution engine, capabilities, FFI |
| [BENCHMARKS.md](BENCHMARKS.md) | Method, results, reproduction, caveats |
| [SECURITY.md](SECURITY.md) | Threat model, defences, known limits, reporting |
| [docs/providers.md](docs/providers.md) | Models, decision models, speech engines |
| [docs/voice.md](docs/voice.md) | Speculative voice pipeline and latency |
| [docs/daytona-cloud.md](docs/daytona-cloud.md) | Remote browser setup |
| [docs/safety-and-verification.md](docs/safety-and-verification.md) | Gate behaviour, model checking, tests |
| [`brand/`](brand) | Precision Cursor Wing logo: mark, wordmark, banner and icon |

The original Swift 6 implementation is archived at the [`v1-swift`](https://github.com/0xadityaa/wingsuit/tree/v1-swift) tag. The [project page](docs/index.html), [reports](docs/reports), [series plan](docs/SERIES.md) and [`bench/RESULTS.md`](bench/RESULTS.md) in this tree also describe v1.

## License

[MIT](LICENSE)
