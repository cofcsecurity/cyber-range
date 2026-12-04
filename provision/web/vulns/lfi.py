"""Brochure reader."""
import os

from flask import Response, abort


def register(ctx):
    def read(name):
        try:
            with open(os.path.join(ctx.brochures, name), "rb") as f:
                return Response(f.read(), mimetype="text/plain")
        except OSError:
            abort(404)
    ctx.hooks["read_brochure"] = read
