# Benchmark results

74 graded runs on Apple M2, Version 26.5.1 (Build 25F80). Times and costs are medians over the runs that passed. Rebuild with `python3 scripts/report.py`.

## All tasks

| Mode | What it adds | Model | Passed | Time | Cost | Input tokens | Turns |
|---|---|---|---|---|---|---|---|
| tree | + screen as text instead of pixels | claude-cli/haiku | 15/15 | 13.6 s | $0.0012 | 22,528 | 7 |
| settle | + wait only until the screen is still | claude-cli/haiku | 15/15 | 8.4 s | $0.0011 | 23,328 | 7 |
| batch | + many actions per reply, run as they stream | claude-cli/haiku | 15/15 | 3.8 s | $0.0007 | 10,027 | 3 |
| wingsuit | + send only what changed (full wingsuit) | claude-cli/haiku | 15/15 | 3.8 s | $0.0007 | 7,953 | 3 |
| replay | Saved recipe, no model | none | 14/14 | 0.8 s | $0 | 0 | 0 |

## Test app (Hangar, 12 tasks)

| Mode | What it adds | Model | Passed | Time | Cost | Input tokens | Turns |
|---|---|---|---|---|---|---|---|
| tree | + screen as text instead of pixels | claude-cli/haiku | 15/15 | 13.6 s | $0.0012 | 22,528 | 7 |
| settle | + wait only until the screen is still | claude-cli/haiku | 15/15 | 8.4 s | $0.0011 | 23,328 | 7 |
| batch | + many actions per reply, run as they stream | claude-cli/haiku | 15/15 | 3.8 s | $0.0007 | 10,027 | 3 |
| wingsuit | + send only what changed (full wingsuit) | claude-cli/haiku | 15/15 | 3.8 s | $0.0007 | 7,953 | 3 |
| replay | Saved recipe, no model | none | 14/14 | 0.8 s | $0 | 0 | 0 |

## Real macOS apps (6 tasks)

| Mode | What it adds | Model | Passed | Time | Cost | Input tokens | Turns |
|---|---|---|---|---|---|---|---|
