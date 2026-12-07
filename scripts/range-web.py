#!/usr/bin/env python3
"""The range builder, as one page in your browser.

Started by `scripts/range-select.sh --gui` (what the Shortcut runs). It serves
scripts/range-web.html on 127.0.0.1 only, behind a random token, and asks
range-select.sh --check about every change, so the page shows exactly the
checks a build runs (nothing is re-implemented here).

Exit status: 0 = Build (the final choices are printed to stdout as shell
assignments, for range-select.sh to eval); 1 = cancelled, closed or timed out.

Standard library only; written for Python 3.9 (the macOS system python).

Why the token and the Host check: any web page you have open could send requests
to 127.0.0.1, and a hostile DNS name can point at it ("DNS rebinding",
https://en.wikipedia.org/wiki/DNS_rebinding). A random token in the address plus an
exact Host header match keeps other pages out. Server basics:
https://docs.python.org/3/library/http.server.html
"""
import argparse
import json
import os
import re
import secrets
import shlex
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

NAME = re.compile(r"^[A-Za-z0-9_-]+$")
# setting values: words, numbers, IPs and web addresses (the selector re-checks each against its own rule)
VALUE = re.compile(r"^[A-Za-z0-9_.,:/?&=%@+#~-]*$")
RATING = {1: "Easy", 2: "Easy-Medium", 3: "Medium", 4: "Medium-Hard", 5: "Hard"}
GROUPS = ["yours", "Learn", "Cheap", "Practice", "Single tier", "Event", "Hard"]
PING_TIMEOUT = 45        # seconds without a ping from the open page = closed
FIRST_VISIT_TIMEOUT = 180


def read_tsv(path):
    rows = []
    if os.path.isfile(path):
        for line in open(path, encoding="utf-8"):
            line = line.rstrip("\n")
            if line and not line.startswith("#"):
                rows.append(line.split("|"))
    return rows


def read_env(path):
    """KEY="value" / KEY=value lines of a scenario.env or preset (not executed)."""
    out = {}
    if os.path.isfile(path):
        for line in open(path, encoding="utf-8"):
            m = re.match(r'^([A-Z_][A-Z0-9_]*)=(?:"([^"]*)"|([^;#\s]*))', line.strip())
            if m:
                out[m.group(1)] = m.group(2) if m.group(2) is not None else m.group(3)
    return out


class Builder:
    def __init__(self, repo):
        self.repo = repo
        self.sel = os.path.join(repo, ".range-selection.env")
        self.select = os.path.join(repo, "scripts", "range-select.sh")
        self.lock = threading.Lock()
        o = read_tsv(os.path.join(repo, "scripts", "range-options.tsv"))
        self.options = [dict(key=r[0], default=r[1] == "1", label=r[2], desc=r[3] if len(r) > 3 else "",
                             needs=r[4].split() if len(r) > 4 and r[4] else []) for r in o]
        s = read_tsv(os.path.join(repo, "scripts", "range-settings.tsv"))
        def helps(txt):
            return {a.split("=", 1)[0]: a.split("=", 1)[1] for a in txt.split(";") if "=" in a}
        self.settings = [dict(key=r[0], default=r[1], label=r[2], allowed=r[3] if len(r) > 3 else "",
                              help=helps(r[4]) if len(r) > 4 else {}) for r in s]
        self.opt_keys = {o["key"] for o in self.options}
        self.set_keys = {x["key"] for x in self.settings}
        self.set_by_key = {x["key"]: x for x in self.settings}
        self.setup = "acme"

    def setups(self):
        """Every setups/<name>/setup.env: the topology the scenarios run on."""
        d = os.path.join(self.repo, "setups")
        return [dict(id=n, desc=read_env(os.path.join(d, n, "setup.env")).get("SETUP_DESC", ""))
                for n in sorted(os.listdir(d)) if os.path.isfile(os.path.join(d, n, "setup.env"))]

    def use_setup(self, name):
        if name and name != self.setup:
            if not (isinstance(name, str) and NAME.match(name)) or name not in [x["id"] for x in self.setups()]:
                raise ValueError("unknown setup: %s" % name)
            self.setup = name

    def bad_value(self, k, v):
        """Same wording as range-select.sh's bad_value: label, key, value, what it takes."""
        x = self.set_by_key.get(k)
        if not x:
            return "unknown setting %s" % k
        a = x["allowed"]
        takes = {"ip": "an IPv4 address", "url": "a web address starting http:// or https://", "int": "a whole number",
                 "teams": "players:network for each team, comma separated (network full, standard or mini), like 4:mini,4:mini",
                 "": "plain text"}.get(a) or ("a whole number from %s" % a[4:].replace("-", " to ") if a.startswith("int:")
                                               else "one of: " + a.replace(",", ", "))
        return "%s (%s): %r is not accepted; it takes %s" % (x["label"], k, str(v), takes)

    # ---- static facts for the page
    def scenarios(self):
        d = os.path.join(self.repo, "setups", self.setup, "scenarios")
        out = []
        for name in sorted(os.listdir(d), key=lambda n: (int(n[5:]) if re.match(r"^tier-\d+$", n) else -1, n)):
            env = read_env(os.path.join(d, name, "scenario.env"))
            if not env:
                continue
            desc = env.get("SCENARIO_BLURB") or re.sub(r"\s*Organizer notes:.*$", "", env.get("SCENARIO_DESC", "")).rstrip(".")
            level = int(env.get("DIFFICULTY", "0") or 0)
            m = re.match(r"^tier-(\d+)$", name)
            labels = {o["key"]: o["label"] for o in self.options}
            out.append(dict(id=name, num=int(m.group(1)) if m else 0, title=("Tier " + m.group(1)) if m else "Baseline",
                            desc=desc, about=env.get("SCENARIO_ABOUT", desc), focus=env.get("SCENARIO_FOCUS", ""),
                            level=level, rating=RATING.get(level, ""), minutes=int(env.get("TIME_LIMIT_MIN", "0") or 0),
                            needs=[labels.get(n, n) for n in env.get("NEEDS", "").split()]))
        return out

    def presets(self):
        """Yours first, then the shipped ones by group. Each carries how hard, how long and what it costs."""
        out = []
        for d, yours in ((os.path.join(self.repo, "presets", "local"), True), (os.path.join(self.repo, "presets"), False)):
            if not os.path.isdir(d):
                continue
            for f in sorted(x for x in os.listdir(d) if x.endswith(".env")):
                n, env = f[:-4], read_env(os.path.join(d, f))
                try:
                    txt = open(os.path.join(d, f), encoding="utf-8").read()
                    mins = [int(x) for x in re.findall(r"PRACTICE_MIN=(\d+)", txt)]
                except (OSError, ValueError):
                    mins = []
                scs = (env.get("RANGE_SCENARIOS") or env.get("RANGE_SCENARIO") or "").split()
                out.append(dict(id=n, desc=env.get("PRESET_DESC", ""), group="yours" if yours else env.get("PRESET_GROUP", "Other"),
                                level=float(env.get("PRESET_LEVEL") or 0), cost=float(env.get("PRESET_COST") or 0),
                                minutes=mins[-1] if mins else 120, scenarios=scs, yours=yours))
        order = {g: i for i, g in enumerate(GROUPS)}
        key = lambda x: (order.get(x["group"], len(GROUPS)), int(x["id"][5:]) if re.match(r"^tier-\d+$", x["id"]) else 0, x["id"])
        return sorted(out, key=key)

    def save_preset(self, name, st, desc=""):
        """Keep the page's choices as one of your own presets (presets/local/NAME.env)."""
        if not NAME.match(name or "") or len(name) > 40:
            raise ValueError("a preset name is letters, digits, - and _ (up to 40)")
        args = self.args_for(st)
        args[0:1] = ["--save-preset", name] + (["--preset-desc", desc] if desc else [])
        with self.lock:
            p = subprocess.run(["/bin/bash", self.select] + args + ["--yes"], cwd=self.repo, capture_output=True,
                               text=True, timeout=60, stdin=subprocess.DEVNULL)
        if p.returncode != 0:
            msg = (p.stderr or p.stdout).strip().splitlines()
            raise ValueError(msg[-1] if msg else "could not save the preset")
        return name

    def delete_preset(self, name):
        if not NAME.match(name or ""):
            raise ValueError("bad preset name")
        p = subprocess.run(["/bin/bash", self.select, "--delete-preset", name], cwd=self.repo, capture_output=True,
                           text=True, timeout=30, stdin=subprocess.DEVNULL)
        if p.returncode != 0:
            raise ValueError((p.stderr or p.stdout).strip().splitlines()[-1])

    def plants(self):
        out = {}
        d = os.path.join(self.repo, "setups", self.setup, "scenarios")
        for name in os.listdir(d):
            rows = read_tsv(os.path.join(d, name, "plants.tsv"))
            out[name] = [dict(id=r[0], kind=r[1], label=r[2], needs=(r[5] if len(r) > 5 else "").replace("ENABLE_", ""))
                         for r in rows if len(r) > 2]
        return out

    def web_plugins(self):
        d = os.path.join(self.repo, "provision", "web", "vulns")
        return sorted(f[:-3] for f in os.listdir(d) if f.endswith(".py") and not f.startswith("_"))

    # ---- ask the selector
    def args_for(self, st):
        """Validated state -> range-select.sh flags (list args: nothing is ever shell-parsed)."""
        self.use_setup(st.get("setup"))
        scs = [s for s in st.get("scenarios", []) if isinstance(s, str)]
        if not scs or not all(NAME.match(s) for s in scs):
            raise ValueError("choose at least one scenario")
        args = ["--check", "--setup", self.setup, "--scenarios", " ".join(scs)]
        for k, v in (st.get("options") or {}).items():
            if k not in self.opt_keys:
                raise ValueError("unknown option %s" % str(k)[:40])
            args += ["--set", "%s=%s" % (k, "on" if v else "off")]
        for k, v in (st.get("settings") or {}).items():
            if k not in self.set_keys or not VALUE.match(str(v)):
                raise ValueError(self.bad_value(str(k)[:40], str(v)[:60]))
            args += ["--value", "%s=%s" % (k, v)]
        g, p = st.get("grace"), st.get("practice")
        try:
            if st.get("graceTyped"):
                args += ["--grace", str(int(g))]
            args += ["--practice", str(int(p))]
        except (TypeError, ValueError):
            raise ValueError("grace period and practice length must be whole numbers of minutes")
        by = {}
        for t in st.get("plantsOff") or []:
            sc, _, pid = str(t).partition(":")
            if not (NAME.match(sc) and NAME.match(pid)):
                raise ValueError("plant switch %r is not scenario:id" % str(t)[:40])
            by.setdefault(sc, []).append("-" + pid)
        for sc, ids in by.items():
            args += ["--plants", "%s:%s" % (sc, ",".join(ids))]
        web = [w for w in st.get("web") or [] if isinstance(w, str)]
        if web:
            if not all(re.match(r"^[a-z0-9_]+$", w) for w in web):
                raise ValueError("web extras: plugin names are lower-case letters, digits and _")
            args += ["--web-vulns", ",".join(web)]
        return args

    def run(self, args):
        with self.lock:
            p = subprocess.run(["/bin/bash", self.select] + args + ["--yes"], cwd=self.repo, capture_output=True,
                               text=True, timeout=60, stdin=subprocess.DEVNULL)
        if p.returncode != 0:
            msg = (p.stderr or p.stdout).strip().splitlines()
            raise ValueError(msg[-1] if msg else "the selector refused these choices")
        return self.parse(p.stdout)

    @staticmethod
    def parse(text):
        r = dict(options={}, settings={}, forced={}, hits=[], errors=[], warnings=[], notes=[])
        for line in text.splitlines():
            k, _, v = line.partition("\t")
            if k == "OPT":
                a, _, b = v.partition("="); r["options"][a] = b == "1"
            elif k == "SET":
                a, _, b = v.partition("="); r["settings"][a] = b
            elif k == "FORCED":
                a, _, b = v.partition("="); r["forced"].setdefault(a, []).append(b)
            elif k == "HIT":
                sc, _, rest = v.partition("|"); hid, _, lab = rest.partition("|")
                r["hits"].append(dict(scenario=sc, id=hid, label=lab))
            elif k == "ERR":
                r["errors"].append(v)
            elif k == "WARN":
                r["warnings"].append(v)
            elif k == "NOTE":
                r["notes"].append(v)
            elif k == "COST":   # the estimate leads the notes
                r["notes"].insert(0, v)
                m = re.search(r"\$([0-9][0-9,]*(?:\.[0-9]+)?)", v)
                r["cost"] = float(m.group(1).replace(",", "")) if m else None
            else:
                r[k] = v
        num = lambda x: int(x) if str(x).isdigit() else None
        scs = r.get("SCENARIOS", "").split()
        by = {}
        for t in r.get("PLANTS_OFF", "").split():
            by.setdefault(t.partition(":")[0], []).append(t)
        state = dict(setup=r.get("SETUP"), scenarios=scs, options=r["options"], settings=r["settings"],
                     practice=num(r.get("PRACTICE_MIN")), grace=num(r.get("GRACE_MIN")),
                     graceTyped=r.get("GRACE_TYPED") == "1", plantsOff=r.get("PLANTS_OFF", "").split(),
                     web=[w for w in r.get("WEB_VULNS", "").split(",") if w])
        diag = dict(errors=r["errors"], warnings=r["warnings"], notes=r["notes"], forced=r["forced"], hits=r["hits"],
                    effGrace=num(r.get("EFF_GRACE")), recGrace=num(r.get("REC_GRACE")), limit=num(r.get("LIMIT_MIN")),
                    tempo=num(r.get("TEMPO_PCT")), cost=r.get("cost"), level=r.get("LEVEL_AVG"), interval=num(r.get("ATTACK_IV")),
                    adversaries=num(r.get("N_ADV")), condensed=r.get("CONDENSED") == "1")
        return dict(state=state, diag=diag)

    def check(self, st):
        return self.run(self.args_for(st))

    def preset(self, name):
        if not NAME.match(name or ""):
            raise ValueError("bad preset")
        return self.run(["--check", "--setup", self.setup, "--preset", name])

    def initial(self):
        if os.path.isfile(self.sel):
            try:
                res = self.run(["--check", "--last"])
                self.use_setup(res["state"].get("setup"))
                return res, True
            except ValueError:
                pass
        return self.run(["--check", "--setup", self.setup]), False

    def final_block(self, st):
        """Shell assignments for range-select.sh to eval (every value validated and quoted)."""
        q = shlex.quote
        scs = st["scenarios"]
        lines = ["RANGE_SETUP=%s" % q(self.setup), "RANGE_SCENARIOS=%s" % q(" ".join(scs)), "RANGE_SCENARIO=%s" % q(scs[0]),
                 "PRACTICE_MIN=%d" % int(st["practice"]), "GRACE_MIN=%d" % int(st["grace"]),
                 "GRACE_TYPED=%d" % (1 if st.get("graceTyped") else 0),
                 "PLANTS_OFF=%s" % q(" ".join(st.get("plantsOff") or [])), "WEB_VULNS=%s" % q(",".join(st.get("web") or []))]
        for k, v in st["options"].items():
            if k in self.opt_keys:
                lines.append("%s=%d" % (k, 1 if v else 0))
        for k, v in st["settings"].items():
            if k in self.set_keys and VALUE.match(str(v)):
                lines.append("%s=%s" % (k, q(str(v))))
        return "\n".join(lines) + "\n"


def make_handler(b, token, port, outcome, done):
    page = os.path.join(b.repo, "scripts", "range-web.html")
    state = {"last_ping": None, "started": time.time()}
    outcome["state"] = state

    class H(BaseHTTPRequestHandler):
        server_version = "range-web"

        def log_message(self, *a):
            pass

        def _ok_host(self):
            return self.headers.get("Host", "") in ("127.0.0.1:%d" % port, "localhost:%d" % port)

        def _send(self, code, body, ctype="application/json"):
            data = body if isinstance(body, bytes) else json.dumps(body).encode()
            self.send_response(code)
            self.send_header("Content-Type", ctype + ("; charset=utf-8" if ctype != "application/json" else ""))
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("Referrer-Policy", "no-referrer")
            self.end_headers()
            self.wfile.write(data)

        def _authed(self):
            if not self._ok_host():
                return False
            return secrets.compare_digest(self.headers.get("X-Token", ""), token)

        def do_GET(self):
            path = self.path.split("?")[0]
            if path == "/":
                if not self._ok_host() or ("t=" + token) not in self.path:
                    return self._send(403, b"forbidden", "text/plain")
                return self._send(200, open(page, "rb").read(), "text/html")
            if not self._authed():
                return self._send(403, {"error": "forbidden"})
            if path == "/api/ping":
                state["last_ping"] = time.time()
                return self._send(200, {"ok": True})
            if path == "/api/init":
                state["last_ping"] = time.time()
                try:
                    res, has_last = b.initial()
                except ValueError as e:
                    return self._send(500, {"error": str(e)})
                return self._send(200, dict(setup=b.setup, setups=b.setups(), scenarios=b.scenarios(), presets=b.presets(),
                                            options=b.options, settings=b.settings, plants=b.plants(),
                                            web=b.web_plugins(), hasLast=has_last, **res))
            return self._send(404, {"error": "not found"})

        def do_POST(self):
            if not self._authed() or self.headers.get("Content-Type", "").split(";")[0] != "application/json":
                return self._send(403, {"error": "forbidden"})
            n = int(self.headers.get("Content-Length", "0") or 0)
            if n > 1_000_000:
                return self._send(413, {"error": "too large"})
            try:
                body = json.loads(self.rfile.read(n) or b"{}")
            except ValueError:
                return self._send(400, {"error": "bad json"})
            path = self.path.split("?")[0]
            try:
                if path == "/api/setup":
                    # a new setup: its scenarios and plants, and the selector's defaults for it
                    b.use_setup(body.get("setup"))
                    res = b.run(["--check", "--setup", b.setup])
                    return self._send(200, dict(setup=b.setup, scenarios=b.scenarios(), plants=b.plants(), **res))
                if path == "/api/check":
                    if body.get("reset"):
                        return self._send(200, b.run(["--check", "--setup", b.setup]))
                    return self._send(200, b.preset(body["preset"]) if body.get("preset") else b.check(body["state"]))
                if path == "/api/build":
                    res = b.check(body["state"])
                    if res["diag"]["errors"]:
                        return self._send(400, {"error": res["diag"]["errors"][0]})
                    if res["state"]["options"].get("ENABLE_DESTRUCTIVE") and body.get("confirm") != "yes":
                        return self._send(400, {"error": "type yes to confirm a destructive build"})
                    outcome["code"] = 0
                    outcome["block"] = b.final_block(res["state"])
                    progress = start_progress_page(b.repo)
                    threading.Timer(0.6, done).start()
                    return self._send(200, {"ok": True, "progress": progress})
                if path == "/api/save-preset":
                    name = b.save_preset(str(body.get("name", "")), body["state"], str(body.get("desc", ""))[:120])
                    return self._send(200, dict(saved=name, presets=b.presets()))
                if path == "/api/delete-preset":
                    b.delete_preset(str(body.get("name", "")))
                    return self._send(200, dict(presets=b.presets()))
                if path == "/api/cancel":
                    outcome["code"] = 1
                    threading.Timer(0.3, done).start()
                    return self._send(200, {"ok": True})
            except (ValueError, KeyError, TypeError) as e:
                return self._send(400, {"error": str(e) or "bad request"})
            return self._send(404, {"error": "not found"})

    return H


def start_progress_page(repo):
    """Start the build-progress page (range-status.py --serve) in its own session, so it outlives this
    server and the selector, and follows the build that range-up.sh starts next. Returns its address,
    or "" when it could not start (the page then shows where the log is instead)."""
    script = os.path.join(repo, "scripts", "range-status.py")
    if not os.path.isfile(script):
        return ""
    import tempfile
    d = tempfile.mkdtemp(prefix="range-progress-")
    url_file = os.path.join(d, "url")
    try:
        subprocess.Popen([sys.executable, script, "--serve", "--after", str(int(time.time())), "--url-file", url_file],
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                         start_new_session=True, close_fds=True, cwd=repo)
    except OSError:
        return ""
    for _ in range(40):
        if os.path.exists(url_file):
            try:
                with open(url_file) as f:
                    url = f.read().strip()
                os.remove(url_file)
                os.rmdir(d)
                return url
            except OSError:
                return ""
        time.sleep(0.1)
    return ""


def open_browser(url):
    """Open the page on macOS, Windows, Linux or WSL. If nothing works the printed URL still does.

    WSL has no desktop of its own, so it hands the address to Windows (wslview, or
    cmd.exe /c start): https://learn.microsoft.com/windows/wsl/
    """
    import shutil, webbrowser
    cmds = []
    rel = os.uname().release.lower() if hasattr(os, "uname") else ""
    if os.environ.get("WSL_DISTRO_NAME") or "microsoft" in rel:
        cmds += [["wslview", url], ["cmd.exe", "/c", "start", "", url.replace("&", "^&")]]
    cmds += [["open", url], ["xdg-open", url]]
    for c in cmds:
        if shutil.which(c[0]):
            try:
                if subprocess.run(c, check=False, timeout=10, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0:
                    return
            except (OSError, subprocess.SubprocessError):
                pass
    try:
        webbrowser.open(url)
    except Exception:
        pass


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--repo", required=True)
    ap.add_argument("--port", type=int, default=0)
    ap.add_argument("--no-open", action="store_true")
    a = ap.parse_args()
    b = Builder(a.repo)
    token = secrets.token_hex(16)
    outcome = {"code": 1}
    holder = {}
    srv = ThreadingHTTPServer(("127.0.0.1", a.port), lambda *x, **k: None)
    port = srv.server_address[1]
    srv.RequestHandlerClass = make_handler(b, token, port, outcome, lambda: threading.Thread(target=srv.shutdown).start())
    url = "http://127.0.0.1:%d/?t=%s" % (port, token)
    sys.stderr.write("Range builder: %s\n(opening it in your browser; if nothing opens, paste that address into one. Ctrl-C here to cancel)\n" % url)
    if not a.no_open:
        open_browser(url)

    def watchdog():
        st = outcome["state"]
        while True:
            time.sleep(2)
            now = time.time()
            if st["last_ping"] is None and now - st["started"] > FIRST_VISIT_TIMEOUT:
                sys.stderr.write("no browser connected; cancelled\n")
                break
            if st["last_ping"] is not None and now - st["last_ping"] > PING_TIMEOUT:
                sys.stderr.write("the page was closed; cancelled\n")
                break
        outcome["code"] = 1
        srv.shutdown()

    threading.Thread(target=watchdog, daemon=True).start()
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        outcome["code"] = 1
    srv.server_close()
    if outcome["code"] == 0:
        sys.stdout.write(outcome["block"])
    return outcome["code"]


if __name__ == "__main__":
    sys.exit(main())
