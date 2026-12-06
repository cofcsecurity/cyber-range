#!/usr/bin/env python3
"""Spectator overview: the web app. READ-ONLY and public (spectators need no login), so it does
almost nothing: it serves one page, the collector's latest state.json, and the collector's
sanitised page snapshots. It has no way to reach a range box and takes no input beyond a fixed
set of snapshot names. See collector.py for where the data comes from."""
import json, os, re, sys
from flask import Flask, Response, abort, request, send_from_directory

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import feed, spoilers, story  # noqa: E402

DATA = os.environ.get("OVERVIEW_DIR", "/var/lib/overview")
HERE = os.path.dirname(os.path.abspath(__file__))
app = Flask(__name__, static_folder=None)


@app.after_request
def headers(r):
    r.headers["Cache-Control"] = "no-store"
    r.headers["X-Content-Type-Options"] = "nosniff"
    r.headers["Referrer-Policy"] = "no-referrer"
    if r.mimetype == "text/html":
        # the page itself may run its own script; snapshots are shown in a sandboxed iframe and
        # bring their own stricter policy (setdefault keeps it). The page is a file response
        # (direct_passthrough), which must not skip this.
        r.headers.setdefault("Content-Security-Policy", "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; frame-src 'none'; connect-src 'self'; script-src 'self' 'unsafe-inline'; form-action 'none'; base-uri 'none'")
    return r


@app.route("/")
def index():
    return send_from_directory(os.path.join(HERE, "static"), "index.html")


@app.route("/summary")
def summary():
    """A one-page summary to print or save as an image, built in the browser from the same APIs (stage 6)."""
    return send_from_directory(os.path.join(HERE, "static"), "summary.html")


def delayed():
    try:
        return json.load(open(os.path.join(DATA, "state.json")))
    except (OSError, ValueError):
        return None


@app.route("/api/state")
def state():
    s = delayed()
    if s is None:
        return Response(json.dumps({"starting": True}), mimetype="application/json")
    # scrubbed again here: the collector already did, but one missed path must not be enough to leak
    return Response(json.dumps(spoilers.load().scrub(s)), mimetype="application/json")


MAX_SAMPLES = 720


@app.route("/api/feed")
def feed_api():
    """The shared feed, never newer than the delayed picture. ?since=<unix seconds> (default: 2 hours)."""
    s = delayed()
    upto = s.get("ts") if s and not s.get("starting") else None
    if not upto:
        return Response(json.dumps({"upto": None, "events": [], "samples": []}), mimetype="application/json")
    since = request.args.get("since", "")
    since = int(since) if since.isdigit() else upto - 7200
    ev = feed.read(os.path.join(DATA, "feed.jsonl"), upto, since)
    sm = feed.read(os.path.join(DATA, "samples.jsonl"), upto, since, limit=20000)
    if len(sm) > MAX_SAMPLES:          # thin evenly, keep the newest
        step = len(sm) / MAX_SAMPLES
        sm = [sm[int(i * step)] for i in range(MAX_SAMPLES - 1)] + [sm[-1]]
    body = spoilers.load().scrub({"upto": upto, "delay": s.get("delay"), "events": ev, "samples": sm})
    return Response(json.dumps(body), mimetype="application/json")


_story = {"key": None, "body": None}


@app.route("/api/story")
def story_api():
    """Timeline, highlights, caption and pause, in plain words, up to the delayed picture (story.py)."""
    s = delayed()
    upto = s.get("ts") if s and not s.get("starting") else None
    if not upto:
        return Response(json.dumps({"upto": None, "timeline": [], "highlights": [], "caption": "", "paused_since": None}), mimetype="application/json")
    key = (upto, os.path.getmtime(os.path.join(DATA, "state.json")))
    if _story["key"] != key:            # one build per delayed picture, however many people are watching
        since = upto - feed.KEEP_SEC
        ev = feed.read(os.path.join(DATA, "feed.jsonl"), upto, since)
        sm = feed.read(os.path.join(DATA, "samples.jsonl"), upto, since, limit=20000)
        body = dict(story.build(ev, sm, s.get("nodes"), upto), upto=upto)
        _story.update(key=key, body=json.dumps(spoilers.load().scrub(body)))
    return Response(_story["body"], mimetype="application/json")


@app.route("/api/snapshot/<name>/<int:ts>")
def snapshot(name, ts):
    # only the picture the DELAYED state points at: nothing newer than what spectators are shown
    try:
        shown = json.load(open(os.path.join(DATA, "state.json"))).get("snaps", {})
    except (OSError, ValueError):
        abort(404)
    # a box id (the collector's own key) and nothing else; send_from_directory refuses any path outside DATA
    if not re.fullmatch(r"[a-z0-9][a-z0-9_-]{0,23}", name) or shown.get(name) != ts:
        abort(404)
    # a still picture made on the scoring box: an image, nothing to click, no path to the service
    r = send_from_directory(DATA, "snap-%s-%d.png" % (name, ts), mimetype="image/png", max_age=0)
    r.headers["Content-Security-Policy"] = "default-src 'none'; frame-ancestors 'none'"
    r.headers["Content-Disposition"] = "inline"
    return r


@app.errorhandler(405)
def nope(_):
    return Response("read only", 405)
