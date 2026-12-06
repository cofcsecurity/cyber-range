#!/usr/bin/env python3
"""Spectator overview: the web app. READ-ONLY and public (spectators need no login), so it does
almost nothing: it serves one page, the collector's latest state.json, and the collector's
sanitised page snapshots. It has no way to reach a range box and takes no input beyond a fixed
set of snapshot names. See collector.py for where the data comes from."""
import json, os, re
from flask import Flask, Response, abort, send_from_directory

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
        r.headers.setdefault("Content-Security-Policy", "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; frame-src 'self'; connect-src 'self'; script-src 'self' 'unsafe-inline'")
    return r


@app.route("/")
def index():
    return send_from_directory(os.path.join(HERE, "static"), "index.html")


@app.route("/api/state")
def state():
    try:
        return Response(open(os.path.join(DATA, "state.json")).read(), mimetype="application/json")
    except OSError:
        return Response(json.dumps({"starting": True}), mimetype="application/json")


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
    r = send_from_directory(DATA, "snap-%s-%d.html" % (name, ts), mimetype="text/html", max_age=0)
    # inert: no scripts (stripped by the collector, blocked again here), no forms, no outside loads
    r.headers["Content-Security-Policy"] = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; frame-ancestors 'self'"
    return r


@app.errorhandler(405)
def nope(_):
    return Response("read only", 405)
