#!/usr/bin/env python3
"""WHITE TEAM coach view (docs/coach-view.md): one login per Blue team, read-only, loopback only (127.0.0.1:8092,
reached through an SSH tunnel). A coach sees only their own team's boxes: the box list, the site pictures and the
shell sessions of the ordinary (employee) logins on the Linux boxes, no newer than the coach delay allows (COACH_DELAY_SEC, 0 = live).
Another team's box answers 404. The public page (8090) never has any of this."""
from urllib.parse import urlparse
import fcntl, hashlib, json, os, pty, re, select, signal, struct, subprocess, sys, termios, threading, time
from flask import Flask, Response, abort, request, send_file, send_from_directory
from werkzeug.security import check_password_hash

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import spoilers  # noqa: E402
import coach_guac  # noqa: E402
try:
    from flask_sock import Sock
except ImportError:    # only the interactive part needs it
    Sock = None

DATA = os.environ.get("OVERVIEW_DIR", "/var/lib/overview")                      # the page snapshots (png)
ORG_DIR = os.environ.get("OVERVIEW_COACH_FEED", "/var/lib/overview-coachfeed")  # coach.json, the delayed picture (never the undelayed organizer files)
COACH_DIR = os.environ.get("COACH_DIR", "/var/lib/overview-coach")              # shell logs
USERS = os.environ.get("COACH_USERS", "/etc/overview/coach.json")               # {"coach": {"team": "1", "hash": "..."}}
BOXES_FILE = os.environ.get("OVERVIEW_BOXES", "/etc/overview/boxes.tsv")
DELAY = int(os.environ.get("COACH_DELAY_SEC", "300"))
INTERACTIVE = os.environ.get("ENABLE_COACH_INTERACTIVE") == "1"   # live attach to the players' shared terminals (docs/coach-view.md)
KEYS = os.path.join(COACH_DIR, "keys")
AUDIT = os.path.join(COACH_DIR, "audit.jsonl")
HERE = os.path.dirname(os.path.abspath(__file__))
app = Flask(__name__, static_folder=None)


@app.after_request
def headers(r):
    r.headers["Cache-Control"] = "no-store"
    r.headers["X-Content-Type-Options"] = "nosniff"
    r.headers["Referrer-Policy"] = "no-referrer"
    if r.mimetype == "text/html":
        r.headers.setdefault("Content-Security-Policy", "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; frame-src " + ("http://localhost:8095 http://127.0.0.1:8095" if INTERACTIVE else "'none'") + "; connect-src 'self'; script-src 'self' 'unsafe-inline'; form-action 'none'; base-uri 'none'")
    return r


LOCK_AFTER, LOCK_WINDOW, LOCK_SEC, REMEMBER_SEC = 10, 300, 300, 600
_auth = {"ok": {}, "fails": {}, "locked": {}}   # failures and lockouts are per coach login (every request arrives from the tunnel, so an address means nothing)


def users():
    try: return json.load(open(USERS))
    except (OSError, ValueError): return {}


@app.before_request
def coaches_only():
    u = users()
    if not u:
        return Response("The coach view is not set up: it has no logins yet.", 503, mimetype="text/plain")
    now = time.time()
    a = request.authorization
    who = (a.username if a and a.type == "basic" else "") or ""
    who = who[:64] if who in u else "?"      # unknown names share one bucket, so a flood of made-up names cannot lock real coaches out
    if now < _auth["locked"].get(who, 0):
        return Response("Too many wrong passwords. Try again in a few minutes.", 429, {"Retry-After": str(int(_auth["locked"][who] - now) + 1)}, mimetype="text/plain")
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
    if a and a.type == "basic" and a.password:
        f = [t for t in _auth["fails"].get(who, []) if now - t < LOCK_WINDOW] + [now]
        _auth["fails"][who] = f
        if len(f) >= LOCK_AFTER:
            _auth["locked"][who], _auth["fails"][who] = now + LOCK_SEC, []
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
        if (f[8] if f[8] not in ("", "-") else "1") == team: out[f[0]] = (f[1], f[4], f[2])
    return out


def sites_for(team):
    """{box id: local port} of the coach sites (coach_proxy.py) for this team's boxes, only while interactive coaching is on."""
    if not INTERACTIVE: return {}
    try: m = json.load(open(os.path.join(COACH_DIR, "sites.json")))
    except (OSError, ValueError): return {}
    mine = team_boxes(team)
    return {b: p for b, p in m.items() if b in mine}


def picture():
    try: return json.load(open(os.path.join(ORG_DIR, "coach.json")))
    except (OSError, ValueError): return None


@app.route("/")
def index():
    return send_from_directory(os.path.join(HERE, "static"), "coach.html")


def guac_for(team):
    """{box id: {"view": client id, "control": client id}} for this team's Windows boxes, while interactive coaching is on: the
    entries of coach_guac.py in Guacamole (127.0.0.1:8095, opened in the coach's browser through the SSH tunnel)."""
    if not INTERACTIVE: return {}
    return {b: {m: coach_guac.client_id("%s (%s)" % (v[0], m)) for m in ("view", "control")}
            for b, v in team_boxes(team).items() if v[1] == "windows" and not coach_guac.is_dc(b) and os.path.isfile(os.path.join(COACH_DIR, "winpw", b))}


@app.route("/api/shadow/<box>/<mode>", methods=["POST"])
def api_shadow(box, mode):
    """The coach opened a shadow session on a Windows box of their team: logged (the session itself runs in Guacamole)."""
    name, team = me()
    if not INTERACTIVE or mode not in ("view", "control") or box not in guac_for(team): abort(404)
    audit(name, team, "shadow", box=box, mode=mode)
    return Response("{}", mimetype="application/json")


@app.route("/api/me")
def api_me():
    name, team = me()
    boxes = team_boxes(team)
    return Response(json.dumps({"user": name, "team": team, "delay": DELAY, "live": DELAY == 0, "interactive": INTERACTIVE, "sites": sites_for(team), "guac": guac_for(team), "now": int(time.time()),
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


@app.route("/api/win/<box>")
def api_win(box):
    """The latest desktop pictures of a Windows box of the coach's own team, no newer than the coach delay."""
    _, team = me()
    mine = team_boxes(team)
    if box not in mine or mine[box][1] != "windows" or not re.fullmatch(r"[a-z0-9][a-z0-9_-]{0,23}", box): abort(404)
    upto, best = time.time() - DELAY, {}
    d = os.path.join(COACH_DIR, "win", box)
    try:
        for n in os.listdir(d):
            m = re.fullmatch(r"([A-Za-z0-9_.-]{1,32})\.(\d+)\.jpg", n)
            if m and int(m.group(2)) <= upto and int(m.group(2)) > best.get(m.group(1), 0): best[m.group(1)] = int(m.group(2))
    except OSError: pass
    return Response(json.dumps({"box": box, "shots": [{"user": u, "ts": t} for u, t in sorted(best.items())]}), mimetype="application/json")


@app.route("/api/winshot/<box>/<user>/<int:ts>")
def api_winshot(box, user, ts):
    _, team = me()
    mine = team_boxes(team)
    if box not in mine or mine[box][1] != "windows" or not re.fullmatch(r"[A-Za-z0-9_.-]{1,32}", user) or ts > time.time() - DELAY: abort(404)
    p = os.path.join(COACH_DIR, "win", box, "%s.%d.jpg" % (user, ts))
    if not os.path.isfile(p): abort(404)
    r = send_file(p, mimetype="image/jpeg", max_age=0)
    r.headers["Content-Security-Policy"] = "default-src 'none'; frame-ancestors 'none'"
    return r


# ---- interactive coaching (ENABLE_COACH_INTERACTIVE) --------------------------------------------------------------
VENDOR = {"xterm.js": "text/javascript", "xterm.css": "text/css", "addon-fit.js": "text/javascript"}


@app.route("/vendor/<name>")
def vendor(name):
    if name not in VENDOR: abort(404)
    r = send_from_directory(os.path.join(HERE, "static", "vendor"), name, mimetype=VENDOR[name])
    r.headers["Cache-Control"] = "max-age=3600"
    return r


def audit(coach, team, event, **kw):
    """One line per coach action, for the organizers' record (never on the public feed)."""
    try:
        with open(AUDIT, "a") as f: f.write(json.dumps({"ts": int(time.time()), "coach": coach, "team": team, "event": event, **kw}) + "\n")
    except OSError: pass


def ssh_cmd(box, ip, arg):
    key = os.path.join(KEYS, box)
    return ["ssh", "-tt", "-i", key, "-o", "BatchMode=yes", "-o", "IdentitiesOnly=yes", "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null",
            "-o", "LogLevel=ERROR", "-o", "ConnectTimeout=8", "-o", "ServerAliveInterval=15", "wt-coach@" + ip, arg]


def coach_box(box):
    """The coach's own box (else 404), only while interactive coaching is on."""
    name, team = me()
    b = team_boxes(team).get(box)
    if not INTERACTIVE or b is None or b[1] != "linux" or not b[2] or b[2] == "-" or not os.path.exists(os.path.join(KEYS, box)): abort(404)
    return name, team, b[2]


@app.route("/api/sessions/<box>")
def api_sessions(box):
    """Which ordinary accounts have a shared terminal open on the box right now."""
    name, team, ip = coach_box(box)
    try:
        out = subprocess.run([a for a in ssh_cmd(box, ip, "list") if a != "-tt"], capture_output=True, text=True, timeout=15).stdout
    except (OSError, subprocess.SubprocessError):
        out = ""
    users_ = sorted({l.strip() for l in out.splitlines() if re.fullmatch(r"[a-z_][a-z0-9_.-]{0,31}", l.strip())})
    return Response(json.dumps({"box": box, "users": users_}), mimetype="application/json")


if Sock is not None:
    sock = Sock(app)

    @sock.route("/ws/attach/<box>/<user>/<mode>")
    def ws_attach(ws, box, user, mode):
        """A web terminal onto one player's shared tmux session: mode ro = watch, rw = take over. Everything typed is logged."""
        name, team, ip = coach_box(box)
        if not re.fullmatch(r"[a-z_][a-z0-9_.-]{0,31}", user) or mode not in ("ro", "rw"): abort(404)
        # a page on another origin cannot open this terminal with the coach's saved login (cross-site WebSocket hijacking)
        origin = request.headers.get("Origin", "")
        o = urlparse(origin)
        if not origin or o.netloc != request.host or o.hostname not in ("localhost", "127.0.0.1", "::1"): abort(403)
        pid, fd = pty.fork()
        if pid == 0:
            os.execvp("ssh", ssh_cmd(box, ip, "%s %s" % (user, mode)))
        def size(cols, rows):
            try: fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", int(rows), int(cols), 0, 0))
            except (OSError, ValueError): pass
        size(100, 30)
        audit(name, team, "attach", box=box, user=user, mode=mode)
        alive = {"v": True}
        def pump():
            while alive["v"]:
                r, _, _ = select.select([fd], [], [], 0.5)
                if fd in r:
                    try: data = os.read(fd, 4096)
                    except OSError: break
                    if not data: break
                    try: ws.send(data.decode("utf-8", "replace"))
                    except Exception: break
            alive["v"] = False
        t = threading.Thread(target=pump, daemon=True); t.start()
        buf, last = "", time.time()
        try:
            while alive["v"]:
                try: msg = ws.receive(timeout=1)
                except Exception: break
                if msg is None:
                    if time.time() - last > 2 and buf: audit(name, team, "typed", box=box, user=user, text=buf); buf = ""
                    continue
                try: m = json.loads(msg)
                except ValueError: continue
                if m.get("t") == "resize": size(m.get("cols", 100), m.get("rows", 30))
                elif m.get("t") == "in" and mode == "rw":      # a watching coach cannot type, whatever the browser sends
                    d = str(m.get("d", ""))[:4096]
                    os.write(fd, d.encode()); buf += d
                    if "\r" in d or len(buf) > 200: audit(name, team, "typed", box=box, user=user, text=buf); buf = ""
                    last = time.time()
        finally:
            alive["v"] = False
            if buf: audit(name, team, "typed", box=box, user=user, text=buf)
            audit(name, team, "detach", box=box, user=user, mode=mode)
            try: os.kill(pid, signal.SIGHUP); os.waitpid(pid, 0)
            except OSError: pass


@app.errorhandler(405)
def nope(_):
    return Response("read only", 405)
