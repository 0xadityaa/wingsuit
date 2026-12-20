# Benchmark results

55 graded runs on Apple M2, Version 26.5.1 (Build 25F80). Times and costs are medians over the runs that passed. Rebuild with `python3 scripts/report.py`.

## All tasks

| Mode | What it adds | Model | Passed | Time | Cost | Input tokens | Turns |
|---|---|---|---|---|---|---|---|
| wingsuit | + finish in the same reply, checked locally (full wingsuit) | claude-cli/haiku | 41/42 | 3.7 s | $0.0012 | 9,702 | 2 |
| replay | Saved recipe, no model | none | 13/13 | 0.9 s | $0 | 0 | 0 |

## Live websites (Safari and Chrome)

| Mode | What it adds | Model | Passed | Time | Cost | Input tokens | Turns |
|---|---|---|---|---|---|---|---|
| wingsuit | + finish in the same reply, checked locally (full wingsuit) | claude-cli/haiku | 20/20 | 3.8 s | $0.0017 | 11,638 | 2 |
| replay | Saved recipe, no model | none | 4/4 | 1.0 s | $0 | 0 | 0 |

## Mac apps

| Mode | What it adds | Model | Passed | Time | Cost | Input tokens | Turns |
|---|---|---|---|---|---|---|---|
| wingsuit | + finish in the same reply, checked locally (full wingsuit) | claude-cli/haiku | 10/10 | 3.4 s | $0.0008 | 6,354 | 2 |
| replay | Saved recipe, no model | none | 4/4 | 1.1 s | $0 | 0 | 0 |

## Local web pages (Safari and Chrome)

| Mode | What it adds | Model | Passed | Time | Cost | Input tokens | Turns |
|---|---|---|---|---|---|---|---|
| wingsuit | + finish in the same reply, checked locally (full wingsuit) | claude-cli/haiku | 11/12 | 3.7 s | $0.0010 | 9,577 | 3 |
| replay | Saved recipe, no model | none | 5/5 | 0.9 s | $0 | 0 | 0 |

## Test app (Hangar)

| Mode | What it adds | Model | Passed | Time | Cost | Input tokens | Turns |
|---|---|---|---|---|---|---|---|

## ARC-AGI-3 (public games, official toolkit, not verified by ARC Prize)

| Model | Games | Budget per game | Mean score | Levels | Actions used |
|---|---|---|---|---|---|
| claude-cli/haiku | 25 | 100 actions, 30 turns | 0.95% | 9/183 | 2059 |
| claude-cli/haiku | 25 | 100 actions, 30 turns | 1.04% | 8/183 | 547 |
| claude-cli/sonnet | 5 | 100 actions, 30 turns | 31.43% | 16/36 | 430 |
