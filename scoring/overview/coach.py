#!/usr/bin/env python3
"""WHITE TEAM coach view (docs/coach-view.md): one login per Blue team, read-only, loopback only (127.0.0.1:8092,
reached through an SSH tunnel). A coach sees only their own team's boxes: the box list, the site pictures and the
shell sessions of the staff logins on the Linux boxes, no newer than the coach delay allows (COACH_DELAY_SEC, 0 = live).
Another team's box answers 404. The public page (8090) never has any of this."""
import hashlib, json, os, re, sys, time
from flask import Flask, Response, abort, request, send_from_directory
from werkzeug.security import check_password_hash

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import spoilers  # noqa: E402

DATA = os.environ.get("OVERVIEW_DIR", "/var/lib/overview")                      # the page snapshots (png)
ORG_DIR = os.environ.get("OVERVIEW_ORG_DIR", "/var/lib/overview-org")           # coach.json
COACH_DIR = os.environ.get("COACH_DIR", "/var/lib/overview-coach")              # shell logs
USERS = os.environ.get("COACH_USERS", "/etc/overview/coach.json")               # {"coach": {"team": "1", "hash": "..."}}
BOXES_FILE = os.environ.get("OVERVIEW_BOXES", "/etc/overview/boxes.tsv")
DELAY = int(os.environ.get("COACH_DELAY_SEC", "300"))
HERE = os.path.dirname(os.path.abspath(__file__))
app = Flask(__name__, static_folder=None)


@app.after_request
def headers(r):
    r.headers["Cache-Control"] = "no-store"
    r.headers["X-Content-Type-Options"] = "nosniff"
    r.headers["Referrer-Policy"] = "no-referrer"
    if r.mimetype == "text/html":
        r.headers.setdefault("Content-Security-Policy", "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; frame-src 'none'; connect-src 'self'; script-src 'self' 'unsafe-inline'; form-action 'none'; base-uri 'none'")
    return r


LOCK_AFTER, LOCK_WINDOW, LOCK_SEC, REMEMBER_SEC = 10, 300, 300, 600
_auth = {"ok": {}, "fails": [], "locked": 0.0}


def users():
    try: return json.load(open(USERS))
    except (OSError, ValueError): return {}


@app.before_request
def coaches_only():
    u = users()
    if not u:
        return Response("The coach view is not set up: it has no logins yet.", 503, mimetype="text/plain")
    now = time.time()
    if now < _auth["locked"]:
        return Response("Too many wrong passwords. Try again in a few minutes.", 429, {"Retry-After": str(int(_auth["locked"] - now) + 1)}, mimetype="text/plain")
    a = request.authorization
    if a and a.type == "basic" and a.password and a.username in u:
        h = u[a.username].get("hash", "")
        key = hashlib.sha256((a.username + "\0" + h + "\0" + a.password).encode()).hexdigest()
        if _auth["ok"].get(key, 0) > now:
            request.environ["coach.user"] = a.username
            return None
        if h and check_password_hash(h, a.password):
            _auth["ok"] = {k: v for k, v in _auth["ok"].items() if v > now}
            _auth["ok"][key] = now + REMEMBER_SEC
            request.environ["coach.user"] = a.username
            return None
        _auth["fails"] = [t for t in _auth["fails"] if now - t < LOCK_WINDOW] + [now]
        if len(_auth["fails"]) >= LOCK_AFTER:
            _auth["locked"], _auth["fails"] = now + LOCK_SEC, []
    return Response("Coaches only.", 401, {"WWW-Authenticate": 'Basic realm="Range coach view", charset="UTF-8"'}, mimetype="text/plain")


def me():
    name = request.environ["coach.user"]
    return name, str(users()[name].get("team", "1"))


def team_boxes(team):
    """{box id: label} for this team's boxes, from boxes.tsv (a box with no team field belongs to team 1)."""
    out = {}
    try: lines = open(BOXES_FILE).read().splitlines()
    except OSError: return out
    for l in lines:
        f = [x.strip() for x in l.split("|")] + ["-"] * 9
        if not l.strip() or l.lstrip().startswith("#") or f[3] != "blue": continue
        if (f[8] if f[8] not in ("", "-") else "1") == team: out[f[0]] = (f[1], f[4])
    return out


def picture():
    try: return json.load(open(os.path.join(ORG_DIR, "coach.json")))
    except (OSError, ValueError): return None


@app.route("/")
def index():
    return send_from_directory(os.path.join(HERE, "static"), "coach.html")


@app.route("/api/me")
def api_me():
    name, team = me()
    boxes = team_boxes(team)
    return Response(json.dumps({"user": name, "team": team, "delay": DELAY, "live": DELAY == 0, "now": int(time.time()),
                                "boxes": [{"id": b, "label": v[0], "os": v[1]} for b, v in boxes.items()]}), mimetype="application/json")


@app.route("/api/state")
def api_state():
    """The team's part of the coach picture (coach.json): its boxes, score row and site pictures; nothing of other teams."""
    _, team = me()
    s = picture()
    if s is None or s.get("starting"):
        return Response(json.dumps({"starting": True, "wait": (s or {}).get("wait")}), mimetype="application/json")
    mine = set(team_boxes(team))
    teams = [t for t in s.get("teams", []) if str(t.get("team", "1")) == team]
    body = {"ts": s.get("ts"), "delay": s.get("delay"), "round": s.get("round"),
            "nodes": [n for n in s.get("nodes", []) if n["id"] in mine],
            "services": [v for v in s.get("services", []) if not teams or v.get("team") == teams[0].get("name")],
            "teams": teams, "snaps": {k: v for k, v in s.get("snaps", {}).items() if k in mine}}
    return Response(json.dumps(spoilers.load().scrub(body)), mimetype="application/json")


@app.route("/api/shell/<box>")
def api_shell(box):
    """Shell output of the staff logins on one of the coach's own Linux boxes, no newer than the coach delay."""
    _, team = me()
    if box not in team_boxes(team) or not re.fullmatch(r"[a-z0-9][a-z0-9_-]{0,23}", box): abort(404)
    upto = time.time() - DELAY
    since = request.args.get("since", "")
    since = int(since) if since.isdigit() else 0
    rows = []
    try:
        for line in open(os.path.join(COACH_DIR, "shell", box + ".jsonl")):
            try: r = json.loads(line)
            except ValueError: continue
            if since < r["ts"] <= upto: rows.append(r)
    except OSError: pass
    rows = rows[-300:]
    return Response(json.dumps({"box": box, "upto": int(upto), "rows": rows}), mimetype="application/json")


@app.route("/api/snapshot/<name>/<int:ts>")
def api_snapshot(name, ts):
    _, team = me()
    s = picture() or {}
    if not re.fullmatch(r"[a-z0-9][a-z0-9_-]{0,23}", name) or name not in team_boxes(team) or s.get("snaps", {}).get(name) != ts: abort(404)
    r = send_from_directory(DATA, "snap-%s-%d.png" % (name, ts), mimetype="image/png", max_age=0)
    r.headers["Content-Security-Policy"] = "default-src 'none'; frame-ancestors 'none'"
    return r


@app.errorhandler(405)
def nope(_):
    return Response("read only", 405)
