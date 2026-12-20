# Benchmark results

135 graded runs on Apple M2 Pro (Virtual), Version 15.8.3 (Build 24H241). Times and costs are medians over the runs that passed. Rebuild with `python3 scripts/report.py`.

## All tasks

| Mode | What it adds | Model | Passed | Time | Cost | Input tokens | Turns |
|---|---|---|---|---|---|---|---|
| classic | Screenshot only, one action per reply, fixed 1 s wait | claude-cli/haiku | 32/33 | 7.7 s | $0.0011 | 14,574 | 4 |
| wingsuit | + finish in the same reply, checked locally (full wingsuit) | claude-cli/haiku | 64/66 | 4.0 s | $0.0006 | 5,826 | 2 |
| replay | Saved recipe, no model | none | 36/36 | 0.7 s | $0 | 0 | 0 |

## Live websites (Safari and Chrome)

| Mode | What it adds | Model | Passed | Time | Cost | Input tokens | Turns |
|---|---|---|---|---|---|---|---|
| classic | Screenshot only, one action per reply, fixed 1 s wait | claude-cli/haiku | 10/10 | 4.1 s | $0.0007 | 6,088 | 2 |
| wingsuit | + finish in the same reply, checked locally (full wingsuit) | claude-cli/haiku | 20/20 | 3.5 s | $0.0009 | 7,140 | 2 |
| replay | Saved recipe, no model | none | 4/4 | 0.6 s | $0 | 0 | 0 |

## Mac apps

| Mode | What it adds | Model | Passed | Time | Cost | Input tokens | Turns |
|---|---|---|---|---|---|---|---|
| classic | Screenshot only, one action per reply, fixed 1 s wait | claude-cli/haiku | 5/5 | 9.3 s | $0.0012 | 17,655 | 5 |
| wingsuit | + finish in the same reply, checked locally (full wingsuit) | claude-cli/haiku | 10/10 | 2.9 s | $0.0004 | 5,334 | 2 |
| replay | Saved recipe, no model | none | 6/6 | 0.9 s | $0 | 0 | 0 |

## Local web pages (Safari and Chrome)

| Mode | What it adds | Model | Passed | Time | Cost | Input tokens | Turns |
|---|---|---|---|---|---|---|---|
| classic | Screenshot only, one action per reply, fixed 1 s wait | claude-cli/haiku | 6/6 | 12.2 s | $0.0023 | 41,112 | 7 |
| wingsuit | + finish in the same reply, checked locally (full wingsuit) | claude-cli/haiku | 11/12 | 4.4 s | $0.0005 | 6,114 | 2 |
| replay | Saved recipe, no model | none | 6/6 | 1.0 s | $0 | 0 | 0 |

## Test app (Hangar)

| Mode | What it adds | Model | Passed | Time | Cost | Input tokens | Turns |
|---|---|---|---|---|---|---|---|
| classic | Screenshot only, one action per reply, fixed 1 s wait | claude-cli/haiku | 11/12 | 13.3 s | $0.0017 | 37,242 | 8 |
| wingsuit | + finish in the same reply, checked locally (full wingsuit) | claude-cli/haiku | 23/24 | 4.0 s | $0.0005 | 6,226 | 2 |
| replay | Saved recipe, no model | none | 20/20 | 0.5 s | $0 | 0 | 0 |

## ARC-AGI-3 (public games, official toolkit, not verified by ARC Prize)

| Model | Games | Budget per game | Mean score | Levels | Actions used |
|---|---|---|---|---|---|
| claude-cli/haiku | 25 | 100 actions, 30 turns | 0.95% | 9/183 | 2059 |
| claude-cli/haiku | 25 | 100 actions, 30 turns | 1.04% | 8/183 | 547 |
| claude-cli/sonnet | 5 | 100 actions, 30 turns | 31.43% | 16/36 | 430 |
