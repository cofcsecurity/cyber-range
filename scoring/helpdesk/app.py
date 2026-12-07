"""Competition Help Desk (Gold team infrastructure, scoring box 10.0.20.10:8080).

Not part of the Blue network and not a target. Own SQLite database; it never
touches Blue's boxes.

  * Blue team (login blueteam): files tickets. The key one is a "scoring
    credential update": after Blue changes the password of an account the
    scoring engine logs in with, they send the new password here.
  * Gold (goldteam): can work the queue, but most of it is automated: scoring-credential
    tickets are applied the moment Blue submits them (HD_AUTO_APPLY=0 switches that off and
    makes Gold approve each one). Approving a scoring
    credential ticket writes the new password into the ScoringEngine account
    right away (docker exec into the scoring web container) and marks the ticket
    "applied". Gold can also reset team logins.

Config comes from /etc/helpdesk.env (written by scoring/deploy.sh). The access-
recovery tickets are carried out by recover.py on a timer, not by this app.
"""
import functools
import json
import os
import re
import secrets
import sqlite3
import subprocess
import time
from urllib.parse import urlsplit

import os as _os, sys as _sys
_sys.path.insert(0, _os.path.dirname(_os.path.abspath(__file__)))
import teams  # noqa: E402
from flask import (Flask, Response, abort, flash, g, redirect, render_template, request, session, url_for)
from werkzeug.security import check_password_hash, generate_password_hash

app = Flask(__name__)
app.secret_key = os.environ.get("HELPDESK_SECRET") or secrets.token_hex(16)
app.config.update(SESSION_COOKIE_SAMESITE="Lax", SESSION_COOKIE_HTTPONLY=True)
DB_PATH = os.environ.get("HELPDESK_DB", "/var/lib/helpdesk/helpdesk.db")
DOMAIN = os.environ.get("RANGE_DOMAIN", "range.internal")
# scored services that log in with an account: scoreboard service name -> default account
SCORING_ACCOUNTS = {
    "range-mysql": os.environ.get("RANGE_USER", "range_user"),
    "range-samba": "sambauser",
    "range-mail-smtp": os.environ.get("RANGE_MAILBOX", "range@" + DOMAIN),
    "range-mail-imap": os.environ.get("RANGE_MAILBOX_USER", "range"),
}
CATEGORIES = [("scoring-credential", "Scoring credential update"),
              ("access-recovery", "Access recovery (locked out of a box)"),
              ("service-issue", "Service issue"),
              ("question", "Question for the Gold team")]
STAFF = ("gold",)

# Access recovery: the Linux boxes Blue can file for, and each box's IT admin
# account (the one the lockout hit changes). Organizer accounts are refused.
BOXES = {"web": "10.0.10.10", "mail": "10.0.10.40", "mysql": "10.0.10.20",
         "samba": "10.0.10.30", "dns": "10.0.10.5", "mongo": "10.0.10.80"}
BOX_ADMINS = {"web": "webdev", "mail": "mailadmin", "mysql": "dbadmin",
              "samba": "fsops", "dns": "netadmin", "mongo": "mongoadmin"}
ORGANIZER_ACCOUNTS = ("ubuntu", "ec2-user", "admin", "root")
# Which recovery this event offers (written into /etc/helpdesk.env by deploy.sh).
RECOVERY_ON = os.environ.get("ENABLE_RECOVERY", "1") != "0"
WIN_LIFELINE = os.environ.get("ENABLE_WIN_LIFELINE", "0") == "1"
WINDOWS = {"dc": "10.0.10.60", "fs": "10.0.10.50", "ws1": "10.0.10.15", "ws2": "10.0.10.25"}
if WIN_LIFELINE:   # Windows boxes can only be recovered over SSM, so they are offered only with it
    BOXES.update(WINDOWS)
    BOX_ADMINS.update({b: "Administrator" for b in WINDOWS})
if not RECOVERY_ON:
    CATEGORIES = [c for c in CATEGORIES if c[0] != "access-recovery"]
# A recovery ticket's account name ends up in a command on the box (recover.py), so it
# must be a plain Linux/Windows user name and nothing else.
ACCOUNT_NAME = re.compile(r"^[A-Za-z_][A-Za-z0-9_.-]{0,31}$")
RECOVERY_DELAY_MIN = int(os.environ.get("RECOVERY_DELAY_MIN", "10"))
RECOVERY_COST = int(os.environ.get("RECOVERY_COST", "0"))
AUTO_RECOVERY = os.environ.get("HD_AUTO_RECOVERY", "1") != "0"
RECOVERY_BUDGET = int(os.environ.get("RECOVERY_BUDGET", "0"))   # allowed recovery tickets per team; 0 = unlimited
RECOVERY_COST_LOG = os.environ.get("RECOVERY_COST_LOG", "/var/lib/helpdesk/recovery-cost.log")
REHIT_BUMP_MIN = 5      # extra delay per PRIOR recovery ticket for the same box
REHIT_CAP_MIN = 30      # delay cap

SCHEMA = """
CREATE TABLE IF NOT EXISTS staff (username TEXT PRIMARY KEY, pw_hash TEXT NOT NULL, role TEXT NOT NULL,
  fails INTEGER NOT NULL DEFAULT 0, locked_until INTEGER NOT NULL DEFAULT 0, team TEXT NOT NULL DEFAULT '');
CREATE TABLE IF NOT EXISTS tickets (id INTEGER PRIMARY KEY AUTOINCREMENT, created TEXT DEFAULT CURRENT_TIMESTAMP,
  updated TEXT DEFAULT CURRENT_TIMESTAMP, requester TEXT, category TEXT, subject TEXT, body TEXT,
  status TEXT DEFAULT 'open', service TEXT, acct_user TEXT, new_password TEXT, handler TEXT, resolution TEXT,
  due_at INTEGER, author TEXT);
CREATE TABLE IF NOT EXISTS log (id INTEGER PRIMARY KEY AUTOINCREMENT, ts TEXT DEFAULT CURRENT_TIMESTAMP,
  actor TEXT, target TEXT, action TEXT, ok INTEGER, src TEXT);
"""


def db():
    """This request's SQLite connection, opened on first use and closed at teardown.

    Creates the tables and the two team logins the first time. `g` is Flask's
    per-request scratch space: https://flask.palletsprojects.com/en/latest/appcontext/
    """
    if "db" not in g:
        os.makedirs(os.path.dirname(DB_PATH), exist_ok=True)
        g.db = sqlite3.connect(DB_PATH)
        g.db.row_factory = sqlite3.Row
        g.db.executescript(SCHEMA)
        # migration: due_at (access-recovery tickets) on a pre-existing DB
        cols = [r[1] for r in g.db.execute("PRAGMA table_info(tickets)")]
        if "due_at" not in cols:
            g.db.execute("ALTER TABLE tickets ADD COLUMN due_at INTEGER")
        if "author" not in cols:   # who on the team opened it (requester stays the team: budget, visibility)
            g.db.execute("ALTER TABLE tickets ADD COLUMN author TEXT")
        if "team" not in [r[1] for r in g.db.execute("PRAGMA table_info(staff)")]:
            g.db.execute("ALTER TABLE staff ADD COLUMN team TEXT NOT NULL DEFAULT ''")
        logins = [(n, "blue", "HD_BLUE_PASSWORD" if n == "blueteam" else "HD_BLUE_PASSWORD_" + n[len("blueteam"):]) for n in teams.logins()]
        for name, role, env in logins + [("goldteam", "gold", "HD_GOLD_PASSWORD")]:
            if os.environ.get(env):
                g.db.execute("INSERT OR IGNORE INTO staff (username, pw_hash, role) VALUES (?,?,?)",
                             (name, generate_password_hash(os.environ[env]), role))
        g.db.commit()
    return g.db


@app.teardown_appcontext
def close_db(_):
    d = g.pop("db", None)
    if d is not None:
        d.close()


def log(actor, target, action, ok=True):
    db().execute("INSERT INTO log (actor, target, action, ok, src) VALUES (?,?,?,?,?)",
                 (actor, target, action, 1 if ok else 0, request.remote_addr))
    db().commit()


def login_required(*roles):
    """Decorator: the page needs a signed-in user, and one of `roles` if any are given."""
    def deco(fn):
        @functools.wraps(fn)
        def wrapper(*a, **kw):
            if not session.get("hd_user"):
                flash("Please sign in first.", "err")
                return redirect(url_for("login", next=request.path))
            if roles and session.get("hd_role") not in roles:
                abort(403)
            return fn(*a, **kw)
        return wrapper
    return deco


def me_team():
    """The shared team login this session belongs to (tickets, budget and visibility are per team;
    the person's own name goes on the ticket as its author and in the log)."""
    return session.get("hd_team") or session["hd_user"]


@app.route("/")
def index():
    return render_template("index.html")


@app.route("/login", methods=["GET", "POST"])
def login():
    if request.method == "POST":
        name, pw = request.form.get("username", "").strip(), request.form.get("password", "")
        row = db().execute("SELECT * FROM staff WHERE username=?", (name,)).fetchone()
        # No lockout: every player reaches this page through the jump box (one source
        # address), so any lockout would let one team lock the other out. The team
        # passwords are random 40-bit values; failures are logged for Gold.
        if row and check_password_hash(row["pw_hash"], pw):
            session.clear()
            session["hd_user"], session["hd_role"] = name, row["role"]
            session["hd_team"] = row["team"] or name     # a person's team is the shared login they belong to
            log(name, name, "login")
            return redirect(local_page(request.args.get("next", "")))
        else:
            log(name, name, "login", False)
            flash("Invalid username or password.", "err")
        return render_template("login.html"), 403
    return render_template("login.html")


def local_page(nxt):
    """Where to go after signing in: a page of this app named by ?next=, rebuilt from its route, so
    the redirect never carries the visitor's text (no "//host" or "/\\host" open redirect)."""
    try:
        endpoint, values = app.url_map.bind("localhost").match(urlsplit(nxt.replace("\\", "/")).path, method="GET")
        return url_for(endpoint, **values)
    except Exception:  # noqa: BLE001  (no such page, or not a page at all)
        return url_for("tickets")


@app.route("/logout")
def logout():
    session.clear()
    return redirect(url_for("index"))


def get_ticket(tid):
    """A ticket the signed-in user may see: Gold sees all, Blue only its own."""
    t = db().execute("SELECT * FROM tickets WHERE id=?", (tid,)).fetchone()
    if not t:
        abort(404)
    if session["hd_role"] not in STAFF and t["requester"] != me_team():
        abort(403)
    return t


@app.route("/tickets")
@login_required()
def tickets():
    role = session["hd_role"]
    if role in STAFF:
        rows = db().execute("SELECT * FROM tickets ORDER BY id DESC").fetchall()
    else:
        rows = db().execute("SELECT * FROM tickets WHERE requester=? ORDER BY id DESC", (me_team(),)).fetchall()
    return render_template("tickets.html", tickets=rows, role=role)


def new_form(code=200):
    return render_template("new.html", categories=CATEGORIES, accounts=SCORING_ACCOUNTS,
                           boxes={b: ip for b, ip in BOXES.items() if teams.has_box(b, me_team())}, box_admins=BOX_ADMINS, auto_recovery=AUTO_RECOVERY,
                           win_lifeline=WIN_LIFELINE, windows=sorted(WINDOWS),
                           delay=RECOVERY_DELAY_MIN), code


@app.route("/tickets/new", methods=["GET", "POST"])
@login_required("blue")
def new_ticket():
    if request.method == "GET":
        return new_form()
    f = request.form
    cat, subject, body = f.get("category", ""), f.get("subject", "").strip(), f.get("body", "").strip()
    service = acct = pw = ""
    due_at = None
    if cat not in dict(CATEGORIES):
        flash("Choose a ticket type.", "err")
        return new_form(400)
    if cat == "access-recovery":
        box = f.get("box", "")
        acct = f.get("rec_user", "").strip()   # its own field name: the credential form has acct_user
        if box not in BOXES or not teams.has_box(box, me_team()):
            flash("Pick the box you are locked out of.", "err")
            return new_form(400)
        if not acct or acct in ORGANIZER_ACCOUNTS or not ACCOUNT_NAME.match(acct):
            flash("Name the account to recover (the box's IT admin, not an organizer account).", "err")
            return new_form(400)
        # the budget: recovery tickets already spent (rejected ones do not count)
        if RECOVERY_BUDGET > 0:
            spent = db().execute("SELECT COUNT(*) FROM tickets WHERE category='access-recovery' "
                                 "AND requester=? AND status!='rejected'", (me_team(),)).fetchone()[0]
            if spent >= RECOVERY_BUDGET:
                cur = db().execute("INSERT INTO tickets (requester, author, category, subject, body, service, acct_user, status, handler, resolution) "
                                   "VALUES (?,?,?,?,?,?,?,'rejected','auto',?)",
                                   (me_team(), session["hd_user"], cat, "Access recovery for %s (%s)" % (box, acct),
                                    f.get("body", "").strip(), box, acct,
                                    "[auto] Rejected: the recovery budget (%d tickets) is used up. "
                                    "Ask the Gold team if you believe this is wrong." % RECOVERY_BUDGET))
                db().commit()
                log(session["hd_user"], "ticket %s" % cur.lastrowid, "ticket-over-budget")
                flash("Ticket #%s rejected: your team has used all %d recovery tickets." % (cur.lastrowid, RECOVERY_BUDGET), "err")
                return redirect(url_for("ticket", tid=cur.lastrowid))
        # the delay grows with each PRIOR recovery ticket for the same box, capped
        prior = db().execute("SELECT COUNT(*) FROM tickets WHERE category='access-recovery' AND service=?",
                             (box,)).fetchone()[0]
        delay_min = min(RECOVERY_DELAY_MIN + prior * REHIT_BUMP_MIN, REHIT_CAP_MIN)
        due_at = int(time.time()) + delay_min * 60
        service, pw = box, ""
        subject = subject or "Access recovery for %s (%s)" % (box, acct)
        body = body or ("Blue team is locked out of %s. Please reset %s to a fresh password, "
                        "remove the lockout (%s) and send the password back."
                        % (box, acct, "the firewall block on remote desktop and the disabled account"
                           if box in ("dc", "fs", "ws1", "ws2") else "the DenyUsers drop-in"))
    elif cat == "scoring-credential":
        service, acct, pw = f.get("service", ""), f.get("acct_user", "").strip(), f.get("new_password", "")
        if service not in SCORING_ACCOUNTS or not acct or not pw:
            flash("Pick the scored service, the account name and the new password.", "err")
            return new_form(400)
        subject = subject or "Scoring password update for %s" % service
        body = body or "Blue team changed the password for %s on %s. Please update the scoring engine." % (acct, service)
    if not subject:
        flash("Add a subject.", "err")
        return new_form(400)
    cur = db().execute("INSERT INTO tickets (requester, author, category, subject, body, service, acct_user, new_password, due_at) "
                       "VALUES (?,?,?,?,?,?,?,?,?)", (me_team(), session["hd_user"], cat, subject[:120], body, service, acct, pw, due_at))
    db().commit()
    log(session["hd_user"], "ticket %s" % cur.lastrowid, "ticket-new")
    tid = cur.lastrowid
    if cat == "access-recovery":
        if AUTO_RECOVERY:
            flash("Ticket #%s submitted. Recovery runs automatically once the delay expires "
                  "(%d min from now); the new password comes back in this ticket." % (tid, delay_min))
        else:
            flash("Ticket #%s submitted. The Gold team will work it by hand." % tid)
    elif cat == "scoring-credential" and AUTO_APPLY:
        if len(pw) < 8:
            db().execute("UPDATE tickets SET status='rejected', handler='auto', resolution=?, new_password='' WHERE id=?",
                         ("[auto] Password rejected: use at least 8 characters.", tid))
            db().commit()
            flash("Ticket #%s rejected: the password needs at least 8 characters." % tid, "err")
        else:
            ok, msg = apply_ticket(db().execute("SELECT * FROM tickets WHERE id=?", (tid,)).fetchone(), "auto")
            flash("Ticket #%s applied: the scoring engine now uses the new password." % tid if ok
                  else "Ticket #%s saved but the scoring engine update failed (%s). Press Retry." % (tid, msg), "" if ok else "err")
    elif cat in AUTO and AUTO_REPLY:
        status, note = AUTO[cat]
        db().execute("UPDATE tickets SET status=?, handler='auto', resolution=? WHERE id=?", (status, note, tid))
        db().commit()
        flash("Ticket #%s submitted." % tid)
    else:
        flash("Ticket #%s submitted. The Gold team will review it." % tid)
    return redirect(url_for("ticket", tid=tid))


@app.route("/tickets/<int:tid>")
@login_required()
def ticket(tid):
    return render_template("ticket.html", t=get_ticket(tid), role=session["hd_role"], auto_recovery=AUTO_RECOVERY)


def apply_to_scoring(service, username, password, team="Blue"):
    """Hand the new password to the root-owned helper (sudo, no password prompt).

    The values go in on stdin as JSON, so they never appear in a process list or a
    shell command line. Returns (ok, last line of the helper's output).
    """
    try:
        r = subprocess.run(["sudo", "-n", "/usr/local/sbin/helpdesk-apply"],
                           input=json.dumps({"service": service, "username": username, "password": password, "team": team}),
                           capture_output=True, text=True, timeout=60)
    except Exception as e:  # noqa: BLE001
        return False, type(e).__name__
    out = (r.stdout + r.stderr).strip().splitlines()
    return r.returncode == 0, (out[-1] if out else "no output")


def apply_ticket(t, who, note=""):
    """Write the ticket's new password into the scoring engine and record the result."""
    ok, msg = False, ""
    for attempt in range(3):
        ok, msg = apply_to_scoring(t["service"], t["acct_user"], t["new_password"], teams.scoring_team(t["requester"]))
        if ok or "no such" in msg or "no account" in msg:
            break
        time.sleep(2)
    pre = (note + " " if note else "")
    if ok:
        db().execute("UPDATE tickets SET status='applied', handler=?, resolution=?, new_password='', "
                     "updated=CURRENT_TIMESTAMP WHERE id=?", (who, pre + "[applied to the scoring engine: %s]" % msg, t["id"]))
    else:
        db().execute("UPDATE tickets SET status='approved', handler=?, resolution=?, updated=CURRENT_TIMESTAMP WHERE id=?",
                     (who, pre + "[scoring engine update failed: %s]" % msg, t["id"]))
    db().commit()
    log(who, "ticket %s" % t["id"], "ticket-apply", ok)
    return ok, msg


# What happens to the ticket types nobody needs to act on (looked up when a ticket is filed).
AUTO = {
    "service-issue": ("open", "[auto] Logged. Check the scoreboard for the failing round and your service logs first; "
                              "the Gold team will look when they can."),
    "question": ("closed", "[auto] Rules, scoring and the injects are on the scoreboard (Overview and Injects). "
                           "Anything not covered there: ask your Gold contact in person."),
}
AUTO_APPLY = os.environ.get("HD_AUTO_APPLY", "1") != "0"
AUTO_REPLY = os.environ.get("HD_AUTO_REPLY", "1") != "0"


@app.route("/tickets/<int:tid>/action", methods=["POST"])
@login_required()
def ticket_action(tid):
    t = get_ticket(tid)
    if session["hd_role"] not in STAFF and not (request.form.get("action") == "retry" and t["status"] == "approved"):
        abort(403)
    act, note = request.form.get("action", ""), request.form.get("resolution", "").strip()
    if t["status"] not in ("open", "approved"):
        flash("This ticket was already handled.", "err")
        return redirect(url_for("ticket", tid=tid))
    who = session["hd_user"]
    if act == "reject" and t["status"] == "open":
        db().execute("UPDATE tickets SET status='rejected', handler=?, resolution=?, new_password='', "
                     "updated=CURRENT_TIMESTAMP WHERE id=?", (who, note, tid))
        db().commit()
        log(who, "ticket %s" % tid, "ticket-reject")
        flash("Ticket #%s rejected." % tid)
    elif act == "recover" and t["category"] == "access-recovery" and t["status"] == "open":
        # the same code the timer runs, for one ticket, now (Gold-manual or impatient)
        try:
            # root reads the recovery key; the sudoers rule from scoring/deploy.sh allows exactly this
            p = subprocess.run(["sudo", "-n", "/usr/bin/python3", "/opt/scoring/helpdesk/recover.py", "--ticket", str(tid)],
                               capture_output=True, text=True, timeout=150)
            ok = p.returncode == 0
        except subprocess.TimeoutExpired:
            ok = False
        log(who, "ticket %s" % tid, "ticket-recover", ok)
        flash("Recovery done; the new password is on the ticket." if ok
              else "Recovery did not go through; the reason is on the ticket. Try scripts/gold-revive.sh.", "" if ok else "err")
    elif act in ("approve", "retry"):
        if t["category"] != "scoring-credential":
            db().execute("UPDATE tickets SET status='closed', handler=?, resolution=?, updated=CURRENT_TIMESTAMP WHERE id=?",
                         (who, note, tid))
            db().commit()
            log(who, "ticket %s" % tid, "ticket-resolve")
            flash("Ticket #%s resolved." % tid)
        else:
            ok, msg = apply_ticket(t, who, note)
            flash("Ticket #%s applied to the scoring engine." % tid if ok
                  else "Approved, but the scoring engine update failed: %s. Use Retry." % msg, "" if ok else "err")
    else:
        abort(400)
    return redirect(url_for("ticket", tid=tid))


@app.route("/admin")
@login_required(*STAFF)
def admin():
    logs = db().execute("SELECT ts, actor, target, action, ok, src FROM log ORDER BY id DESC LIMIT 25").fetchall()
    return render_template("admin.html", logs=[tuple(r) for r in logs], role=session["hd_role"], accounts=SCORING_ACCOUNTS, blue_logins=teams.logins())


@app.route("/admin/recovery-cost.csv")
@login_required(*STAFF)
def recovery_cost_csv():
    """The recovery-cost log as CSV for the scoring export: epoch,ticket,box,account,points."""
    rows = ["epoch,ticket,box,account,points"]
    try:
        with open(RECOVERY_COST_LOG) as fh:
            rows += [",".join(l.strip().split("|")) for l in fh if l.strip()]
    except OSError:
        pass
    total = sum(int(r.rsplit(",", 1)[1]) for r in rows[1:] if r.rsplit(",", 1)[1].isdigit())
    rows.append("total,,,,%d" % total)
    return Response("\n".join(rows) + "\n", mimetype="text/csv")


@app.route("/admin/reset", methods=["POST"])
@login_required("gold")
def admin_reset():
    target = request.form.get("target", "")
    if target not in teams.logins() + ("goldteam",):
        abort(400)
    temp = secrets.token_urlsafe(9) + "7a"
    db().execute("UPDATE staff SET pw_hash=?, fails=0, locked_until=0 WHERE username=?", (generate_password_hash(temp), target))
    db().commit()
    log(session["hd_user"], target, "reset-team")
    flash("Temporary password for %s: %s (shown once)." % (target, temp))
    return redirect(url_for("admin"))


@app.route("/admin/person", methods=["POST"])
@login_required("gold")
def admin_person():
    """Gold adds a named login for one player or removes it. The person joins a team (blueteam or
    goldteam), so budgets and the ticket list stay per team, while the log and each ticket's
    author name the person."""
    f = request.form
    name, team = f.get("name", "").strip().lower(), f.get("team", "")
    if not re.fullmatch(r"[a-z][a-z0-9._-]{1,23}", name) or name in teams.logins() + ("goldteam",):
        flash("Names are 2-24 characters: letters, digits, dot, dash, underscore.", "err")
        return redirect(url_for("admin"))
    if f.get("do") == "remove":
        db().execute("DELETE FROM staff WHERE username=? AND team!=''", (name,))
        db().commit(); log(session["hd_user"], name, "person-remove")
        flash("Removed %s." % name)
        return redirect(url_for("admin"))
    if team not in teams.logins() + ("goldteam",):
        abort(400)
    role = db().execute("SELECT role FROM staff WHERE username=?", (team,)).fetchone()
    if not role:
        abort(400)
    temp = secrets.token_urlsafe(9) + "7a"
    try:
        db().execute("INSERT INTO staff (username, pw_hash, role, team) VALUES (?,?,?,?)",
                     (name, generate_password_hash(temp), role["role"], team))
    except sqlite3.IntegrityError:
        db().execute("UPDATE staff SET pw_hash=? WHERE username=? AND team!=''", (generate_password_hash(temp), name))
    db().commit(); log(session["hd_user"], name, "person-add:" + team)
    flash("Login %s on %s, password %s (shown once)." % (name, team, temp))
    return redirect(url_for("admin"))
