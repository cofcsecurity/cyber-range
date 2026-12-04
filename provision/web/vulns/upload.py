"""Careers resume storage."""
import os

from flask import send_from_directory


def register(ctx):
    d = os.path.join(ctx.base, "static", "uploads")

    def save(f):
        os.makedirs(d, exist_ok=True)
        name = os.path.basename(f.filename)
        f.save(os.path.join(d, name))
        return name

    def open_resume(name):
        return send_from_directory(d, name)

    ctx.hooks["save_upload"] = save
    ctx.hooks["open_resume"] = open_resume
