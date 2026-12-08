#!/usr/bin/env python3
"""WHITE TEAM coach view: the Apache Guacamole login file for shadowing Windows players from the browser (docs/coach-view.md).
Guacamole runs on the scoring box (docker, loopback only). Each coach login gets one entry per Windows box of its own team and no
others: an RDP session as that box's own `wt-coach` (watch) or `wt-coach-ctl` (control) account, which opens `mstsc /shadow` on the player's session at
logon, so the player is asked for consent first. A "view" entry is read-only on top of that. Rewritten in place (Guacamole watches the file)."""
import base64, json, os, re
from xml.sax.saxutils import quoteattr

DIR = os.environ.get("COACH_DIR", "/var/lib/overview-coach")
USERS = os.environ.get("COACH_USERS", "/etc/overview/coach.json")
BOXES_FILE = os.environ.get("OVERVIEW_BOXES", "/etc/overview/boxes.tsv")
OUT = os.environ.get("GUAC_MAPPING", os.path.join(DIR, "guac", "user-mapping.xml"))


def is_dc(box):
    return re.match(r"dc($|[-._])", box) is not None


def windows_boxes():
    """{team: [(box id, label, ip)]} for the Blue Windows boxes"""
    out = {}
    try: lines = open(BOXES_FILE).read().splitlines()
    except OSError: return out
    for l in lines:
        f = [x.strip() for x in l.split("|")] + ["-"] * 9
        if not l.strip() or l.lstrip().startswith("#") or f[3] != "blue" or f[4] != "windows": continue
        if is_dc(f[0]): continue      # never a domain controller: no shadowing there, and no coach accounts (they would be domain accounts)
        out.setdefault(f[8] if f[8] not in ("", "-") else "1", []).append((f[0], f[1], f[2]))
    return out


def client_id(name):
    """The id Guacamole gives a file-auth connection in its URL: base64 of name, type c, data source default"""
    return base64.b64encode(("%s\0c\0default" % name).encode()).decode().rstrip("=")


def entry(name, ip, pw, mode):
    p = {"hostname": ip, "port": "3389", "username": "wt-coach" if mode == "view" else "wt-coach-ctl", "password": pw, "security": "any", "ignore-cert": "true",
         "resize-method": "display-update", "enable-wallpaper": "false"}
    if mode == "view": p["read-only"] = "true"
    return "  <connection name=%s>\n    <protocol>rdp</protocol>\n%s  </connection>\n" % (
        quoteattr(name), "".join("    <param name=%s>%s</param>\n" % (quoteattr(k), v.replace("&", "&amp;").replace("<", "&lt;")) for k, v in p.items()))


def build():
    try: users = json.load(open(USERS))
    except (OSError, ValueError): return None
    wins = windows_boxes()
    xml = "<user-mapping>\n"
    for name, u in users.items():
        h = u.get("sha256", "")
        if not re.fullmatch(r"[0-9a-f]{64}", h): continue
        xml += "<authorize username=%s password=%s encoding=\"sha256\">\n" % (quoteattr(name), quoteattr(h))
        for box, label, ip in wins.get(str(u.get("team", "1")), []):
            try: pw = open(os.path.join(DIR, "winpw", box)).read().strip()
            except OSError: continue
            for mode in ("view", "control"):
                xml += entry("%s (%s)" % (label, mode), ip, pw, mode)
        xml += "</authorize>\n"
    return xml + "</user-mapping>\n"


def write():
    xml = build()
    if xml is None: return False
    os.makedirs(os.path.dirname(OUT), mode=0o755, exist_ok=True)
    try:
        if open(OUT).read() == xml: return True
    except OSError: pass
    with open(OUT, "w") as fh: fh.write(xml)        # in place: the container bind-mounts this one file
    os.chmod(OUT, 0o644)
    return True


if __name__ == "__main__":
    print("written" if write() else "no coach logins")
