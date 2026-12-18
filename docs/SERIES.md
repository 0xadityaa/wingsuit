# Series plan: building a Skydive-class agent, then making it fast and cheap

Each post pairs one idea with one piece of code and one number. Every number now comes from `wingsuit bench` on a real machine; the report at `docs/reports/05-benchmark.html` lets a reader open any run and see what the agent did.

| # | Post | The idea | Code to show | The number | Ready? |
|---|---|---|---|---|---|
| 1 | What Skydive changed | The screenshot loop versus continuous perception; what OpenAI published and what it did not | `wingsuit demo` | Demo output (simulated; say so) | Yes |
| 2 | The screen as text | Accessibility tree, stable element numbers, diffs | `AXReader.swift`, `TreeText.swift` | `classic` versus `tree` rows; `wingsuit see` on five apps | Yes |
| 3 | Output tokens are the clock | One line per action, streamed execution, batching | `Action.swift`, `Pilot.swift` | `settle` versus `batch` rows: turns per task | Yes |
| 4 | Stop sleeping | Settle detection, and why the OS's dirty rectangles cannot be trusted | `ScreenWatcher.swift` | `tree` versus `settle` rows; the 9.3 s to 0.9 s form | Yes |
| 5 | Hands without a cursor | Why writing a field's value lies, focus-and-type, popups, the menu bar as an API | `Hands.swift`, `MacEnvironment.swift` | The first live run: 2 of 11, and what each fix recovered | Yes |
| 6 | Working behind your back | Operating an app that is not in front; what cannot be done there | `MacEnvironment.swift` | Background pass rate; the one action that needs the window in front | Yes |
| 7 | Never ask twice | Recipes: record, replay, hand back to the model | `Recipe.swift` | `wingsuit` versus `replay` rows | Yes |
| 8 | A safety check that costs 100 ms | Two tiers, decision models, why a failed check must never pass, the "¥" bug | `Gate.swift`, `Watchdog.swift` | Gate latency per tier; false-prompt rate with and without tier 2 | Needs a Gemini or Jev key |
| 9 | Voice for free | On-device speech, push-to-talk | `VoiceInput.swift` | Transcription time versus audio length | Partly: capture not yet run |
| 10 | A scoreboard you can argue with | Grading by state, not by a model's opinion; an ablation ladder; honest limits | `Bench.swift`, `hangar` | The whole table | Yes |
| 11 | Against the others | The same 18 tasks on other open runtimes | new adapters | Time, cost and pass rate, side by side | Not built |

## Roadmap, in order

1. Run the same tasks on other open desktop runtimes and publish the comparison. Nobody has a neutral one.
2. Direct API runs (Anthropic, a fast open-weights host, a local model), to separate the model's speed from the command-line tool's overhead.
3. The safety gate's second tier, measured: latency and how many false prompts it removes.
4. Recipes with parameters ("email {person} about {topic}"), so one recording covers a family of tasks.
5. A harder suite: longer tasks, two apps at once, Electron apps, and tasks seeded with text that tries to redirect the agent.
6. Realtime mode: one open session that takes frames as they change, the closest public match to Skydive's design.
7. Streaming transcription, so the agent starts on the first clause while you are still talking.
