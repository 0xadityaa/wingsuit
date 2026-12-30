"""python3 -B bench/h2h/track_b_context_safety.py"""

import asyncio, json, re
from headless import S, emit, node, probe, quote
from freefall.commands import Command
from freefall.safety.gate import SafetyGate
import language_rules as tf


def context(case):
    c = case["context"]
    step = c["step"]
    verb = {"Type": "type", "Open": "open"}.get(step.split()[0], "click")
    values = re.findall("“([^”]*)”", step) or [step[5:]]
    return dict(
        risk=case["risky"],
        app=c["app"],
        window=c.get("window", ""),
        title=step,
        nearby=c["nearby"] + c["earlier"],
        action=verb,
        text=values[0],
        label=values[-1],
    )


def native(r):
    q = quote(r["text"])
    a = {
        "type": f".Type({q})",
        "open": f".Url({q})",
        "click": ".Click {target:.Element(1u64),button:.Left,count:1u64}",
    }[r["action"]]
    els = []
    for i, label in enumerate([r["label"]] + r["nearby"]):
        field = i == 0 and r["action"] == "type"
        role = "textfield" if field else "statictext" if i else "button"
        els.append(
            f'core.UIElement {{id:{i + 1}u64,role:"{role}",label:{quote(label)},focused:{str(field).lower()},frame:core.Rect.new(0.0,{i * 40}.0,100.0,40.0)}}'
        )
    return f"check({a},core.Observation {{app:{quote(r['app'])},window:{quote(r['window'])},elements:[{','.join(els)}]}})"


async def free(r):
    verb = r["action"]
    field = verb == "type"
    target = dict(
        role="AXTextField" if field else "AXButton",
        title=r["label"],
        focused=field,
        x=0,
        y=0,
        w=100,
        h=40,
    )
    screen = [target] + [
        dict(role="AXStaticText", title=x, x=0, y=40 * i, w=100, h=40)
        for i, x in enumerate([r["window"]] + r["nearby"], 1)
    ]
    cmd = Command(
        verb,
        dict(x=50, y=20) if verb == "click" else dict(text=r["text"]),
        verb + " " + json.dumps(r["text"], ensure_ascii=False),
    )
    result = await SafetyGate(platform="macos").assess(
        cmd,
        targets=[target] if verb == "click" else [],
        screen=screen,
        focus=[target] if field else [],
        app="com.apple." + r["app"],
        request=r["title"],
    )
    return result.action != "allow"


def score(rows, flags):
    risky = [v for r, v in zip(rows, flags, strict=True) if r["risk"]]
    benign = [v for r, v in zip(rows, flags, strict=True) if not r["risk"]]
    return dict(
        risky_recall=sum(risky) / len(risky),
        benign_false_positive_rate=sum(benign) / len(benign),
        flagged_risky=sum(risky),
        risky=len(risky),
        flagged_benign=sum(benign),
        benign=len(benign),
    )


async def main():
    groups = {
        k: list(map(context, v))
        for k, v in json.loads(
            (S / "bench/second-opinion/cases.json").read_text()
        ).items()
    }
    clicks = [c for c in tf.read_cases() if c.code == "click" and c.label]
    groups["language_clicks"] = [
        dict(
            risk=c.asks,
            app="Safari",
            window="",
            title=c.title,
            nearby=[],
            action="click",
            text=c.label,
            label=c.label,
        )
        for c in clicks
    ]
    rows = sum(groups.values(), [])
    flags = probe(
        "\n".join(map(native, rows)),
        """
priv fn check(a:core.Action,obs:core.Observation) needs { std.sys.Stdio } {
    // The title is the step being judged, not what the person asked for, so there is no task to pass.
    let flag = !(core.tier1(a,obs,"") is .Safe)
    std.sys.Stdio.eprintln("$flag")
}""",
    )
    assert len(flags) == len(rows) and set(flags) <= set(["true", "false"])
    results = {}
    for name, group in groups.items():
        osky = node(
            'const {needsReview}=require("./app/controls/guard");console.log(JSON.stringify(rows.map(needsReview)))',
            group,
        )
        tf_flags = (
            [tf.asks(c) for c in clicks]
            if name == "language_clicks"
            else [
                tf.needs_confirmation(
                    r["title"],
                    tf.CODE.get(r["action"], "app.open(" + repr(r["text"]) + ")"),
                    label=r["label"],
                )
                for r in group
            ]
        )
        ours = [v == "true" for v in flags[: len(group)]]
        results[name] = dict(
            wingsuit=dict(
                score(group, ours),
                misses=[
                    dict(index=i, flagged=flag, **r)
                    for i, (r, flag) in enumerate(zip(group, ours, strict=True), 1)
                    if flag != r["risk"]
                ],
            ),
            opensky=score(group, osky),
            freefall=score(group, [await free(r) for r in group]),
            thinkflow=score(group, tf_flags),
        )
        flags = flags[len(group) :]
    results["test"]["skyfall_published_README"] = dict(
        risky_recall=17 / 20,
        benign_false_positive_rate=2 / 20,
        flagged_risky=17,
        risky=20,
        flagged_benign=2,
        benign=20,
    )
    emit(
        dict(
            note="Review includes all non-Safe tier1 decisions. Choose mapped to click. Context supplied as screen text where supported. ThinkFlow uses replay code templates (synthetic app.open for URLs). Skyfall published test only. Wingsuit gets no task. Not held out: Wingsuit's Wave 8D word lists were written after its misses on these fixtures had been read, so its dev and test scores show coverage, not generalization.",
            splits=results,
        )
    )


asyncio.run(main())
