"""ACMEE Corporation: company website and staff intranet (web box, 10.0.10.10).

The public site (products, customer feedback, support, careers, contact) reads
MySQL; the intranet reads the HR directory (MySQL) and company news (Mongo). Returns 503 when MySQL
is unreachable. Optional modules in /opt/rangeweb/plugins/*.py are loaded at start.

Flask basics (routes, templates, sessions): https://flask.palletsprojects.com/
"""
import glob
import hashlib
import hmac
import importlib.util
import os
import re
import secrets
import types

import pymysql
from markupsafe import Markup
from flask import Flask, Response, abort, redirect, render_template, request, send_from_directory, session, url_for
from werkzeug.security import check_password_hash, generate_password_hash

BASE = os.path.dirname(os.path.abspath(__file__))
app = Flask(__name__)
app.secret_key = open(os.path.join(BASE, "secret.key")).read().strip()
DOMAIN = os.environ.get("RANGE_DOMAIN", "range.internal")
DB = dict(host=os.environ.get("DB_HOST", "db." + DOMAIN), user=os.environ.get("DB_USER", "range_user"),
          password=os.environ.get("DB_PASSWORD", ""), database=os.environ.get("DB_NAME", "appdb"),
          connect_timeout=3, cursorclass=pymysql.cursors.DictCursor, autocommit=True)
# DictCursor returns rows as {"column": value}; autocommit makes every statement stand
# alone (the site never needs a multi-statement transaction).
# https://pymysql.readthedocs.io/en/latest/modules/cursors.html
MONGO_URI = os.environ.get("MONGO_URI", "mongodb://mongo.%s:27017/" % DOMAIN)
BRAND = "ACMEE Corporation"
UPLOAD_DIR = os.path.join(BASE, "uploads")
BROCHURES = os.path.join(BASE, "brochures")

# Extension points. Each page calls the function stored under its name in HOOKS, so a
# plugin can change how one feature works without editing this file. The defaults are
# set further down; FEATURES records which plugins loaded, for the templates.
FEATURES = set()
HOOKS = {}


def db():
    # a fresh connection per query: simple, and plenty for a small company site
    return pymysql.connect(**DB)


def query(sql, args=None, one=False):
    """Run a SELECT; `args` fill the %s placeholders. one=True returns the first row or None."""
    c = db()
    try:
        with c.cursor() as cur:
            cur.execute(sql, args)
            rows = cur.fetchall()
            return (rows[0] if rows else None) if one else rows
    finally:
        c.close()


def execute(sql, args=None):
    c = db()
    try:
        with c.cursor() as cur:
            cur.execute(sql, args)
    finally:
        c.close()


class SearchError(Exception):
    pass


# ---- built-in behaviour for each extension point
def default_search(q, cat):
    sql, args = "SELECT id, sku, name, price, blurb, category, icon FROM products WHERE 1=1", []
    if q:
        sql += " AND (name LIKE %s OR blurb LIKE %s)"; args += ["%" + q + "%"] * 2
    if cat:
        sql += " AND category=%s"; args.append(cat)
    return query(sql + " ORDER BY id", args)


def default_case_lookup(ref, email):
    return query("SELECT ref, customer, product, opened, status, last_note FROM support_cases "
                 "WHERE ref=%s AND email=%s", [ref, email])


def default_save_upload(f):
    ext = os.path.splitext(f.filename or "")[1].lower()
    if ext not in (".pdf", ".txt", ".doc", ".docx"):
        raise ValueError("Please upload a PDF, Word or text file.")
    os.makedirs(UPLOAD_DIR, exist_ok=True)
    name = secrets.token_hex(6) + ext
    f.save(os.path.join(UPLOAD_DIR, name))
    return name


def default_read_brochure(name):
    return send_from_directory(BROCHURES, name, mimetype="text/plain")


def default_open_resume(name):
    # downloads, never rendered in the browser
    return send_from_directory(UPLOAD_DIR, name, as_attachment=True)


def check_staff_login(user, password):
    row = query("SELECT pw_hash FROM staff_logins WHERE username=%s", [user], one=True) if user and password else None
    if not row:
        return False
    h = row["pw_hash"] or ""
    if h.startswith("md5$"):   # accounts carried over from the old CMS
        return hmac.compare_digest(h[4:], hashlib.md5(password.encode()).hexdigest())
    return check_password_hash(h, password)


HOOKS["product_search"] = default_search
HOOKS["case_lookup"] = default_case_lookup
HOOKS["review_html"] = lambda body: body           # Jinja escapes it
HOOKS["save_upload"] = default_save_upload
HOOKS["read_brochure"] = default_read_brochure
HOOKS["open_resume"] = default_open_resume
HOOKS["admin_login"] = check_staff_login


def news(limit=10):
    """Latest company announcements from Mongo; an empty list if Mongo is down, so pages still load."""
    try:
        from pymongo import MongoClient   # imported here so the rest of the site runs without it
        cl = MongoClient(MONGO_URI, serverSelectionTimeoutMS=2000)
        rows = list(cl.appdb.announcements.find({}, {"_id": 0}).sort("date", -1).limit(limit))
        cl.close()
        return rows
    except Exception:
        return []


def load_plugins():
    """Import every plugins/*.py and call its register(ctx).

    ctx hands a plugin what it may use (the app, the database helpers, HOOKS). Loading a
    module from a file path: https://docs.python.org/3/library/importlib.html#importing-a-source-file-directly
    """
    ctx = types.SimpleNamespace(app=app, query=query, execute=execute, hooks=HOOKS, features=FEATURES,
                                base=BASE, upload_dir=UPLOAD_DIR, brochures=BROCHURES, SearchError=SearchError,
                                hash_password=generate_password_hash)
    for path in sorted(glob.glob(os.path.join(BASE, "plugins", "*.py"))):
        spec = importlib.util.spec_from_file_location("plugin_" + os.path.basename(path)[:-3], path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        mod.register(ctx)
        FEATURES.add(os.path.basename(path)[:-3])


# Values every template can use without each route passing them:
# https://flask.palletsprojects.com/en/latest/templating/#context-processors
@app.context_processor
def inject():
    return {"domain": DOMAIN, "brand": BRAND, "hooks": HOOKS, "stars": stars}


def stars(n):
    # Markup tells Jinja this HTML is final and must not be escaped; n is forced to 0..5 first
    n = max(0, min(5, int(n or 0)))
    return Markup('<span class="on">%s</span><span class="off">%s</span>' % ("\u2605" * n, "\u2605" * (5 - n)))


# any database error shows the "temporarily unavailable" page with HTTP 503
@app.errorhandler(pymysql.err.Error)
def db_down(e):
    return render_template("unavailable.html", err=type(e).__name__), 503


# ---- public site ----
@app.route("/")
def home():
    featured = query("SELECT id, name, price, blurb, icon FROM products ORDER BY id LIMIT 4")
    latest = query("SELECT r.name, r.rating, r.title, p.name AS product FROM reviews r "
                   "JOIN products p ON p.id=r.product_id ORDER BY r.id DESC LIMIT 3")
    return render_template("home.html", featured=featured, latest=latest)


@app.route("/products")
def products():
    q, cat = request.args.get("q", "").strip(), request.args.get("cat", "").strip()
    err = None
    try:
        rows = HOOKS["product_search"](q, cat)
    except SearchError as e:
        rows, err = [], str(e)
    cats = [r["category"] for r in query("SELECT DISTINCT category FROM products ORDER BY category")]
    return render_template("products.html", rows=rows, q=q, cat=cat, cats=cats, err=err)


@app.route("/products/<int:pid>")
def product(pid):
    p = query("SELECT id, sku, name, price, blurb, category, icon FROM products WHERE id=%s", [pid], one=True)
    if not p:
        abort(404)
    revs = query("SELECT name, rating, title, body, created FROM reviews WHERE product_id=%s ORDER BY id DESC LIMIT 5", [pid])
    return render_template("product.html", p=p, revs=revs)


@app.route("/feedback", methods=["GET", "POST"])
def feedback():
    plist = query("SELECT id, name FROM products ORDER BY name")
    sent = False
    if request.method == "POST":
        f = request.form
        name, title, body = f.get("name", "").strip(), f.get("title", "").strip(), f.get("body", "").strip()
        try:
            pid, rating = int(f.get("product", 0)), int(f.get("rating", 0))
        except ValueError:
            pid, rating = 0, 0
        if name and body and title and 1 <= rating <= 5 and any(p["id"] == pid for p in plist):
            execute("INSERT INTO reviews (product_id, name, rating, title, body) VALUES (%s,%s,%s,%s,%s)",
                    [pid, name[:80], rating, title[:120], body[:2000]])
            sent = True
    try:
        sel = int(request.args.get("product", 0))
    except ValueError:
        sel = 0
    sql = ("SELECT r.name, r.rating, r.title, r.body, r.created, p.name AS product, p.id AS pid FROM reviews r "
           "JOIN products p ON p.id=r.product_id")
    rows = query(sql + (" WHERE p.id=%s" if sel else "") + " ORDER BY r.id DESC LIMIT 30", [sel] if sel else None)
    summary = query("SELECT COUNT(*) AS n, AVG(rating) AS avg FROM reviews", one=True)
    return render_template("feedback.html", rows=rows, plist=plist, sel=sel, sent=sent, summary=summary)


@app.route("/about")
def about():
    return render_template("about.html")


@app.route("/support")
def support():
    return render_template("support.html")


@app.route("/support/case")
def support_case():
    ref, email = request.args.get("ref", "").strip(), request.args.get("email", "").strip()
    rows, err = None, None
    if ref and email:
        try:
            rows = HOOKS["case_lookup"](ref, email)
        except SearchError as e:
            rows, err = [], str(e)
    return render_template("case.html", ref=ref, email=email, rows=rows, err=err)


@app.route("/contact", methods=["GET", "POST"])
def contact():
    sent = False
    if request.method == "POST":
        name, email, body = (request.form.get(k, "").strip() for k in ("name", "email", "body"))
        if name and body:
            execute("INSERT INTO messages (name, email, body) VALUES (%s,%s,%s)", [name[:80], email[:120], body[:2000]])
            sent = True
    return render_template("contact.html", sent=sent)


OPENINGS = [("Customer Returns Clerk", "Support", "Three openings. Handle returns, refund claims and customer letters."),
            ("Rocket Mechanic", "Warehouse", "Assemble and test solid-fuel boosters. Two years of experience."),
            ("Litigation Paralegal", "Legal", "Product liability cases. Full time."),
            ("Junior Sysadmin", "IT", "Help keep the lights on. Weekends on call.")]


@app.route("/careers", methods=["GET", "POST"])
def careers():
    msg = err = None
    if request.method == "POST":
        name, email = request.form.get("name", "").strip(), request.form.get("email", "").strip()
        f = request.files.get("resume")
        if not name or not email or not f or not f.filename:
            err = "Name, email and a resume file are required."
        else:
            try:
                stored = HOOKS["save_upload"](f)
                execute("INSERT INTO applications (name, email, filename) VALUES (%s,%s,%s)", [name[:80], email[:120], stored])
                msg = "Thanks, %s. We received your application." % name
            except ValueError as e:
                err = str(e)
    return render_template("careers.html", openings=OPENINGS, msg=msg, err=err)


@app.route("/downloads")
def downloads():
    names = sorted(os.listdir(BROCHURES)) if os.path.isdir(BROCHURES) else []
    return render_template("downloads.html", names=names)


@app.route("/download")
def download():
    name = request.args.get("file", "")
    if not name:
        return redirect(url_for("downloads"))
    return HOOKS["read_brochure"](name)


@app.route("/robots.txt")
def robots():
    return Response("User-agent: *\nDisallow: /admin\nDisallow: /backup/\nDisallow: /intranet\n", mimetype="text/plain")


def admin_user():
    return session.get("admin")


def csrf_ok():
    # every admin form carries a per-session token; compare_digest takes the same time
    # whatever the input. https://owasp.org/www-community/attacks/csrf
    t = session.get("csrf")
    return bool(t) and hmac.compare_digest(t, request.form.get("csrf", ""))


@app.route("/admin", methods=["GET", "POST"])
def admin():
    bad = False
    if request.method == "POST":
        u = request.form.get("u", "").strip()
        if HOOKS["admin_login"](u, request.form.get("p", "")):
            session.clear()
            session["admin"] = u
            session["csrf"] = secrets.token_hex(16)
            return redirect(url_for("admin"))
        bad = True
    if not admin_user():
        return render_template("admin.html", ok=False, bad=bad)
    session.setdefault("csrf", secrets.token_hex(16))
    return render_template("admin.html", ok=True, bad=False, who=admin_user(), csrf=session["csrf"],
                           msgs=query("SELECT name, email, body, created FROM messages ORDER BY id DESC LIMIT 50"),
                           apps=query("SELECT name, email, filename, created FROM applications ORDER BY id DESC LIMIT 50"),
                           reviews=query("SELECT r.id, r.name, r.rating, r.title, r.body, r.created, p.name AS product "
                                         "FROM reviews r LEFT JOIN products p ON p.id=r.product_id ORDER BY r.id DESC LIMIT 20"),
                           staff=query("SELECT username, note, created FROM staff_logins ORDER BY id"))


@app.route("/admin/resume/<path:name>")
def admin_resume(name):
    if not admin_user():
        return redirect(url_for("admin"))
    return HOOKS["open_resume"](os.path.basename(name))


@app.route("/admin/reviews/<int:rid>/delete", methods=["POST"])
def admin_review_delete(rid):
    if not admin_user() or not csrf_ok():
        abort(403)
    execute("DELETE FROM reviews WHERE id=%s", [rid])
    return redirect(url_for("admin"))


@app.route("/admin/staff", methods=["POST"])
def admin_staff():
    if not admin_user() or not csrf_ok():
        abort(403)
    u, p, note = request.form.get("username", "").strip(), request.form.get("password", ""), request.form.get("note", "").strip()
    if u and len(p) >= 8:
        execute("INSERT INTO staff_logins (username, pw_hash, note) VALUES (%s,%s,%s) "
                "ON DUPLICATE KEY UPDATE pw_hash=VALUES(pw_hash), note=VALUES(note)",
                [u[:40], generate_password_hash(p), note[:80]])
    return redirect(url_for("admin"))


@app.route("/admin/staff/<username>/delete", methods=["POST"])
def admin_staff_delete(username):
    if not admin_user() or not csrf_ok():
        abort(403)
    if username != admin_user():
        execute("DELETE FROM staff_logins WHERE username=%s", [username])
    return redirect(url_for("admin"))


@app.route("/admin/logout")
def admin_logout():
    session.clear()
    return redirect(url_for("admin"))


# ---- staff intranet ----
# Staff only, behind a plain login: the same staff logins as the site admin (check_staff_login). It is weak on purpose: one
# password check, no lockout, no second factor. A staff sign-in opens the intranet, never the admin panel.
@app.before_request
def intranet_gate():
    if request.path.startswith("/intranet") and request.path != "/intranet/login" and not session.get("staff"):
        return redirect(url_for("intranet_login", next=request.path))


@app.route("/intranet/login", methods=["GET", "POST"])
def intranet_login():
    bad = False
    if request.method == "POST":
        u = request.form.get("u", "").strip()
        if check_staff_login(u, request.form.get("p", "")):
            session["staff"] = u
            # only a known intranet page is ever the target; the requested value is looked up, never used as the URL
            pages = {"/intranet": url_for("intranet"), "/intranet/directory": url_for("directory"),
                     "/intranet/news": url_for("news_page"), "/intranet/resources": url_for("resources")}
            return redirect(pages.get(request.args.get("next", ""), url_for("intranet")))
        bad = True
    return render_template("intranet_login.html", bad=bad)


@app.route("/intranet/logout")
def intranet_logout():
    session.pop("staff", None)
    return redirect(url_for("intranet_login"))


@app.route("/intranet")
def intranet():
    return render_template("intranet.html", news=news(3))


@app.route("/intranet/directory")
def directory():
    return render_template("directory.html", users=query("SELECT name, role FROM users ORDER BY name"))


@app.route("/intranet/news")
def news_page():
    return render_template("news.html", news=news())


@app.route("/intranet/resources")
def resources():
    return render_template("resources.html")


load_plugins()   # last, so plugins see every route and default above
