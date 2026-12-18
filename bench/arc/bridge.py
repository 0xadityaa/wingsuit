#!/usr/bin/env python3
"""Bridge between wingsuit and the official ARC-AGI-3 toolkit.

wingsuit starts this once per run and talks to it in JSON lines:

    {"cmd": "open", "game": "ls20"}        -> first frame
    {"cmd": "act", "id": 1}                -> frame after ACTION1
    {"cmd": "act", "id": 6, "x": 10, "y": 4}
    {"cmd": "reset"}                       -> level reset (counted by ARC)
    {"cmd": "score"}                       -> the toolkit's own scorecard

Scoring is done by the toolkit, not by wingsuit. Replies are prefixed with
"@@" so the toolkit's own log lines on stdout can be ignored.
"""
import json
import logging
import sys

logging.disable(logging.CRITICAL)
from arc_agi import Arcade  # noqa: E402
from arcengine import GameAction  # noqa: E402

arc = Arcade()
env = None


def reply(payload):
    sys.stdout.write("@@" + json.dumps(payload, separators=(",", ":")) + "\n")
    sys.stdout.flush()


def frame(obs):
    if obs is None:
        return {"error": "the game did not accept that action"}
    grids = [["".join("%x" % int(v) for v in row) for row in grid] for grid in obs.frame]
    return {
        "grid": grids[-1] if grids else [],
        "frames": len(grids),
        "state": getattr(obs.state, "name", str(obs.state)),
        "levels": int(obs.levels_completed),
        "win_levels": int(obs.win_levels),
        "available": [a if isinstance(a, int) else int(a.name.replace("ACTION", "").replace("RESET", "0")) for a in obs.available_actions],
    }


for line in sys.stdin:
    try:
        msg = json.loads(line)
        cmd = msg.get("cmd")
        if cmd == "games":
            reply({"games": [e.game_id for e in arc.get_environments()]})
        elif cmd == "open":
            env = arc.make(msg["game"])
            reply(frame(env.reset()))
        elif cmd == "reset":
            reply(frame(env.step(GameAction.RESET)))
        elif cmd == "act":
            action = getattr(GameAction, "ACTION%d" % int(msg["id"]))
            if "x" in msg:
                reply(frame(env.step(action, data={"x": int(msg["x"]), "y": int(msg["y"])})))
            else:
                reply(frame(env.step(action)))
        elif cmd == "score":
            card = arc.get_scorecard()
            reply({"scorecard": json.loads(card.model_dump_json()) if hasattr(card, "model_dump_json") else json.loads(str(card))})
        else:
            reply({"error": "unknown command"})
    except Exception as error:  # report, never die silently
        reply({"error": "%s: %s" % (type(error).__name__, error)})
