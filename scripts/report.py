#!/usr/bin/env python3
"""Build docs/reports/05-benchmark.html from the JSON files `wingsuit bench` writes.

    python3 scripts/report.py bench/results/*.json

Every number on the page is computed in the browser from the embedded runs,
so the page cannot drift from the data it was built from.
"""
import json
import pathlib
import sys

root = pathlib.Path(__file__).resolve().parent.parent
files = [pathlib.Path(p) for p in sys.argv[1:]] or sorted((root / "bench/results").glob("*.json"))
merged = {"records": [], "tasks": {}, "modes": {}, "files": [], "arc": []}
for path in files:
    data = json.loads(path.read_text())
    if "games" in data:
        # An ARC-AGI-3 run: a different kind of result, shown in its own section.
        games = data["games"]
        merged["arc"].append({
            "file": path.name, "model": data["model"], "actions": data["action_budget"], "turns": data["turn_budget"],
            "games": len(games), "score": sum(g["score"] for g in games) / max(len(games), 1),
            "levels": sum(g["levels"] for g in games), "total_levels": sum(g["win_levels"] for g in games),
            "used": sum(g["actions"] for g in games), "cost": sum(g.get("cost", 0) for g in games),
            "rows": [{k: g[k] for k in ("game", "levels", "win_levels", "actions", "score")} for g in games]})
        continue
    merged["files"].append({"name": path.name, "startedAt": data["startedAt"], "machine": data["machine"], "os": data["os"]})
    for task in data["tasks"]:
        merged["tasks"][task["id"]] = task
    for mode in data["modes"]:
        merged["modes"][mode["id"]] = mode["title"]
    merged["records"] += data["records"]

css = (root / "docs/reports/_shared.css").read_text()
template = (root / "scripts/report.template.html").read_text()
html = template.replace("/*SHARED_CSS*/", css).replace("/*DATA*/", json.dumps(merged, separators=(",", ":")))
out = root / "docs/reports/05-benchmark.html"
out.write_text(html)
print(f"wrote {out} from {len(files)} file(s), {len(merged['records'])} runs")

# A plain-text summary of the same runs, for the README and for diffs.
ORDER = ["classic", "tree", "settle", "batch", "diff", "wingsuit", "replay"]


def median(values):
    values = sorted(values)
    if not values:
        return None
    mid = len(values) // 2
    return values[mid] if len(values) % 2 else (values[mid - 1] + values[mid]) / 2


def fmt(value, pattern, missing="n/a"):
    return missing if value is None else pattern.format(value)


records = merged["records"]
models = sorted({r["model"] for r in records if r["model"] != "none"}, key=lambda m: -sum(r["model"] == m for r in records))
lines = ["# Benchmark results", "",
         f"{len(records)} graded runs on {merged['files'][0]['machine']}, {merged['files'][0]['os']}. "
         "Times and costs are medians over the runs that passed. Rebuild with `python3 scripts/report.py`.", ""]
for suite, title in [(None, "All tasks"), ("web", "Live websites (Safari and Chrome)"), ("apps", "Mac apps"),
                     ("browser", "Local web pages (Safari and Chrome)"), ("hangar", "Test app (Hangar)")]:
    lines += [f"## {title}", "", "| Mode | What it adds | Model | Passed | Time | Cost | Input tokens | Turns |", "|---|---|---|---|---|---|---|---|"]
    for mode in ORDER:
        for model in (models if mode != "replay" else ["none"]):
            rows = [r for r in records if r["mode"] == mode and r["model"] == model and (suite is None or r["suite"] == suite)]
            if not rows:
                continue
            ok = [r for r in rows if r["success"]]
            cost = median([r.get("costUSD") or 0 for r in ok])
            lines.append("| {} | {} | {} | {}/{} | {} | {} | {} | {} |".format(
                mode, merged["modes"].get(mode, ""), "none" if model == "none" else model, len(ok), len(rows),
                fmt(median([r["wallMs"] / 1000 for r in ok]), "{:.1f} s"),
                "$0" if mode == "replay" else ("not reported" if not cost else fmt(cost, "${:.4f}")),
                fmt(median([r["input"] for r in ok]), "{:,.0f}"), fmt(median([r["turns"] for r in ok]), "{:g}")))
    lines.append("")
if merged["arc"]:
    lines += ["## ARC-AGI-3 (public games, official toolkit, not verified by ARC Prize)", "",
              "| Model | Games | Budget per game | Mean score | Levels | Actions used |", "|---|---|---|---|---|---|"]
    for run in merged["arc"]:
        lines.append(f"| {run['model']} | {run['games']} | {run['actions']} actions, {run['turns']} turns | {run['score']:.2f}% | "
                     f"{run['levels']}/{run['total_levels']} | {run['used']} |")
    lines.append("")
(root / "bench/RESULTS.md").write_text("\n".join(lines))
print("wrote bench/RESULTS.md")

# The landing page (docs/index.html) and the README table are built from the same runs.
SUITES = [("web", "Live websites", "Wikipedia, Hacker News, DuckDuckGo, GitHub and httpbin, in Safari and Chrome"),
          ("apps", "Mac apps", "TextEdit, Calculator, Finder, System Settings, Dictionary"),
          ("browser", "Local web pages", "a form, a three-page checkout and a pricing table, in Safari and Chrome"),
          ("hangar", "Test app", "12 scenes, including a canvas with no accessibility")]
main = models[0] if models else "none"


def cell(rows):
    ok = [r for r in rows if r["success"]]
    return {"passed": len(ok), "total": len(rows), "median": median([r["wallMs"] for r in ok]),
            "cost": median([r.get("costUSD") or 0 for r in ok])} if rows else None


def pick(mode, suite=None, task=None):
    model = "none" if mode == "replay" else main
    return [r for r in records if r["mode"] == mode and r["model"] == model
            and (suite is None or r["suite"] == suite) and (task is None or r["task"] == task)]


site_modes = [dict(cell(pick(m)), id=m) for m in ORDER if pick(m)]
suite_modes = [m for m in ("classic", "wingsuit", "replay") if pick(m)]
races = []
for task in merged["tasks"].values():
    lanes = []
    for m in ORDER:
        ok = sorted((r for r in pick(m, task=task["id"]) if r["success"]), key=lambda r: r["wallMs"])
        if ok:
            r = ok[len(ok) // 2]
            lanes.append({"mode": m, "wallMs": r["wallMs"], "steps": [s.split("  ->  ")[0] for s in r["steps"][:8]],
                          "cut": len(r["steps"]) > 8})
    if any(l["mode"] == "wingsuit" for l in lanes) and len(lanes) > 1:
        races.append({"title": f"{task['app']}: {task['prompt'][:56]}", "prompt": task["prompt"], "app": task["app"],
                      "suite": task["suite"], "lanes": lanes})
races.sort(key=lambda r: ([s[0] for s in SUITES].index(r["suite"]), -len(r["lanes"])))
site = {"machine": merged["files"][0]["machine"], "os": merged["files"][0]["os"], "runs": len(records), "model": main,
        "modes": site_modes, "suiteModes": suite_modes, "races": races,
        "suites": [{"title": t, "detail": d, "cells": {m: cell(pick(m, suite=s)) for m in suite_modes}}
                   for s, t, d in SUITES if any(r["suite"] == s for r in records)],
        "arc": [{k: a[k] for k in ("model", "games", "score", "levels", "total_levels")} for a in merged["arc"]]}
page = (root / "scripts/site.template.html").read_text().replace("/*DATA*/", json.dumps(site, separators=(",", ":")))
(root / "docs/index.html").write_text(page)
print("wrote docs/index.html")

readme = root / "README.md"
text = readme.read_text()
start, end = "<!-- results:start -->", "<!-- results:end -->"
if start in text:
    table = ["| | What it adds | Passed | Median time | Median cost |", "|---|---|---|---|---|"]
    for m in site_modes:
        table.append("| `{}` | {} | {}/{} | {} | {} |".format(
            m["id"], merged["modes"].get(m["id"], ""), m["passed"], m["total"], fmt(m["median"] and m["median"] / 1000, "{:.1f} s"),
            "$0" if m["id"] == "replay" else (fmt(m["cost"], "${:.4f}") if m["cost"] else "not reported")))
    block = f"{len(records)} graded runs with `{main}` on {site['machine']}.\n\n" + "\n".join(table)
    readme.write_text(text[:text.index(start) + len(start)] + "\n" + block + "\n" + text[text.index(end):])
    print("updated README.md results")
