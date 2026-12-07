#!/usr/bin/env python3
"""Spectator overview: the web app. READ-ONLY and public (spectators need no login), so it does
almost nothing: it serves one page, the collector's latest state.json, and the collector's
sanitised page snapshots. It has no way to reach a range box and takes no input beyond a fixed
set of snapshot names. See collector.py for where the data comes from."""
import hashlib, json, os, re, sys, time
from flask import Flask, Response, abort, request, send_from_directory
from werkzeug.security import check_password_hash

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import feed, spoilers, story  # noqa: E402

DATA = os.environ.get("OVERVIEW_DIR", "/var/lib/overview")
# The organizers' copy of this app (stage 7, docs/spectator-plan.md): OVERVIEW_ORGANIZERS=1, bound to 127.0.0.1:8091
# by its own systemd unit and user. It serves the collector's live files instead of the delayed ones, behind a
# password, and adds the health page. The public app (8090) never has these routes and never reads ORG_DIR.
ORGANIZERS = os.environ.get("OVERVIEW_ORGANIZERS") == "1"
ORG_DIR = os.environ.get("OVERVIEW_ORG_DIR", "/var/lib/overview-org")
ORG_HASH = os.environ.get("OVERVIEW_ORG_HASH", "/etc/overview/organizers.hash")
ORG_USER = "organizers"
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


# ---- the organizers' password: HTTP Basic, checked on every request; wrong guesses lock everyone out a while
LOCK_AFTER, LOCK_WINDOW, LOCK_SEC, REMEMBER_SEC = 10, 300, 300, 600
_auth = {"ok": {}, "fails": [], "locked": 0.0}


@app.before_request
def organizers_only():
    if not ORGANIZERS:
        return None
    try:
        h = open(ORG_HASH).read().strip()
    except OSError:
        h = ""
    if not h:
        return Response("The organizer view is not set up: it has no password yet.", 503, mimetype="text/plain")
    now = time.time()
    if now < _auth["locked"]:
        return Response("Too many wrong passwords. Try again in a few minutes.", 429, {"Retry-After": str(int(_auth["locked"] - now) + 1)}, mimetype="text/plain")
    a = request.authorization
    if a and a.type == "basic" and a.username == ORG_USER and a.password:
        # a password that already passed is remembered (as a hash, in memory) so polling skips the slow check
        key = hashlib.sha256((h + "\0" + a.password).encode()).hexdigest()
        if _auth["ok"].get(key, 0) > now:
            return None
        if check_password_hash(h, a.password):
            _auth["ok"] = {k: v for k, v in _auth["ok"].items() if v > now}
            _auth["ok"][key] = now + REMEMBER_SEC
            return None
        _auth["fails"] = [t for t in _auth["fails"] if now - t < LOCK_WINDOW] + [now]
        if len(_auth["fails"]) >= LOCK_AFTER:
            _auth["locked"], _auth["fails"] = now + LOCK_SEC, []
    return Response("Organizers only.", 401, {"WWW-Authenticate": 'Basic realm="Range overview, organizers", charset="UTF-8"'}, mimetype="text/plain")


@app.route("/")
def index():
    return send_from_directory(os.path.join(HERE, "static"), "index.html")


@app.route("/summary")
def summary():
    """A one-page summary to print or save as an image, built in the browser from the same APIs (stage 6)."""
    return send_from_directory(os.path.join(HERE, "static"), "summary.html")


def state_file():
    """The delayed picture for spectators; the live one for the organizers' app."""
    return os.path.join(ORG_DIR, "live.json") if ORGANIZERS else os.path.join(DATA, "state.json")


def delayed():
    try:
        return json.load(open(state_file()))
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
    key = (upto, os.path.getmtime(state_file()))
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
        shown = json.load(open(state_file())).get("snaps", {})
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


if ORGANIZERS:
    @app.route("/health")
    def health_page():
        return send_from_directory(os.path.join(HERE, "static"), "health.html")

    @app.route("/api/health")
    def health_api():
        try:
            body = json.load(open(os.path.join(ORG_DIR, "health.json")))
        except (OSError, ValueError):
            body = {"missing": True}
        body["now"] = int(time.time())
        return Response(json.dumps(body), mimetype="application/json")


@app.errorhandler(405)
def nope(_):
    return Response("read only", 405)
