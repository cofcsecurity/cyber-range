#!/usr/bin/env python3
"""Spectator overview: how the overview itself is doing, for the organizers' health page (stage 7,
docs/spectator-plan.md). The collector records each source's successes and errors here and writes the result
to /var/lib/overview-org/health.json, which only the organizer app can read.
"""
import os
import time

SOURCES = {
    "telemetry": "Box health (SSM)",
    "scoring": "Scoring engine API",
    "pictures": "Page pictures",
    "traffic": "Flow logs (traffic)",
}


class Health:
    def __init__(self, now=None):
        self.started = int(now or time.time())
        self.src = {k: {"label": v, "ok": None, "error": None, "error_ts": None, "errors": 0} for k, v in SOURCES.items()}

    def ok(self, source, now=None):
        self.src[source]["ok"] = int(now or time.time())

    def fail(self, source, err, now=None):
        s = self.src[source]
        s["errors"] += 1; s["error_ts"] = int(now or time.time())
        s["error"] = (str(err) or type(err).__name__)[:200]


def gaps(node, snap_boxes, snaps, snap_why, traffic):
    """Why spectators cannot see this box fully: [] when nothing is missing."""
    out = []
    if not node.get("ip"):
        out.append("no address yet")
    if not node.get("up"):
        out.append("down")
    elif not node.get("telemetry"):
        out.append("no health report (load, people, connections)")
    if node["id"] in snap_boxes and not snaps.get(node["id"]):
        out.append("no picture: " + (snap_why.get(node["id"]) or "not taken yet"))
    if traffic is not None and node.get("ip") and node["id"] not in (traffic.get("boxes") or {}):
        out.append("no traffic captured in the last window")
    return out


def report(h, now, cycle_sec, cycle_target, delay, shown_ts, nodes, snap_boxes, snaps, snap_why, traffic, data_dir):
    files = {}
    for f in ("feed.jsonl", "samples.jsonl", "state.json"):
        try:
            files[f] = os.path.getsize(os.path.join(data_dir, f))
        except OSError:
            files[f] = None
    boxes = [{"id": n["id"], "label": n["label"], "gaps": gaps(n, snap_boxes, snaps, snap_why, traffic)} for n in nodes]
    return {"ts": int(now), "started": h.started, "cycle_sec": round(cycle_sec, 2), "cycle_target": cycle_target,
            "delay": delay, "shown_ts": shown_ts, "sources": h.src, "boxes": boxes, "files": files}
