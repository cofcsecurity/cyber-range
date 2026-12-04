"""Site admin account."""


def register(ctx):
    done = []

    @ctx.app.before_request
    def ensure():
        if done:
            return
        try:
            ctx.execute("INSERT IGNORE INTO staff_logins (username, pw_hash, note) VALUES (%s,%s,%s)",
                        ["admin", ctx.hash_password("admin"), "initial setup"])
            done.append(1)
        except Exception:
            pass
