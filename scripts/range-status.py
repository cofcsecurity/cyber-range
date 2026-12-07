#!/usr/bin/env python3
"""Where the range build is: the phase, how far along, and about how long is left.

  scripts/range-status.sh              one look at the newest build
  scripts/range-status.sh --watch      keep the view up until the build ends (q or Ctrl-C leaves it;
                                       the build carries on)
  scripts/range-status.sh --json       the same as JSON
  scripts/range-status.sh --log FILE   a particular build log instead of the newest

range-up.sh shows --watch itself when it runs in a terminal, and the browser page (range-web.py)
starts --serve, a small page that follows the build, when you press Build.

It reads the build log (~/Library/Logs/cyber-range/range-up-*.log). range-up.sh and
provision-range.sh write "#progress ..." lines there: the phases, the provisioning steps, the
end. Terraform's own lines give the resource count. Time left comes from how long the same
phases took in earlier builds (the median of the last few), or from typical times when there
are none yet. Logs from before the marks existed are read as well as they can be.

Exit status: 0 built, 1 failed, 3 still running, 4 no build found, 5 stopped before the end.
Standard library only; written for Python 3.9 (the macOS system python).
"""
import argparse
import glob
import json
import os
import re
import secrets
import shlex
import subprocess
import sys
import threading
import time

LOG_DIR = os.environ.get("RANGE_LOG_DIR") or os.path.expanduser("~/Library/Logs/cyber-range")
ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
MARK = re.compile(r"^#progress (.*)$")
PLAN = re.compile(r"Plan: (\d+) to add, (\d+) to change, (\d+) to destroy")
DONE_RES = re.compile(r": (Creation|Modifications|Destruction) complete after")
TF_ERR = re.compile(r"^[│|]?\s*Error: (.+)$")
NAME_TIME = re.compile(r"range-up-(\d{8}-\d{6})\.log$")

PHASES = ["terraform", "provision", "vpn", "scoring", "summary"]
LABEL = {
    "terraform": "Create the AWS resources",
    "provision": "Set up the boxes",
    "vpn": "Write the VPN configs",
    "scoring": "Start the scoring engine",
    "clock": "Start the event clock",
    "summary": "Collect the addresses and logins",
}
# typical minutes per phase (from the builds of December 2026), used until there is history
TYPICAL_MIN = {"terraform": 3, "provision": 20, "vpn": 0.5, "scoring": 4, "clock": 0.5, "summary": 1}
# typical minutes per provisioning step: stage 2 holds the Caldera image build, the long pole
TYPICAL_STEP_MIN = {"stage 1": 1, "stage 2": 10, "stage 3": 3, "stage 4": 2, "stage 5": 2, "stage 6": 1, "scenario": 1}
HISTORY = 6        # earlier builds the estimate looks at
STOPPED_AFTER = 3600   # a log nobody has written to for this long, with no live build, has stopped


def kv(text):
    """'phase=terraform label="a b" t=1' -> {'phase': 'terraform', 'label': 'a b', 't': '1'}; bare words map to ''."""
    out = {}
    try:
        words = shlex.split(text)
    except ValueError:
        words = text.split()
    for w in words:
        k, _, v = w.partition("=")
        out[k] = v
    return out


def name_time(path):
    m = NAME_TIME.search(path)
    if not m:
        return os.path.getmtime(path)
    return time.mktime(time.strptime(m.group(1), "%Y%m%d-%H%M%S"))


def step_key(label):
    m = re.match(r"(stage \d+)", label or "")
    return m.group(1) if m else "scenario"


def parse_log(path):
    """Everything the views need from one build log."""
    info = dict(path=path, started=name_time(path), marks=False, phases=None, phase=None, phase_t={}, steps=[],
                plan_total=None, done_res=0, end=None, end_t=None, reason="", warnings=False, pid=None, errors=[],
                warns=[], last=[], summary=[], tf_done=False, tf_failed=False, provision_seen=False, scoring_seen=False, scenarios="",
                mtime=os.path.getmtime(path))
    in_summary = False
    with open(path, encoding="utf-8", errors="replace") as f:
        for raw in f:
            line = ANSI.sub("", raw.rstrip("\n")).rstrip()
            m = MARK.match(line)
            if m:
                d = kv(m.group(1))
                info["marks"] = True
                t = float(d.get("t") or 0) or None
                if "start" in d:
                    info["phases"] = (d.get("phases") or "").split() or None
                    info["scenarios"] = d.get("scenarios", "")
                    if t:
                        info["started"] = t
                if d.get("phase"):
                    info["phase"] = d["phase"]
                    info["phase_t"][d["phase"]] = t
                if d.get("step"):
                    i, _, n = d["step"].partition("/")
                    info["steps"].append((int(i or 0), int(n or 0), d.get("label", ""), t))
                if d.get("pid"):
                    info["pid"] = int(d["pid"])
                if d.get("end"):
                    info["end"], info["end_t"], info["reason"] = d["end"], t, d.get("reason", "")
                    info["warnings"] = d.get("warnings") == "1"
                continue
            if not line.strip():
                continue
            if in_summary:
                info["summary"].append(line)
                if line.startswith("====="):
                    in_summary = False
                continue
            if "Range is up" in line and line.startswith("====="):
                in_summary = True
                info["summary"] = [line]
                continue
            p = PLAN.search(line)
            if p:
                info["plan_total"] = sum(int(x) for x in p.groups())
            elif "No changes." in line and info["plan_total"] is None:
                info["plan_total"] = 0
            if DONE_RES.search(line):
                info["done_res"] += 1
            if "=== Range build finished" in line:
                info["tf_done"] = True
            if "=== Terraform FAILED" in line:
                info["tf_failed"] = True
            if line.startswith("[provision]"):
                info["provision_seen"] = True
            if line.startswith("[scoring]"):
                info["scoring_seen"] = True
            e = TF_ERR.match(line)
            if e and ("Error: " + e.group(1)) not in info["errors"]:
                info["errors"].append("Error: " + e.group(1))
            if line.startswith("WARN:") or "unreachable, skipping" in line or " and was stopped" in line or "finished with failures:" in line:
                if line not in info["warns"]:
                    info["warns"].append(line)
            if set(line) <= set("│╷╵ |"):
                continue
            info["last"] = (info["last"] + [line])[-6:]
    return info


def alive(pid):
    if not pid:
        return False
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError:
        return False


def build_running():
    """No pid in the log (an older build): is any range-up.sh running?"""
    try:
        return subprocess.run(["pgrep", "-f", "scripts/range-up.sh"], stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL).returncode == 0
    except OSError:
        return False


def logs():
    return sorted(glob.glob(os.path.join(LOG_DIR, "range-up-*.log")), key=name_time)


def median(xs):
    xs = sorted(xs)
    if not xs:
        return None
    n = len(xs)
    return xs[n // 2] if n % 2 else (xs[n // 2 - 1] + xs[n // 2]) / 2.0


def history(exclude=None):
    """Seconds per phase and per provisioning step in earlier finished builds (median of the last few)."""
    ph, st = {}, {}
    done = 0
    for path in reversed(logs()):
        if path == exclude or done >= HISTORY:
            continue
        try:
            info = parse_log(path)
        except OSError:
            continue
        if not info["marks"] or info["end"] != "ok":
            continue
        done += 1
        order = sorted((t, p) for p, t in info["phase_t"].items() if t)
        for i, (t, p) in enumerate(order):
            nxt = order[i + 1][0] if i + 1 < len(order) else info["end_t"]
            if nxt:
                ph.setdefault(p, []).append(nxt - t)
        steps = info["steps"]
        after = [t for t, p in order if p != "provision" and steps and t and t > steps[-1][3]]
        for i, (_, _, label, t) in enumerate(steps):
            nxt = steps[i + 1][3] if i + 1 < len(steps) else (min(after) if after else None)
            if t and nxt:
                st.setdefault(step_key(label), []).append(nxt - t)
    return {k: median(v) for k, v in ph.items()}, {k: median(v) for k, v in st.items()}


def pretty_step(label):
    m = re.match(r"stage \d+: (.*)", label or "")
    if not m:
        m2 = re.match(r"scenario (.*)", label or "")
        return ("planting " + m2.group(1).replace("tier-", "tier ")) if m2 else (label or "")
    names = m.group(1).split()
    if names and all(n.startswith("users-") for n in names):
        return "accounts on " + ", ".join(n[6:] for n in names)
    return ", ".join(names)


def fmt_min(sec):
    if sec is None:
        return ""
    if sec < 60:
        return "under a minute"
    m = int(round(sec / 60.0))
    if m < 60:
        return "%d min" % m
    return "%d h %02d min" % (m // 60, m % 60)


def clock(t):
    return time.strftime("%H:%M", time.localtime(t)) if t else ""


def status(path=None, after=None, now=None):
    """The build's state as a dict (what --json prints and the browser page draws)."""
    now = now or time.time()
    if path is None:
        cands = logs()
        if after is not None:
            cands = [p for p in cands if name_time(p) >= after - 2]
        if not cands:
            return dict(state="waiting" if after is not None else "none", percent=0, phases=[], errors=[], warns=[], last=[],
                        summary=[], log="", log_dir=LOG_DIR)
        path = cands[-1]
    info = parse_log(path)
    phases = info["phases"] or list(PHASES)

    # where it is
    if info["marks"]:
        cur = info["phase"]
    elif info["summary"]:
        cur = "summary"
    elif info["scoring_seen"]:
        cur = "scoring"
    elif info["provision_seen"] or info["tf_done"]:
        cur = "provision"
    else:
        cur = "terraform"
    if info["end"]:
        state = "ok" if info["end"] == "ok" else "failed"
    elif not info["marks"] and info["summary"]:
        state = "ok"
    elif not info["marks"] and (info["tf_failed"] or (info["errors"] and not info["tf_done"] and not build_running())):
        state = "failed"
    else:
        running = alive(info["pid"]) if info["pid"] else build_running()
        state = "running" if running and now - info["mtime"] < 6 * 3600 else "stopped"
        if state == "running" and not info["pid"] and now - info["mtime"] > STOPPED_AFTER and path != logs()[-1]:
            state = "stopped"
    if info["tf_failed"] and state != "ok":
        state = "failed"

    hp, hs = history(exclude=path)
    exp = {p: (max(hp[p], 1.0) if hp.get(p) is not None else TYPICAL_MIN.get(p, 1) * 60.0) for p in phases}
    if cur not in phases:
        cur = phases[0] if cur is None else cur
        if cur not in exp:
            exp[cur] = TYPICAL_MIN.get(cur, 1) * 60.0
            phases = phases + [cur]
    idx = phases.index(cur)
    t_cur = info["phase_t"].get(cur) or info["started"]
    if not info["marks"]:   # an older log has no phase times: assume the earlier phases took their usual time
        t_cur = min(now, info["started"] + sum(exp[p] for p in phases[:idx]))
    el_cur = max(0.0, now - t_cur)

    # how far through the current phase
    detail = ""
    if cur == "terraform":
        tot = info["plan_total"]
        if tot is None:
            frac, detail = min(el_cur / exp[cur], 0.2), "planning"
        elif tot == 0:
            frac, detail = 1.0, "nothing to change"
        else:
            frac = min(info["done_res"] / float(tot), 1.0)
            detail = "%d of %d resources" % (min(info["done_res"], tot), tot)
    elif cur == "provision" and info["steps"]:
        steps = info["steps"]
        i, n, label, t = steps[-1]
        keys = [step_key(s[2]) for s in steps]
        last_stage = max([int(k.split()[1]) for k in keys if k.startswith("stage ")] or [0])
        future = ["stage %d" % s for s in range(last_stage + 1, 7)] + ["scenario"] * n
        keys = (keys + future)[:max(n, len(keys))]
        w = [max(hs[k], 1.0) if hs.get(k) is not None else TYPICAL_STEP_MIN.get(k, 1) * 60.0 for k in keys]
        el_step = max(0.0, now - (t or now))
        done_w = sum(w[:i - 1])
        frac = (done_w + min(el_step / w[i - 1], 0.9) * w[i - 1]) / sum(w) if sum(w) else 0.0
        detail = "step %d of %d: %s" % (i, n, pretty_step(label))
    else:
        frac = min(el_cur / exp[cur], 0.9) if exp[cur] else 0.0
        if cur == "provision":
            prov = [x for x in info["last"] if x.startswith("[provision]")]
            detail = prov[-1][len("[provision] "):].rstrip(".") if prov else ""

    total = sum(exp[p] for p in phases) or 1.0
    done_before = sum(exp[p] for p in phases[:idx])
    if state == "ok":
        percent, eta = 100, 0
    else:
        percent = int(min(99, 100.0 * (done_before + frac * exp[cur]) / total))
        eta = exp[cur] * (1 - frac) + sum(exp[p] for p in phases[idx + 1:]) if state == "running" else None
    long_run = state == "running" and el_cur > 1.5 * exp[cur] + 120

    rows = []
    for j, p in enumerate(phases):
        if state == "ok" or j < idx:
            ps = "done"
        elif j == idx:
            ps = {"running": "active", "failed": "failed", "stopped": "stopped"}.get(state, "active")
        else:
            ps = "pending"
        d = ""
        if p == cur and ps != "done":
            d = detail
        elif p == "terraform" and ps == "done" and info["plan_total"]:
            d = "%d resources" % info["plan_total"]
        elif p == "provision" and ps == "done" and info["steps"]:
            d = "%d steps" % info["steps"][-1][1]
        rows.append(dict(name=p, label=LABEL.get(p, p), state=ps, detail=d))
    reason = info["reason"]
    if state == "failed" and not reason:
        reason = "terraform stopped with an error" if info["errors"] else "the build stopped with an error"
    return dict(state=state, log=path, log_dir=LOG_DIR, started=info["started"], started_clock=clock(info["started"]),
                elapsed=now - info["started"], percent=percent, eta=eta, eta_text=fmt_min(eta) if eta is not None else "",
                eta_clock=clock(now + eta) if eta else "", long=long_run, phase=cur, phase_label=LABEL.get(cur, cur),
                detail=detail, phases=rows, errors=info["errors"][-5:], warns=info["warns"][-5:], last=info["last"][-6:],
                summary=info["summary"], reason=reason, warnings=info["warnings"] or bool(info["warns"]),
                scenarios=info["scenarios"], history=bool(hp))


# ---------------------------------------------------------------- terminal view

class Style:
    def __init__(self):
        enc = (os.environ.get("LC_ALL") or os.environ.get("LC_CTYPE") or os.environ.get("LANG") or "").lower()
        utf = "utf-8" in enc or "utf8" in enc
        color = sys.stdout.isatty() and not os.environ.get("NO_COLOR") and os.environ.get("TERM", "dumb") != "dumb"
        e = (lambda c: "\033[" + c + "m") if color else (lambda c: "")
        self.B, self.D, self.Z = e("1"), e("2"), e("0")
        self.G, self.Y, self.R, self.C = e("32"), e("33"), e("31"), e("36")
        self.ok, self.err, self.warn, self.cur, self.rule, self.full, self.empty = (
            ("✔", "✖", "▲", "▸", "─", "█", "░") if utf else ("+", "x", "!", ">", "-", "#", "."))


def render(s, width=78, watching=False):
    st = Style()
    out = []
    w = max(40, min(width, 100))
    title = "%s CYBER RANGE %s %sbuild progress%s" % (st.C + st.B, st.Z, st.D, st.Z)
    if s["state"] in ("none", "waiting"):
        out.append(title)
        out.append(st.D + st.rule * w + st.Z)
        out.append(" No build yet." if s["state"] == "none" else " Waiting for the build to start...")
        out.append(st.D + " Logs: %s%s" % (s["log_dir"], st.Z))
        return "\n".join(out)
    started = "started %s, %s ago" % (s["started_clock"], fmt_min(s["elapsed"]).replace("under a minute", "moments"))
    out.append(title + "   " + st.D + started + st.Z)
    out.append(st.D + st.rule * w + st.Z)
    barw = max(10, min(36, w - 50))
    fill = int(round(barw * s["percent"] / 100.0))
    col = {"ok": st.G, "failed": st.R, "stopped": st.Y}.get(s["state"], st.C)
    bar = col + st.full * fill + st.Z + st.D + st.empty * (barw - fill) + st.Z
    if s["state"] == "running":
        tail = "nearly done"
        if s["eta"] and s["eta"] >= 60:
            tail = "about %s left (done around %s)" % (s["eta_text"], s["eta_clock"])
        elif s["eta"]:
            tail = "under a minute left"
        if s["long"]:
            tail = "taking longer than usual"
    elif s["state"] == "ok":
        tail = st.G + st.B + "built" + st.Z + (st.Y + ", with warnings" + st.Z if s["warnings"] else "")
    elif s["state"] == "failed":
        tail = st.R + st.B + "FAILED" + st.Z
    else:
        tail = st.Y + "stopped before the end" + st.Z
    out.append(" %s %3d%%  %s" % (bar, s["percent"], tail))
    out.append("")
    for r in s["phases"]:
        g = {"done": st.G + st.ok, "active": st.C + st.cur, "failed": st.R + st.err, "stopped": st.Y + st.warn}.get(r["state"], " ")
        lab = r["label"]
        lab = (st.B + lab + st.Z) if r["state"] in ("active", "failed", "stopped") else (st.D + lab + st.Z if r["state"] == "pending" else lab)
        pad = " " * max(1, 34 - len(r["label"]))
        out.append(" %s%s %s%s%s" % (g, st.Z, lab, pad, st.D + r["detail"] + st.Z))
    if s["state"] == "failed":
        out.append("")
        out.append(" " + st.R + st.err + " " + (s["reason"] or "the build failed") + st.Z)
        for e in s["errors"][-3:]:
            out.append("   " + e[:w - 4])
    if s["errors"] and s["state"] != "failed":
        out.append("")
        out.append(" " + st.R + st.err + " Terraform reported an error, so the range may be incomplete:" + st.Z)
        for e in s["errors"][-2:]:
            out.append("   " + e[:w - 4])
    if s["warns"]:
        out.append("")
        for e in s["warns"][-3:]:
            out.append(" " + st.Y + st.warn + st.Z + " " + e[:w - 4])
    if s["state"] == "ok" and s["summary"]:
        out.append("")
        out.extend(" " + x for x in s["summary"])
    elif s["last"]:
        out.append("")
        out.append(" " + st.D + "Latest from the log" + st.Z)
        for x in s["last"][-5:]:
            out.append("   " + st.D + x[:w - 4] + st.Z)
    out.append("")
    out.append(st.D + " Log: " + s["log"].replace(os.path.expanduser("~"), "~") + st.Z)
    if watching and s["state"] == "running":
        out.append(st.D + " q or Ctrl-C leaves this view. The build carries on; look again with scripts/range-status.sh" + st.Z)
    return "\n".join(out)


def watch(path, after, interval=1.0):
    import select
    tty = sys.stdin.isatty() and sys.stdout.isatty()
    old = None
    if tty:
        import termios
        import tty as ttym
        fd = sys.stdin.fileno()
        old = termios.tcgetattr(fd)
        ttym.setcbreak(fd)
        sys.stdout.write("\033[?1049h\033[?25l")
    s = None
    try:
        while True:
            s = status(path, after)
            cols = 80
            try:
                cols = os.get_terminal_size().columns
            except OSError:
                pass
            text = render(s, cols - 2, watching=True)
            if tty:
                sys.stdout.write("\033[H" + text.replace("\n", "\033[K\n") + "\033[K\033[J")
            else:
                sys.stdout.write(text + "\n\n")
            sys.stdout.flush()
            if s["state"] in ("ok", "failed", "stopped"):
                break
            if tty:
                r, _, _ = select.select([sys.stdin], [], [], interval)
                if r and sys.stdin.read(1) in ("q", "Q"):
                    raise KeyboardInterrupt
            else:
                time.sleep(max(interval, 10))
    except KeyboardInterrupt:
        if tty:
            sys.stdout.write("\033[?25h\033[?1049l")
            termios.tcsetattr(sys.stdin.fileno(), termios.TCSADRAIN, old)
            tty = False
        if s:
            print(render(s, 78))
        print("\nLeft the progress view. The build carries on; look again with scripts/range-status.sh --watch")
        return 130
    finally:
        if tty:
            sys.stdout.write("\033[?25h\033[?1049l")
            sys.stdout.flush()
            termios.tcsetattr(sys.stdin.fileno(), termios.TCSADRAIN, old)
    cols = 80
    try:
        cols = os.get_terminal_size().columns
    except OSError:
        pass
    print(render(s, cols - 2))
    return {"ok": 0, "failed": 1, "stopped": 5}.get(s["state"], 3)


# ---------------------------------------------------------------- browser view

SERVE_FIRST_VISIT = 300   # no page within this long: stop
SERVE_IDLE = 120          # no poll from the page within this long: it was closed
SERVE_AFTER_END = 900     # keep the page answering this long after the build ends
SERVE_MAX = 5 * 3600
SERVE_NO_START = 180      # no build log within this long: say so


def serve(path, after, url_file=None, no_open=True):
    """A page on 127.0.0.1 that follows the build, behind a random token (same rules as range-web.py)."""
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
    token = secrets.token_hex(16)
    page = os.path.join(os.path.dirname(os.path.abspath(__file__)), "range-progress.html")
    st = {"last": None, "started": time.time(), "ended": None}

    class H(BaseHTTPRequestHandler):
        server_version = "range-progress"

        def log_message(self, *a):
            pass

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

        def _host_ok(self):
            port = self.server.server_address[1]
            return self.headers.get("Host", "") in ("127.0.0.1:%d" % port, "localhost:%d" % port)

        def do_GET(self):
            p = self.path.split("?")[0]
            if not self._host_ok():
                return self._send(403, b"forbidden", "text/plain")
            if p == "/":
                if ("t=" + token) not in self.path:
                    return self._send(403, b"forbidden", "text/plain")
                return self._send(200, open(page, "rb").read(), "text/html")
            if not secrets.compare_digest(self.headers.get("X-Token", ""), token):
                return self._send(403, {"error": "forbidden"})
            if p == "/api/status":
                st["last"] = time.time()
                s = status(path, after)
                if s["state"] == "waiting" and time.time() - st["started"] > SERVE_NO_START:
                    s["state"] = "nostart"
                if s["state"] in ("ok", "failed", "stopped") and not st["ended"]:
                    st["ended"] = time.time()
                return self._send(200, s)
            return self._send(404, {"error": "not found"})

    srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
    url = "http://127.0.0.1:%d/?t=%s" % (srv.server_address[1], token)
    if url_file:
        tmp = url_file + ".tmp"
        with open(tmp, "w") as f:
            f.write(url)
        os.chmod(tmp, 0o600)
        os.replace(tmp, url_file)
    else:
        sys.stderr.write("Build progress: %s\n" % url)

    def watchdog():
        while True:
            time.sleep(5)
            now = time.time()
            if now - st["started"] > SERVE_MAX:
                break
            if st["last"] is None and now - st["started"] > SERVE_FIRST_VISIT:
                break
            if st["last"] is not None and now - st["last"] > SERVE_IDLE:
                break
            if st["ended"] and now - st["ended"] > SERVE_AFTER_END:
                break
        srv.shutdown()

    threading.Thread(target=watchdog, daemon=True).start()
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    srv.server_close()
    return 0


def main():
    ap = argparse.ArgumentParser(description="Where the range build is: phase, percent, time left.")
    ap.add_argument("--log", help="a build log (default: the newest range-up log)")
    ap.add_argument("--watch", action="store_true", help="keep the view up until the build ends")
    ap.add_argument("--json", action="store_true", help="print the status as JSON")
    ap.add_argument("--serve", action="store_true", help=argparse.SUPPRESS)
    ap.add_argument("--after", type=float, help=argparse.SUPPRESS)   # follow the first build started after this time
    ap.add_argument("--url-file", help=argparse.SUPPRESS)
    a = ap.parse_args()
    if a.serve:
        return serve(a.log, a.after, a.url_file)
    if a.watch:
        return watch(a.log, a.after)
    s = status(a.log, a.after)
    if a.json:
        print(json.dumps(s, indent=1))
    else:
        cols = 80
        try:
            cols = os.get_terminal_size().columns
        except OSError:
            pass
        print(render(s, cols - 2))
    return {"ok": 0, "failed": 1, "running": 3, "none": 4, "waiting": 4, "stopped": 5}.get(s["state"], 3)


if __name__ == "__main__":
    sys.exit(main())
