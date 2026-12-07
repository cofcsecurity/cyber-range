#!/usr/bin/env python3
"""WHITE TEAM coach view, interactive sites (ENABLE_COACH_INTERACTIVE, docs/coach-view.md): one loopback port per web or mail
box (127.0.0.1:8100 and up) that forwards to that box's site, behind HTTP Basic with the coach login of the box's own team.
A coach reaches it through the same SSH tunnel as the coach page. Method and path of every request go to the audit log (never a
body: a webmail login would be in it). Not for Red, Blue or the public page."""
import base64, hashlib, http.client, http.server, json, os, re, socketserver, sys, threading, time
from werkzeug.security import check_password_hash

COACH_DIR = os.environ.get("COACH_DIR", "/var/lib/overview-coach")
BOXES_FILE = os.environ.get("OVERVIEW_BOXES", "/etc/overview/boxes.tsv")
USERS = os.environ.get("COACH_USERS", "/etc/overview/coach.json")
BASE = 8100
HOP = {"connection", "keep-alive", "proxy-authenticate", "proxy-authorization", "te", "trailers", "transfer-encoding", "upgrade", "authorization", "host"}
_ok = {}


def sites():
    """[(box id, team, ip, port)] for the Blue boxes that have a site, in a stable order."""
    out = []
    try: lines = open(BOXES_FILE).read().splitlines()
    except OSError: return out
    for l in lines:
        f = [x.strip() for x in l.split("|")] + ["-"] * 9
        if l.lstrip().startswith("#") or f[3] != "blue" or not f[7].startswith("/") or f[2] in ("", "-"): continue
        ports = [int(p.split(":")[0]) for p in f[6].split(",") if p.split(":")[0].strip().isdigit()]
        out.append((f[0], f[8] if f[8] not in ("", "-") else "1", f[2], next((p for p in ports if p in (80, 8000, 8080)), 80)))
    return sorted(out, key=lambda x: (x[1], x[0]))


def audit(coach, team, event, **kw):
    try:
        with open(os.path.join(COACH_DIR, "audit.jsonl"), "a") as f: f.write(json.dumps({"ts": int(time.time()), "coach": coach, "team": team, "event": event, **kw}) + "\n")
    except OSError: pass


def make_handler(box, team, ip, port, local):
    class H(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.0"

        def who(self):
            a = self.headers.get("Authorization", "")
            if not a.lower().startswith("basic "): return None
            try: user, _, pw = base64.b64decode(a[6:]).decode().partition(":")
            except Exception: return None
            u = json.load(open(USERS)) if os.path.exists(USERS) else {}
            rec = u.get(user)
            if not rec or str(rec.get("team")) != team: return None
            key = hashlib.sha256((user + "\0" + rec.get("hash", "") + "\0" + pw).encode()).hexdigest()
            if _ok.get(key, 0) > time.time() or check_password_hash(rec.get("hash", ""), pw):
                _ok[key] = time.time() + 600
                return user
            return None

        def handle_any(self):
            user = self.who()
            if not user:
                self.send_response(401); self.send_header("WWW-Authenticate", 'Basic realm="Coach view, %s"' % box); self.send_header("Content-Length", "0"); self.end_headers(); return
            n = int(self.headers.get("Content-Length") or 0)
            body = self.rfile.read(n) if n else None
            hdr = {k: v for k, v in self.headers.items() if k.lower() not in HOP}
            hdr["Host"] = ip
            audit(user, team, "site", box=box, method=self.command, path=self.path.split("?")[0][:200])
            try:
                c = http.client.HTTPConnection(ip, port, timeout=20)
                c.request(self.command, self.path, body=body, headers=hdr)
                r = c.getresponse(); data = r.read()
            except Exception as e:
                self.send_response(502); self.send_header("Content-Type", "text/plain"); self.end_headers(); self.wfile.write(("the %s box did not answer: %s" % (box, e)).encode()); return
            self.send_response(r.status)
            for k, v in r.getheaders():
                kl = k.lower()
                if kl in HOP or kl == "content-length": continue
                if kl == "location": v = re.sub(r"^https?://%s(:\d+)?" % re.escape(ip), "http://localhost:%d" % local, v)
                self.send_header(k, v)
            self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)

        do_GET = do_POST = do_PUT = do_DELETE = do_HEAD = do_OPTIONS = handle_any
        def log_message(self, *a): pass
    return H


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


def main():
    mapping = {}
    for i, (box, team, ip, port) in enumerate(sites()):
        local = BASE + i
        srv = Server(("127.0.0.1", local), make_handler(box, team, ip, port, local))
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        mapping[box] = local
    os.makedirs(COACH_DIR, exist_ok=True)
    tmp = os.path.join(COACH_DIR, "sites.json.tmp")
    open(tmp, "w").write(json.dumps(mapping)); os.replace(tmp, os.path.join(COACH_DIR, "sites.json"))
    print("coach sites:", mapping, flush=True)
    while True: time.sleep(3600)


if __name__ == "__main__":
    main()
