"""Response headers."""
import platform

import flask
import werkzeug


def register(ctx):
    powered = "Flask/%s Werkzeug/%s Python/%s" % (flask.__version__, werkzeug.__version__, platform.python_version())

    @ctx.app.after_request
    def hdr(resp):
        resp.headers["X-Powered-By"] = powered
        return resp
