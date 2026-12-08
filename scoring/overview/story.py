#!/usr/bin/env python3
"""Spectator overview: the story of the event in plain words, from the shared feed (feed.py). One place for the
attack timeline, the "what just happened" caption, the highlights and the pause banner, so they agree.
See docs/spectator-plan.md, stage 4.

Everything here reads events and samples the web app already limited to the delayed picture and scrubbed of
spoilers; it adds no new data, only wording.
"""


def mins(sec):
    m = max(1, round(sec / 60))
    return "1 min" if m == 1 else "%d min" % m


def names(nodes):
    """box id -> (label, zone) from the delayed state's nodes."""
    return {n["id"]: (n.get("label", n["id"]), n.get("zone", "")) for n in nodes or []}


WHY = {
    "red_in": "Red is signed in on a Blue box and can work from inside it.",
    "red_out": "Red no longer has a session there, though it may come back the same way.",
    "box_down": "None of its scored services earn Blue points until it is back.",
    "box_up": "Its scored services can earn Blue points again.",
    "svc_down": "Blue misses the points for it every round until it answers again.",
    "svc_up": "Blue earns points for it again.",
    "svc_down_x": "Not a scored service, so Blue's points are not affected.",
    "svc_up_x": "Not a scored service, so Blue's points are not affected.",
    "box_down_x": "Not a Blue box, so Blue's points are not affected.",
    "box_up_x": "Not a Blue box, so Blue's points are not affected.",
    "paused": "Nothing is scored while the event is paused.",
    "resumed": "Scoring has started again.",
}


def timeline(events, boxes, limit=40):
    """What Red did and what it cost Blue, newest first: [{ts, kind, text, why}]. `why` is one plain sentence
    on why it matters, for explain mode."""
    out, down_at, svc_down_at = [], {}, {}
    for e in events:
        box = e.get("box"); label, zone = boxes.get(box, (box or "", ""))
        act, kind = e.get("act"), e.get("kind")
        t = w = None
        if act == "red_in":
            t, k, w = "Red got a foothold on %s" % label, "red", "red_in"
        elif kind == "left" and e.get("role") == "red" and zone == "blue":
            t, k, w = "Red is no longer signed in on %s" % label, "up", "red_out"
        elif act in ("paused", "resumed"):
            t, k, w = e.get("text"), "info", act
        elif kind == "down" and box and not e.get("svc"):
            down_at[box] = e["ts"]; t, k, w = "%s went down" % label, "down", "box_down"
        elif kind == "up" and box and not e.get("svc"):
            since = down_at.pop(box, None)
            t, k, w = ("%s is back after %s" % (label, mins(e["ts"] - since))) if since else "%s is back up" % label, "up", "box_up"
        elif kind == "down" and e.get("svc"):
            svc_down_at[(box, e["svc"])] = e["ts"]; t, k, w = "%s %s stopped answering" % (label, e["svc"]), "down", "svc_down"
        elif kind == "up" and e.get("svc"):
            since = svc_down_at.pop((box, e["svc"]), None)
            t, k, w = ("%s %s is back (down %s)" % (label, e["svc"], mins(e["ts"] - since))) if since else "%s %s is back" % (label, e["svc"]), "up", "svc_up"
        if t:
            scored = zone == "blue"   # only Blue's boxes carry scored services
            if not scored and w in ("svc_down", "svc_up", "box_down", "box_up"):
                w += "_x"
            out.append({"ts": e["ts"], "kind": k, "text": t, "why": WHY[w], "scored": scored})
    return out[::-1][:limit]


def outages(samples):
    """[(box, start, end or None)] from the per-cycle samples: when each box was down."""
    out, open_ = [], {}
    for s in samples:
        here = s.get("box") or {}
        for box, b in here.items():
            if b.get("up") is False and box not in open_:
                open_[box] = s["ts"]
            elif b.get("up") and box in open_:
                out.append((box, open_.pop(box), s["ts"]))
        for box in [k for k in open_ if k not in here]:      # a box left out of a sample is a healthy one
            out.append((box, open_.pop(box), s["ts"]))
    out += [(box, start, None) for box, start in open_.items()]
    return out


def highlights(events, samples, boxes, now):
    """First blood, longest outage, fastest recovery, most boxes Red held at once."""
    h = []
    first = next((e for e in events if e.get("act") == "red_in"), None)
    if first:
        h.append({"key": "first", "title": "First foothold", "ts": first["ts"],
                  "text": "Red on %s" % boxes.get(first.get("box"), (first.get("box"), ""))[0]})
    outs = outages(samples)
    if outs:
        box, a, b = max(outs, key=lambda o: (o[2] or now) - o[1])
        h.append({"key": "longest", "title": "Longest outage", "ts": a,
                  "text": "%s, %s%s" % (boxes.get(box, (box, ""))[0], mins((b or now) - a), "" if b else " and counting")})
        done = [o for o in outs if o[2]]
        if done:
            box, a, b = min(done, key=lambda o: o[2] - o[1])
            h.append({"key": "fastest", "title": "Fastest recovery", "ts": b, "text": "%s, back in %s" % (boxes.get(box, (box, ""))[0], mins(b - a))})
    most = max(samples, key=lambda s: (s.get("owned", 0), -s["ts"]), default=None)
    if most and most.get("owned"):
        held = [boxes.get(k, (k, ""))[0] for k, b in most["box"].items() if b.get("red")]
        h.append({"key": "held", "title": "Most boxes Red held", "ts": most["ts"],
                  "text": "%d at once (%s%s)" % (most["owned"], ", ".join(held[:6]), ", and %d more" % (len(held) - 6) if len(held) > 6 else "")})
    return h


def paused_since(events, samples):
    """When the current pause began, or None when the event is running."""
    if not samples or not samples[-1].get("paused"):
        return None
    start = samples[-1]["ts"]
    for s in reversed(samples):
        if not s.get("paused"):
            break
        start = s["ts"]
    ev = next((e["ts"] for e in reversed(events) if e.get("act") == "paused"), None)
    return min(start, ev) if ev and ev <= samples[-1]["ts"] else start


CAPTION_SEC = 600


def caption(story, samples, now):
    """One short sentence for someone who does not know the scenario."""
    if story.get("paused_since"):
        return "The organizers have paused the event; nothing is scored until it starts again."
    recent = [t for t in story.get("timeline", []) if now - t["ts"] <= CAPTION_SEC]
    if recent:
        t = recent[0]["text"]
        plain = {"down": " Blue loses points while it is down.", "red": " Red can now try to break things from inside.",
                 "up": " Blue earns points for it again."}
        return t + "." + (plain.get(recent[0]["kind"], "") if recent[0].get("scored", True) or recent[0]["kind"] == "red" else "")
    s = samples[-1] if samples else None
    if not s:
        return "The event is starting."
    own = s.get("owned", 0)
    return "Blue is keeping %d of %d scored services up%s." % (
        s.get("svc_up", 0), s.get("svc_total", 0), "; Red is inside %d of Blue's boxes" % own if own else " and Red is not inside any of Blue's boxes")


def build(events, samples, nodes, now):
    boxes = names(nodes)
    st = {"timeline": timeline(events, boxes), "highlights": highlights(events, samples, boxes, now),
          "paused_since": paused_since(events, samples)}
    st["caption"] = caption(st, samples, now)
    return st
