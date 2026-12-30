# Changelog

Notable changes to Wingsuit. Benchmark figures come from the receipts described in [BENCHMARKS.md](BENCHMARKS.md).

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
