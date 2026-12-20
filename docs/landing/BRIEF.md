# Landing page design brief

You are designing one candidate landing page for Wingsuit. Two other designers are working on other candidates in parallel; the owner will pick one.

## The product
Wingsuit is an open-source computer-use agent for macOS (Swift). You give it a task by text or voice and it operates a Mac app: it reads the screen as text from the accessibility tree instead of screenshots, sends several actions per model reply, works in an app that stays in the background, asks for approval before steps that are hard to undo, and replays a task it has done before with no model call. It is model-agnostic. Read `README.md` for the full picture and `docs/index.html` for the current draft page and its copy.

## Audience and job of the page
Engineers and hiring managers at AI labs and large tech companies. In under a minute they should understand what it does, see measured evidence, and trust that the numbers are honest. The owner will use this as a portfolio centrepiece.

## Hard rules
- Write exactly one file: the path given in your task. Do not edit or create any other file. Do not commit, push, deploy, or publish anything. The project is private until the owner says otherwise.
- Do NOT run `wingsuit`, `hangar`, `swift`, or anything that opens, clicks or types in apps on this Mac. A benchmark is using the desktop right now. Headless Chrome for screenshots is fine.
- Every number on the page must come from the data object. Copy the line that starts with `const D = ` from `docs/index.html` into your page verbatim and render from it. The page will later be regenerated with new data, so: never hard-code a number, a speed-up, or a mode list; handle modes or suites that are absent; state a comparison (for example against the screenshot loop, mode id `classic`) only when both sides exist in the data. Keep the literal token line `const D = ...;` on its own line so a script can replace it.
- No claims that are not in the README: no "state of the art", no comparison with named products, no invented testimonials, logos, user counts or stars.
- Keep an honest "what these numbers do not show" section (content from the draft).
- ARC-AGI-3 results must be labelled as self-run on public games and not verified by ARC Prize.
- One self-contained HTML file: inline CSS and JS, no frameworks, no build step. Google Fonts are allowed. Images: `../img/approval.png`, `../img/command-bar.png`, `../img/done.png` (2200x1280 screenshots of the app). Links to reports: `../reports/05-benchmark.html`, `01-architecture-map.html`, `03-perception-action-lab.html`, `04-safety-gate-lab.html`. GitHub: https://github.com/0xadityaa/wingsuit
- Works from 360px to 1600px wide with no horizontal page scroll, in light and dark (prefers-color-scheme), with visible keyboard focus and prefers-reduced-motion respected.

## Data shape (`D`)
`machine`, `os`, `runs`, `model`; `modes[]` = `{id, passed, total, median (ms), cost}` in ladder order (possible ids: classic, tree, settle, batch, diff, wingsuit, replay); `suiteModes[]`; `suites[]` = `{title, detail, cells:{modeId:{passed,total,median,cost}|null}}`; `races[]` = `{title, prompt, app, suite, lanes:[{mode, wallMs, steps[], cut}]}` (one real run per mode for one task); `arc[]` = `{model, games, score, levels, total_levels}`; `external[]` as described below.

## Design quality
Make deliberate, specific choices; this must not look like a template. Avoid the usual generated-page tells: cream background with serif and terracotta; near-black with one neon accent; identical rounded cards with soft shadows; all-caps tracked eyebrow labels over every heading; one accented word in the headline; arrows appended to links; decorative numbering on things that are not sequences; fade-up on every section. Spend the boldness in one place (the hero) and keep the rest quiet. Plain, specific copy in sentence case; describe what it does rather than selling it.

The draft's central idea is a "race": the same task replayed in each mode for the time it really took (data in `D.races`). You may keep, rework or replace it, but the hero should show the product's actual behaviour or evidence, not a slogan with a gradient.

## What the owner asked for (added later; this overrides anything above that conflicts)
- A stunning, interactive page with proper UI/UX, not a static document.
- Product illustrations drawn as inline SVG (the command bar, the panel with its action timeline, the approval step, the accessibility tree next to the app it describes). Draw them from `../img/*.png` so they match the real product. No stock art, no generic icons-in-circles.
- Real usage animations: show the agent working, driven by real runs in `D.races` (the task, the action lines, the measured total time), including a step that waits for approval and a replay with no model.
- An overview of features that a visitor can explore (for example a tabbed or stepped explainer of: screen as text, many actions per reply, background operation, approval before risky steps, replay, any model including an existing Claude or ChatGPT subscription with no API key, on-device voice).
- Proper benchmarks: besides the project's own task set, `D.external[]` holds results on published benchmarks (`{suite, title, model, passed, total, median (ms), cost, machine, protocol, reference}`). Show each with its pass rate, its `protocol` note (how it was run and how that differs from the official setup) and its `reference` line (other agents' published numbers, which are not our measurements). Never present these as leaderboard entries. Compare with the screenshot loop (mode `classic`) using both sides' real numbers.
- Say that it runs locally on the visitor's Mac and can use a subscription they already have.

## Check your work
Screenshot at desktop and phone widths and look at the result, then fix what is wrong:
`"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --disable-gpu --hide-scrollbars --virtual-time-budget=60000 --window-size=1280,5000 --screenshot=/tmp/OUT.png "file://ABSOLUTE_PATH"`
(Headless Chrome on macOS will not lay out narrower than 500px; for the phone check use an iframe of width 390 inside a wrapper page, or trust CSS and test at 500.)

Finish with a short report: the design direction in two sentences, what the hero does, and anything you could not verify.
