# Series plan: building a Skydive-class agent, then making it fast and cheap

Each post pairs one idea with one piece of code and one number. A post is ready when its number is measured on a real machine, not simulated. The "measure" column says what to run.

| # | Post | The idea | Code to show | Measure | Ready? |
|---|---|---|---|---|---|
| 1 | What Skydive changed | The screenshot loop versus continuous perception; what OpenAI published and what it did not | `wingsuit demo` | Demo output (simulated; say so) | Yes |
| 2 | The screen as text | Accessibility tree, stable element numbers, diffs | `AXReader.swift`, `TreeText.swift` | `wingsuit see` on five real apps: elements, tokens, read time | Needs permissions |
| 3 | Output tokens are the clock | One line per action, streamed execution, batching | `Action.swift`, `Pilot.swift` | Time to first action and per-task time with `--batch 1` versus `--batch 8` | Needs an API key |
| 4 | Stop sleeping | Settle detection from the screen stream | `ScreenWatcher.swift` | Settle time per action versus a fixed 1 s sleep, from `--trace` | Needs permissions |
| 5 | Hands without a cursor | Accessibility press and set-value before synthetic input | `Hands.swift`, `MacEnvironment.swift` | Share of actions that took the fast route, across tasks | Needs permissions |
| 6 | A safety check that costs 100 ms | Two tiers, decision models, why a failed check must never pass | `Gate.swift`, `Deciders.swift` | Gate latency per tier; false-prompt rate with and without tier 2 | Needs Gemini or Jev key |
| 7 | The person always wins | Tagged events, listen-only tap, approval without stealing focus | `Watchdog.swift` | Time from mouse movement to the agent yielding | Needs permissions |
| 8 | Voice for free | On-device speech, push-to-talk, reading the screen while you talk | `VoiceInput.swift` | Transcription time versus audio length (first data point: 4.1 s in 120 to 146 ms on an M2) | Partly |
| 9 | What it costs | Cached input, images only when needed, model choice | `Planners.swift` | Dollars per task from real token counts, across three models | Needs API keys |
| 10 | A scoreboard | A small repeatable task suite with success rate, time and cost | new `bench` command | The suite itself | Not built |

## Roadmap, in order

1. Run end to end on a real desktop and fix what breaks. Nothing else matters until this works.
2. `wingsuit bench`: ten fixed tasks across Finder, Notes, Safari and Mail, reporting success, time, tokens and cost. Every later change is judged against it.
3. Realtime mode: keep one Gemini Live session open and stream frames into it, the closest public match to Skydive's design. Compare against the turn loop on the bench.
4. Streaming transcription, so the agent starts on the first clause while you are still talking.
5. A local grounding model for screens the accessibility tree cannot describe.
6. A menu-bar app in place of the command line.
