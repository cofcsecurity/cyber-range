"""Diagnostics page."""
import os
import traceback

from flask import Response


def register(ctx):
    @ctx.app.route("/debug")
    def debug():
        env = "\n".join("%s=%s" % kv for kv in sorted(os.environ.items()) if kv[0].startswith(("DB_", "RANGE_", "MONGO")))
        return Response("ACMEE web debug\n\n" + env + "\n", mimetype="text/plain")

    @ctx.app.errorhandler(500)
    def err(e):
        return Response("Internal error\n\n" + traceback.format_exc(), status=500, mimetype="text/plain")
