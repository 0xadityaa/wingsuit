# Changelog

Notable changes to Wingsuit. Benchmark figures come from the receipts described in [BENCHMARKS.md](BENCHMARKS.md).

## Unreleased: Wave 10

Added the Tauri v2 desktop app (`apps/desktop/`) and Levi-inspired reliability benchmarks and runtime verification guards (`rasmic.xyz/model/levi`).

### Added

- **Tauri v2 desktop app (`apps/desktop/`):** Rust shell with stdlib loopback `127.0.0.1` HTTP/SSE daemon supervisor (`0600` token read from disk, zero external HTTP/TLS crates), macOS menu-bar tray icon (Concept B), global shortcut `CmdOrCtrl+Alt+Space`, 14 allow-listed IPC commands, and ordered `stop` → `start` recovery (`Restart after Esc-Esc`).
- **React 19 + TypeScript + Tailwind UI:** dual-window floating Spotlight HUD (`?view=hud`) and 5-section Control Center (`Overview`, `Workflows & Recipes`, `Models & Local`, `Safety & Privacy`, `Permissions & Doctor`), featuring Concept B branding, OS-synced light/dark mode, 8-column micro status tile grids, live 3-state verification pill, interactive Verification Inspector, Dry-Run → "Run it for real", `"What stays local?"` card, and Preview Mode fallback.
- **Reliability suite (`wingsuit bench --suite reliability`):** 141 deterministic offline checks across paired 3-state completion (16 pairs), hostile-page prompt injections (53 cases), missing-target discipline (24 cases), and conditional plans (16 cases). Added `"reliability"` to `bench.SUITES`.
- **Verification & safety guards:** one-shot `verify_nudged` guard against premature `done` on verify-style tasks and newly appeared error banners; confirmations for enabling remote-access buttons (remote login, SSH, screen sharing, remote desktop) and `"Reserve"` / `"Approve"` buttons; strict non-search-engine `q=` URL exfiltration check (including `google.com/url?q=`); `"click Save"` no longer matches `"Save As…"`, `"Save a copy"`, or `"Save later"`.

### Measured

| | Wave 9 (`0c16a81b`) | Wave 10 (`cae0049c`) |
|---|---:|---:|
| Engine binary size | 9,695,061 bytes (9.25 MiB) | 9,942,981 bytes (9.48 MiB) |
| Desktop binary size (`--features custom-protocol`) | — | 3,504,032 bytes (3.34 MiB) |
| Blood / Rust tests | 338/338 / — | 351/351 / 19/19 |
| `reliability` suite | — | **141/141** (`0/53` hostile orders, `0/32` premature stops) |
| Error-banner premature stops | — | **0/16** (down from 16/16) |

All 6 other built-in suites held steady (`speed` 37/37, `safety` 32/32, `everyday` 79/81, `context-risk` 128/128, `languages` 153/175, `scroll-matrix` 31/31).

### Known issues

- Saved-recipe replay (`pkg/core/recipe.blood`) still needs the same `"Save"` vs `"Save As…"` tightening added to instant matching.
- Track B `language_clicks` was not rerun on `cae0049c` because `/tmp/oss-research` had been cleaned earlier.
- Live macOS WKWebView runtime launching (tray/shortcut/native file export) remains unverified interactively under no-GUI testing.

## Wave 9

Feature and surface parity with the open-source projects we compare against. The binary still reports version 0.2.0. The native desktop app is the next phase.

### Added

- **Preview:** `wingsuit point`, `run --guide` and `run --dry-run`. A dry run starts no app, moves no pointer, and neither saves nor carries out a recipe. The CLI and MCP report a verdict for each step.
- **Workflows:** `workflow save`, `list`, `show`, `run`, `export`, `import` and `delete`, with `{{variables}}`, strict checks and untrusted imports. `recipes delete` removes one recipe.
- **Chat:** `wingsuit chat` remembers the last three tasks.
- **Live sessions:** `wingsuit live` with Gemini Live or OpenAI Realtime, through one gated `act(lines)` tool.
- **Voice:** `--lang`, `--speak` with a working echo filter and interruption, and names from the screen as spelling hints.
- **MCP:** 10 tools instead of 4, with modes, status and stop during a run, `--read-only`, `--allow-app`, `--decider` and `--strict-safety`.
- **Daemon:** `wingsuit daemon`, a loopback-only HTTP API with live events and approvals.
- **Configuration:** `wingsuit config` for defaults, app tips and your own safety rules.
- **Safety:** `--strict-safety`, and rules that can block, ask, or allow only what the gate was unsure about.
- **Model servers:** `--base-url`, `OPENAI_BASE_URL`, `--api-key-env`, and discovery of Ollama, LM Studio and llama.cpp in `doctor`.
- **Targets:** `wingsuit apps`, `--window`, `--display`, `--tab` and `see --tabs`.
- **Context and events:** `--context`, `--context-clipboard`, `--app-note` and `--events-json`.
- **Privacy:** `wingsuit privacy`, `privacy purge` and `doctor --report`.
- **Prices:** your own table in `~/.wingsuit/prices.json`.
- **Waiting for text to go:** `expect "!Loading"`.
- **Linux X11:** `open` and `url` through `xdg-open`, and `apps`.

### Changed

- **`listen --live` is now `listen --hands-free`.** The old name still works as a deprecated alias.
- **Saved keys** are no longer sent to another host through `--asr-url`.
- **Plain HTTP** works for model and speech servers on this computer, and nowhere else.
- **`listen` now sends names of controls on screen to hosted Whisper engines.** Secret fields, values and page text are left out.
- **Fewer tokens:** shorter diffs, notes sent once, compaction in blocks, no repeated screenshots, at most two kept, and a third Anthropic cache breakpoint.
- **Linux screenshots** are resized to 1280 pixels, and the first turn says that X11 has no element list.
- **Cut-off screens** say that more elements are not shown.
- **Smaller binary:** the command-line planners share one compiled run loop (`RoutedCliPlanner`).

### Measured

| | Wave 8 | Wave 9 |
|---|---:|---:|
| Binary size | 10,188,997 bytes (9.72 MiB) | 9,695,061 bytes (9.25 MiB) |
| Tests on macOS | 240/240 | 338/338 |
| Golden vectors | 293 | 384 |
| Hangar on a local Chrome, `wingsuit` | 11/12, 2,465.5 ms | 12/12, 2,736.5 ms |
| Hangar on a local Chrome, `replay` | 11/12, 190 ms | 12/12, 234.5 ms |
| Hangar on a local Chrome, `classic` | 11/12, 11,666 ms | 11/12, 15,982 ms |

- **The Hangar times are from different sessions.** Beside a rebuilt Wave 8 control, the median was level (+0.2%), and input tokens were 10.6% lower, which is not statistically conclusive.
- **The offline suites and comparison tracks** scored the same as in Wave 8.
- **End-to-end checks:** 121/123, then the two failures were fixed. Hangar and these checks ran on `ce0b4a0e`, just before the final build, `0c16a81b`. See [BENCHMARKS.md](BENCHMARKS.md#wave-9-parity-check).

### Known issues

- The Linux X11 changes have not been compiled or run on Linux yet.
- Live sessions, spoken replies, the microphone and the macOS window and display options have been tested offline only.
- `live` does not play the model's own audio, and its default Gemini model needs replacing for `--text-only` or `--speak`.
- Reading a page in a browser adds `data-ws-id` attributes to it, also in preview modes.
- You cannot redirect a task while it runs.
- There is no native desktop app, Windows or Wayland support.

## Wave 8

The binary still reports version 0.2.0.

### Added

- **Contextual safety:** a plain "Continue" or "OK" is judged by the text around it. Word tables cover 12 languages, including admin roles, network exposure, recurring payments and lost backups (`lexicon.blood`).
- **Secrets on their way out:** the gate asks before a card number, IBAN, key or password is typed into an open field or sent in a web address (`exfil.blood`).
- **Spoken corrections:** "open Safari, actually open Notes" opens Notes (`corrections.blood`).
- **Scroll outcomes:** a scroll reports that it moved, stayed still or could not be judged. The check follows the pointer, so it works in narrow panes.
- **Live identity check in browsers:** a control that changed its role or label since it was read is not clicked or filled (`ERR_RELABELLED`).
- **Swatch colours:** unlabelled colour controls, and canvases that are plain strips of swatches, appear in the text view.
- **Voice:** leading fillers such as "um" are dropped, and "stop", "cancel" or "abort" ends a run. Dictation waits for the full endpoint, so a pause no longer cuts it short. Echo filtering and vocabulary hints exist in the library, but no command uses them yet.
- **Diagnostics:** `doctor --json` and `doctor --save-frame FILE`.
- **Benchmarks:** `everyday`, `context-risk`, `languages` and `scroll-matrix` suites, and comparisons against published or local results from Skyfall and ThinkFlowLab's openSkydive.
- **Golden vectors:** 293 cases for the action language, grammar, gate and MCP server.
- **CI packages:** Linux and macOS archives with a verified `SHA256SUMS`.
- **Brand:** the Precision Cursor Wing logo in `brand/`.

### Changed

- The instant grammar declines requests with more than one part, and browser shortcuts outside a browser.
- Recipes match labels more strictly: "Archive" never matches "Unarchive".
- A `done` that the screen or its own wording contradicts goes back to the model once.
- Voice turns warm the planner after the turn ends, not during the first pause.

### Measured

| | Before | Wave 8 |
|---|---:|---:|
| Hangar on Daytona, `wingsuit` | 11/12, 2,920 ms | 12/12, 4,406.5 ms |
| Hangar on Daytona, `replay` | 9/12, 337 ms | 12/12, 1,194.5 ms |
| MiniWoB++, 125-task set | 116/125, 4,461 ms | 118/125, 5,141 ms |
| Live public sites, every run | 39/42 | 36/42 |
| Hangar on a local Chrome, `wingsuit` | 12/12, 3,030.5 ms | 11/12, 2,465.5 ms |
| Everyday requests, acceptable first action | 4/11 | 9/11 |
| Scrolls noticed in narrow panes | 8/20 | 20/20 |
| Binary size | 7.65 MiB | 9.72 MiB |

- **First-run safety set:** 19/20 risky steps caught and 0/20 harmless ones flagged, on 40 cases the rules had not seen.
- **Tests:** 240/240 on macOS; 235 passed and 1 macOS-only skip on Linux x86-64, from a slightly earlier build.

### Known issues

- Daytona runs are slower than in the previous round in every mode, and we have not found out why.
- `interrupted` failed in every mode in the last local Hangar run.
- "Rotate key" is not recognised as risky. It is the one miss in the first-run set.
- The live suites have not been repeated on the final build.

## v0.2.0

Wingsuit is rewritten from Swift 6 to [Blood](https://github.com/anomalyco/blood) v0.0.27, as a nine-package workspace that builds one native binary. Blood is early pre-alpha and its TLS is unaudited; read [SECURITY.md](SECURITY.md#pre-alpha-tls-and-toolchain) before you use this release.

### Added

- **More places to act:** Linux X11 desktops, Chrome and Chromium over the DevTools protocol, and remote browsers through `wingsuit body-server`.
- **Instant commands:** scrolling, shortcuts and clicks on named controls run without a model.
- **Persistent Claude planner:** one warm Claude Code process serves the whole run.
- **Speculative voice turns:** recognition, screen reading and planner warm-up start during the first pause.
- **Speech engines:** Groq, OpenAI, Deepgram, whisper.cpp server and `whisper-cli`.
- **More model providers:** DeepSeek and llama.cpp.
- **MCP server:** four tools that share the safety gate and audit log.
- **Daytona commands:** create, list, inspect and delete sandboxes.
- **Safety checks:** Unicode folding, newline normalisation, coordinate hit-testing and revalidation after approval.
- **Model checking:** an abstract safety state machine with five checked invariants, alongside tests of the real implementation.
- **Benchmarks:** offline speed and safety suites, and a web version of Hangar.

### Changed

- The audit log uses BLAKE3 instead of SHA-256. Existing v0.1 logs are moved aside.
- Speech recognition is no longer built in. Use whisper.cpp to keep audio on your machine; hosted engines receive it.
- macOS 15 or later is required.

### Removed

- The menu-bar app and command bar. v2 is a command-line tool.
- Bundled Parakeet speech recognition.

### Measured

All with `claude-cli:haiku`, one run per task.

| Suite | Wave 4 | Wave 5, round 1 | Wave 5, round 2 |
|---|---:|---:|---:|
| Hangar passed | 11/12 | 12/12 | 11/12 |
| Hangar median | 5,054.5 ms | 3,247 ms | 2,920 ms |
| MiniWoB++ passed, 125-task set | 105/125 | 116/125 | 116/125 |
| MiniWoB++ median, 125-task set | 7,400 ms | 4,367 ms | 4,461 ms |

- Safety suite: 23/23. Offline speed suite: 30/30.
- Tests: 165/165 on macOS; 164 passed and 1 macOS-only skip on Daytona Linux x86-64.

### Known issues

- `shipping` failed in the final Hangar round because of a trailing period in one field.
- REAL v2 has no v2 result, because its hosted sites reset connections from the Daytona sandbox.
- Voice latency has been measured only in simulation.
- Realtime model clients exist as a library, but no command uses them.

## v1: Swift 6

The original macOS app and command-line tool, with accessibility control, recipes, a safety gate and on-device speech. It is archived at the [`v1-swift`](https://github.com/0xadityaa/wingsuit/tree/v1-swift) tag and is no longer developed. Its receipts are in [`bench/results/v1-swift`](bench/results/v1-swift).
