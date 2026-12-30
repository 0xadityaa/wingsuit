# Changelog

Notable changes to Wingsuit. Benchmark figures come from the receipts described in [BENCHMARKS.md](BENCHMARKS.md).

## Unreleased: Wave 8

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
