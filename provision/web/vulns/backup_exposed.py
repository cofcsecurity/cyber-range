"""Archive files."""
import hashlib
import os
from datetime import date

from flask import Response, abort

TABLES = ("staff_logins", "support_cases", "users")


def register(ctx):
    done = []

    @ctx.app.before_request
    def ensure():
        if done:
            return
        try:
            ctx.execute("INSERT IGNORE INTO staff_logins (username, pw_hash, note) VALUES (%s,%s,%s)",
                        ["bwilson", "md5$" + hashlib.md5(b"roadrunner").hexdigest(), "returns desk (old CMS)"])
            done.append(1)
        except Exception:
            pass

    def lit(v):
        if v is None:
            return "NULL"
        if isinstance(v, (int, float)):
            return str(v)
        return "'" + str(v).replace("\\", "\\\\").replace("'", "\\'") + "'"

    def dump():
        out = ["-- MySQL dump 10.13  Distrib 8.0.36, for Linux (x86_64)",
               "-- Host: db.range.internal    Database: " + os.environ.get("DB_NAME", "appdb"), ""]
        for t in TABLES:
            rows = ctx.query("SELECT * FROM " + t)
            out.append("-- Dumping data for table `%s`" % t)
            for r in rows:
                out.append("INSERT INTO `%s` (%s) VALUES (%s);" % (
                    t, ",".join("`%s`" % k for k in r), ",".join(lit(v) for v in r.values())))
            out.append("")
        return "\n".join(out)

    def env_bak():
        return "".join("%s=%s\n" % (k, os.environ.get(k, "")) for k in ("DB_HOST", "DB_USER", "DB_PASSWORD", "DB_NAME")) \
            .replace("DB_HOST=\n", "DB_HOST=db.range.internal\n")

    files = {"site-%s.sql.bak" % date.today().strftime("%Y-%m"): dump,
             ".env.bak": env_bak,
             "notes.txt": lambda: "TODO: move the backups out of /backup before the audit. -- IT\n"}

    @ctx.app.route("/backup/")
    def backup_index():
        rows = "".join('<li><a href="/backup/%s">%s</a></li>' % (n, n) for n in files)
        return Response("<html><body><h1>Index of /backup/</h1><ul>%s</ul></body></html>" % rows, mimetype="text/html")

    @ctx.app.route("/backup/<name>")
    def backup_file(name):
        if name not in files:
            abort(404)
        return Response(files[name](), mimetype="text/plain")

    @ctx.app.route("/.env.bak")
    def envbak():
        return Response(env_bak(), mimetype="text/plain")
