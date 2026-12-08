#!/usr/bin/env python3
"""Spectator overview: the shared feed. One record of what happened, read by the timeline, replay, score
chart, highlights and export, so they cannot disagree. See docs/spectator-plan.md, stage 1.

    feed.jsonl     every event: {"ts", "kind", "text", "box", "svc", "role", ...}
    samples.jsonl  one line per collector cycle: round, score, services up, boxes up, and per box
                   {up, failing, red, people by team}

The collector scrubs both (spoilers.py) before writing. The web app serves them only up to the time of
the delayed picture, so the feed is never newer than the map.
"""
import json, os, time

KEEP_SEC = int(float(os.environ.get("FEED_KEEP_HOURS", "12")) * 3600)


def append(path, records):
    if not records:
        return
    with open(path, "a") as f:
        for r in records:
            f.write(json.dumps(r, separators=(",", ":")) + "\n")


def trim(path, now=None, keep=KEEP_SEC):
    """Drop lines older than keep seconds. Cheap enough once every few minutes."""
    now = now or time.time()
    try:
        lines = open(path).read().splitlines()
    except OSError:
        return
    kept = [l for l in lines if _ts(l) >= now - keep]
    if len(kept) != len(lines):
        tmp = path + ".tmp"
        open(tmp, "w").write("".join(l + "\n" for l in kept))
        os.replace(tmp, path)


def _ts(line):
    try:
        return json.loads(line).get("ts", 0)
    except ValueError:
        return 0


def read(path, upto, since=0, limit=5000):
    """Records with since < ts <= upto, oldest first, at most limit (the newest ones)."""
    out = []
    try:
        with open(path) as f:
            for line in f:
                try:
                    r = json.loads(line)
                except ValueError:
                    continue
                if since < r.get("ts", 0) <= upto:
                    out.append(r)
    except OSError:
        return []
    return out[-limit:]


def sample(state):
    """The small per-cycle line for samples.jsonl, from a full state."""
    svcs = state.get("services", [])
    nodes = state.get("nodes", [])
    sc = state.get("score", {}) or {}
    rnd = state.get("round") or {}
    boxes = {}
    for n in nodes:
        failing = [s["name"] for s in n.get("svcs", []) if not s.get("up")]
        ppl = {}
        for p in n.get("people", []):
            ppl[p["role"]] = ppl.get(p["role"], 0) + 1
        boxes[n["id"]] = {"up": n.get("up"), "failing": failing, "red": n.get("zone") == "blue" and ppl.get("red", 0) > 0, "people": ppl}
    total = sc.get("total") or []
    return {"ts": state["ts"], "round": rnd.get("number") if isinstance(rnd, dict) else None,
            "paused": bool(isinstance(rnd, dict) and rnd.get("engine_paused")),
            "score": total[0] if total else None,
            # every team's score at that moment (several Blue teams), so a replay shows the board as it was, not today's
            **({"scores": [int(x or 0) for x in total]} if len(total) > 1 else {}),
            "svc_up": sum(1 for s in svcs if s.get("passing")), "svc_total": len(svcs),
            "boxes_up": sum(1 for n in nodes if n.get("up")), "boxes": len(nodes),
            "owned": sum(1 for b in boxes.values() if b["red"]),
            # only the boxes with something to say: a healthy box with nobody on it is the default, and with 150 teams the
            # full list would make every sample (and the replay feed) tens of kilobytes
            "box": {k: b for k, b in boxes.items() if not b["up"] or b["failing"] or b["red"] or b["people"]}}
