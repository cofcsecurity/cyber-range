"""Review formatting."""
from markupsafe import Markup


def register(ctx):
    ctx.hooks["review_html"] = lambda body: Markup(body)
