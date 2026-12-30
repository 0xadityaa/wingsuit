"""python3 -B bench/h2h/track_a_everyday.py"""

import json
from headless import S, emit, node, probe, quote
from freefall.instant import match as free
from openskydive_bridge.instant import match as think

base = S / "bench/everyday"
cases = json.loads((base / "cases.json").read_text())["cases"]
published = json.loads((base / "results-round10b.json").read_text())["results"]


def action(kind, value=""):
    return (
        (kind + " " + value)
        .strip()
        .lower()
        .replace("primary+", "cmd+")
        .replace("control+", "ctrl+")
    )


def fixture(a):
    return action(a["type"], next((v for k, v in a.items() if k != "type"), ""))


def tree(path):
    labels, elements = {}, []
    for line in (S / path).read_text().splitlines():
        if not line or line.startswith("#"):
            continue
        role, label, *coords = line.split("|")
        i = len(labels) + 1
        labels[str(i)] = label
        frame = ",".join(str(float(n)) for n in coords)
        elements.append(
            f"core.UIElement {{ id:{i}u64,role:{quote(role[2:].lower())},label:{quote(label)},frame:core.Rect.new({frame}),pressable:true }}"
        )
    return labels, "[" + ",".join(elements) + "]"


trees = {p: tree(p) for p in {c["tree"] for c in cases}}
calls = [
    f"first({quote(c['text'])},core.Observation {{app:{quote(c['front'])},elements:{trees[c['tree']][1]} }})"
    for c in cases
]
lines = probe(
    "\n".join(calls),
    """
priv fn first(text:str, obs:core.Observation) needs { std.sys.Stdio } {
    let repeat = core.RepeatState.new()
    let result = core.match_instant(text,obs,.Mac,mut repeat,0u64)
    if result is .Some(actions) {
        if !actions.is_empty() { std.sys.Stdio.eprintln(actions[0u64].line()); return }
    }
    std.sys.Stdio.eprintln("decline")
}""",
)
opensky = node(
    'const {local}=require("./app/commands");console.log(JSON.stringify(rows.map(c=>local(c.text,"en","darwin"))))',
    cases,
)
scores = {}
for c, line, o, p in zip(cases, lines, opensky, published, strict=True):
    assert c["id"] == p["id"]
    f = free(c["text"], app=c["front"], platform="macos")
    t = think(c["text"])
    kind, _, value = line.partition(" ")
    if kind == "click":
        value = trees[c["tree"]][0].get(value, value)
    if kind == "scroll":
        value = value.split()[-2]
    expected = [fixture(a) for a in c["acceptable_first_actions"]]
    for name, actual in {
        "wingsuit": action("press" if kind == "key" else kind, value.strip('"')),
        "skyfall_published_round10b": fixture(p["chosen"]),
        "opensky": action(
            o["action"],
            ("down" if o["dy"] > 0 else "up") if "dy" in o else o.get("text", ""),
        )
        if o
        else "decline",
        "freefall": action(
            f.kind,
            ("down" if f.dy > 0 else "up")
            if f.kind == "scroll"
            else "+".join(f.keys) or f.text,
        )
        if f
        else "decline",
        "thinkflow": (
            "scroll down"
            if t.command.action == "scroll_down"
            else action("press", t.command.keys["darwin"])
        )
        if t
        else "decline",
    }.items():
        row = scores.setdefault(name, dict(acceptable=0, wrong_local=0, actions={}))
        row["actions"][c["id"]] = actual
        row["acceptable"] += actual in expected
        row["wrong_local"] += actual not in expected and actual != "decline"
emit(
    dict(
        n=len(cases),
        note="Strict listed actions only, including key chords. Raw matchers before execution or app checks. Only Wingsuit matcher takes AX elements, numbered from 1 in fixture order.",
        peers=scores,
    )
)
