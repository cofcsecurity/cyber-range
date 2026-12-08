#!/usr/bin/env python3
"""Spectator overview: the collector. Runs on the scoring box (as root, as a systemd service) and
writes /var/lib/overview/state.json for the read-only web app (app.py) to serve.

Where the data comes from (nothing here touches a box through a door a player could use):
  * the scoring engine's public JSON on localhost (scores, rounds, per-service pass/fail);
  * TCP probes from this box to each box's well-known ports (up/down and latency);
  * ONE AWS SSM Run Command to every range instance every TELEMETRY_SEC: load, memory, who is
    logged in, established connections, network byte counters (and the VPN peers on the bastion);
    https://docs.aws.amazon.com/systems-manager/latest/userguide/run-command.html
  * sanitised snapshots of what the web pages look like (no scripts, no forms, assets inlined),
    so spectators see the real site without a live path to the vulnerable app.
The web app never talks to the range: it only reads the files this process writes.
"""
import base64, json, os, re, socket, ssl, sys, time, urllib.request
from html.parser import HTMLParser

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import feed, health, picture, spoilers  # noqa: E402  (siblings: the shared feed, health, pictures, spoiler control)

DATA = os.environ.get("OVERVIEW_DIR", "/var/lib/overview")
TELEMETRY_SEC = int(os.environ.get("TELEMETRY_SEC", "60"))
# Spectators see the range this many seconds late (a delayed broadcast), so nobody on Red or Blue can use the
# page as a live look at the other side. 0 = live (testing only).
DELAY_SEC = int(os.environ.get("SPECTATOR_DELAY_SEC", "300"))
# the coach view (docs/coach-view.md) has its own delay: COACH_DELAY_SEC (0 = live, read-only); ENABLE_COACH=1 writes coach.json
COACH_ON = os.environ.get("ENABLE_COACH") == "1"
COACH_DELAY_SEC = int(os.environ.get("COACH_DELAY_SEC", "300"))
KEEP_DELAY = max(DELAY_SEC, COACH_DELAY_SEC if COACH_ON else 0)
CYCLE_SEC = int(os.environ.get("CYCLE_SEC", "10"))
# motion off (no animation, no tape, fewer updates) as the default for every visitor; each can still turn it on
MOTION_DEFAULT = "off" if os.environ.get("SPECTATOR_MOTION", "1") == "0" else "on"
REGION = os.environ.get("AWS_REGION", "us-east-1")
SCORING = os.environ.get("SCORING_URL", "https://localhost")
# The traffic view (traffic.py, docs/spectator.md "Traffic"): off unless the build made a flow log group for it.
TRAFFIC_GROUP = os.environ.get("TRAFFIC_LOG_GROUP", "")
TRAFFIC_SEC = int(os.environ.get("TRAFFIC_SEC", "60"))            # read the flow logs at most this often
TRAFFIC_WINDOW_SEC = int(os.environ.get("TRAFFIC_WINDOW_SEC", "120"))
# flow logs reach CloudWatch a few minutes after the fact, so the window ends at least this long ago, and
# never less than the spectator delay
TRAFFIC_LAG_SEC = int(os.environ.get("TRAFFIC_LAG_SEC", "420"))
# The organizers' live view and health page (stage 7): written here only when the directory exists, and only the
# organizer app's user can read it (deploy.sh makes it 750 root:overview-org). Never read by the public app.
ORG_DIR = os.environ.get("OVERVIEW_ORG_DIR", "/var/lib/overview-org")
COACH_FEED = os.environ.get("OVERVIEW_COACH_FEED", "/var/lib/overview-coachfeed")   # the delayed coach picture (root:overview-coach 750)

# The boxes come from the setup: /etc/overview/boxes.tsv (deploy.sh copies setups/<setup>/overview-boxes.tsv),
# one line per box:  id|label|ip|zone|os|kind|port:name,port:name|snapshot path
#   zone: edge, white, red or blue; ip "-" = find it by the instance's Name tag (the jump box is DHCP)
#   kind: server, pc or gateway; snapshot path: a page to show spectators ("-" for none)
BOXES_FILE = os.environ.get("OVERVIEW_BOXES", "/etc/overview/boxes.tsv")
TITLE = os.environ.get("OVERVIEW_TITLE", "Range overview")
DEFAULT_BOXES = """bastion|Jump box + VPN|-|edge|linux|gateway|22:ssh|-
scoring|Scoring + help desk|10.0.20.10|white|linux|server|443:scoreboard,8080:help desk|-"""


TEAM_OF = {}   # box id -> Blue team number, for boxes with a team (several Blue teams); empty with one team
TEAMS_FILE = os.environ.get("OVERVIEW_TEAMS", "/etc/overview/teams.json")


def load_teams():
    """[{team, name, people, network, boxes, level}] written by scoring/deploy.sh; empty = one Blue team, as always."""
    try: return json.load(open(TEAMS_FILE))
    except (OSError, ValueError): return []


def load_boxes():
    try: text = open(BOXES_FILE).read()
    except OSError: text = DEFAULT_BOXES
    boxes, snaps = [], {}
    TEAM_OF.clear()
    for line in text.splitlines():
        if not line.strip() or line.lstrip().startswith("#"): continue
        f = [x.strip() for x in line.split("|")] + ["-"] * 8
        bid, label, ip, zone, osn, kind, ports, snap = f[:8]
        team = f[8] if f[8] not in ("", "-") else ""   # optional 9th field: the Blue team the box belongs to (docs/multi-team.md)
        if not re.fullmatch(r"[a-z0-9][a-z0-9_-]{0,23}", bid): continue
        pl = []
        for pn in ports.split(","):
            if ":" in pn:
                po, nm = pn.split(":", 1)
                if po.strip().isdigit(): pl.append((int(po), nm.strip()[:16]))
        ip = None if ip in ("", "-") else ip
        if team: TEAM_OF[bid] = team
        boxes.append((bid, label[:40], ip, zone if zone in ("edge", "white", "red", "blue") else "blue", osn, kind, pl))
        if snap not in ("", "-") and ip and snap.startswith("/"):
            port = next((po for po, nm in pl if po in (80, 8000, 8080)), 80)
            snaps[bid] = (bid, ip, port, snap)
    return boxes, snaps


BOXES, SNAPS = load_boxes()
RED_BOXES = {b[0] for b in BOXES if b[3] == "red"}

LINUX = r'''# Range spectator overview (white team, read-only, out of scope): load, logins and connection summary only
printf '%s' "RANGE SPECTATOR OVERVIEW - white team, read-only, OUT OF SCOPE for Red and Blue.
Every ~1 min the scoring box asks this machine, over AWS SSM, for its load, who is logged in, a summary of its
network connections and byte counters. Short-lived commands (who, ss, awk, query user, Get-NetTCPConnection) run as
root/SYSTEM for a second. It changes nothing and is NOT an attack. Do not stop or block it; do not attack it.
If the box or its services go down, the spectators simply see that. Details: docs/spectator.md
" > /etc/range-overview-notice.txt 2>/dev/null
echo "host=$(hostname)"; echo "load=$(cut -d' ' -f1 /proc/loadavg)"; echo "up=$(cut -d. -f1 /proc/uptime)"
awk '/MemTotal/{t=$2}/MemAvailable/{a=$2}END{printf "mem=%d\n",(t-a)*100/t}' /proc/meminfo
awk 'NR>2 && $1!~/^lo:/{gsub(":"," ");rx+=$2;tx+=$10}END{print "rx="rx+0; print "tx="tx+0}' /proc/net/dev
who 2>/dev/null | awk '{print "who="$1","$2","$NF}'
ss -Htn state established 2>/dev/null | awk '{print "conn="$3","$4}' | head -120
echo "failed=$(systemctl --failed --no-legend 2>/dev/null | wc -l)"
command -v wg >/dev/null 2>&1 && wg show wg0 dump 2>/dev/null | tail -n +2 | awk '{print "wg="$4","$5","$6","$7}'
true
'''
WINDOWS = r'''# Range spectator overview (white team, read-only, out of scope): load, logins and connection summary only
Set-Content -Path C:\ProgramData\range-overview-notice.txt -Value @"
RANGE SPECTATOR OVERVIEW - white team, read-only, OUT OF SCOPE for Red and Blue.
Every ~1 min the scoring box asks this machine, over AWS SSM, for its load, who is logged in, a summary of its
network connections and byte counters. Short-lived commands (who, ss, awk, query user, Get-NetTCPConnection) run as
root/SYSTEM for a second. It changes nothing and is NOT an attack. Do not stop or block it; do not attack it.
If the box or its services go down, the spectators simply see that. Details: docs/spectator.md
"@ -ErrorAction SilentlyContinue
"host=$env:COMPUTERNAME"
"load=" + [int](Get-CimInstance Win32_Processor | Measure-Object LoadPercentage -Average).Average
$o = Get-CimInstance Win32_OperatingSystem
"up=" + [int]((Get-Date) - $o.LastBootUpTime).TotalSeconds
"mem=" + [int](100 - 100 * $o.FreePhysicalMemory / $o.TotalVisibleMemorySize)
$s = Get-NetAdapterStatistics -ErrorAction SilentlyContinue
"rx=" + [int64](($s | Measure-Object ReceivedBytes -Sum).Sum)
"tx=" + [int64](($s | Measure-Object SentBytes -Sum).Sum)
query user 2>$null | Select-Object -Skip 1 | ForEach-Object { $p = ($_.Trim('> ') -split '\s{2,}'); "who=" + $p[0] + "," + $p[1] + ",console" }
Get-NetTCPConnection -State Established -ErrorAction SilentlyContinue | Select-Object -First 120 | ForEach-Object { "conn=" + $_.LocalAddress + ":" + $_.LocalPort + "," + $_.RemoteAddress + ":" + $_.RemotePort }
'''

_ctx = ssl.create_default_context(); _ctx.check_hostname = False; _ctx.verify_mode = ssl.CERT_NONE


def http(url, timeout=6, limit=600_000):
    r = urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "range-overview"}), timeout=timeout, context=_ctx)
    return r.read(limit), r.headers.get("Content-Type", "")


def jget(path, errors=None):
    try:
        return json.loads(http(SCORING + path)[0])
    except Exception as e:
        if errors is not None: errors.append("%s: %s" % (path, e))
        return None


def write_private(name, obj, d=None):
    """A file in ORG_DIR (or another private directory) that only that directory's group can read."""
    d = d or ORG_DIR
    tmp = os.path.join(d, name + ".tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o640)
    with os.fdopen(fd, "w") as f: f.write(json.dumps(obj))
    try: os.chown(tmp, -1, os.stat(d).st_gid)
    except OSError: pass
    os.replace(tmp, os.path.join(d, name))


def probe(ip, port, t=1.5):
    t0 = time.time()
    try:
        with socket.create_connection((ip, port), timeout=t):
            return True, int((time.time() - t0) * 1000)
    except OSError:
        return False, None


# ---- snapshots: what the page looks like, as inert HTML ------------------------------------
class Clean(HTMLParser):
    """Drops scripts, forms' actions, event handlers and iframes; inlines same-host CSS and images."""
    def __init__(self, base):
        super().__init__(convert_charrefs=False); self.base = base; self.out = []; self.skip = 0
    def _abs(self, u):
        if u.startswith("data:"): return u
        if u.startswith("//"): return "http:" + u
        if u.startswith("http"): return u
        if u.startswith("/"): return re.match(r"https?://[^/]+", self.base).group(0) + u
        return self.base.rsplit("/", 1)[0] + "/" + u
    def _inline(self, u):
        try:
            u = self._abs(u)
            if not u.startswith(re.match(r"https?://[^/]+", self.base).group(0)): return None, None
            body, ct = http(u, 4, 400_000)
            return body, ct.split(";")[0]
        except Exception:
            return None, None
    def handle_starttag(self, tag, attrs, selfclose=False):
        a = dict(attrs)
        if tag in ("script", "iframe", "object", "embed", "noscript"): self.skip += 1; return
        if self.skip: return
        if tag == "link" and "stylesheet" in (a.get("rel") or "") and a.get("href"):
            body, _ = self._inline(a["href"])
            # "</" inside the CSS would close the <style> and let markup through: escape it
            if body: self.out.append("<style>%s</style>" % re.sub(r"url\(([^)]+)\)", lambda m: self._css_url(m), body.decode("utf8", "ignore")).replace("</", "<\\/")); return
        if tag == "img" and a.get("src"):
            body, ct = self._inline(a["src"])
            if body and ct.startswith("image/"): a["src"] = "data:%s;base64,%s" % (ct, base64.b64encode(body).decode())
            else: a.pop("src", None)
        keep = []
        for k, v in a.items():
            if k.startswith("on") or k in ("action", "formaction") or (k == "href" and (v or "").lower().startswith("javascript")): continue
            if k == "href": v = "#"
            keep.append(' %s="%s"' % (k, (v or "").replace('"', "&quot;")))
        self.out.append("<%s%s%s>" % (tag, "".join(keep), " /" if selfclose else ""))
    def _css_url(self, m):
        u = m.group(1).strip("'\" ")
        if u.startswith("data:"): return m.group(0)
        body, ct = self._inline(u)
        return "url(data:%s;base64,%s)" % (ct, base64.b64encode(body).decode()) if body else "none"
    def handle_startendtag(self, tag, attrs): self.handle_starttag(tag, attrs, True)
    def handle_endtag(self, tag):
        if tag in ("script", "iframe", "object", "embed", "noscript"): self.skip = max(0, self.skip - 1); return
        if not self.skip: self.out.append("</%s>" % tag)
    def handle_data(self, d):
        if not self.skip: self.out.append(d)
    def handle_entityref(self, n):
        if not self.skip: self.out.append("&%s;" % n)
    def handle_charref(self, n):
        if not self.skip: self.out.append("&#%s;" % n)


def snapshot(name, ip, port, path):
    """Fetch the page once, strip it, and keep only a still picture of it. -> (ts, None) or (None, reason)."""
    url = "http://%s:%d%s" % (ip, port, path)
    try:
        body, _ = http(url, 6, 800_000)
    except Exception:
        return None, "the page did not answer"
    c = Clean(url); c.feed(body.decode("utf8", "ignore"))
    html = "<!doctype html><meta charset=utf-8><style>body{margin:8px;background:#fff}</style>" + spoilers.load().text("".join(c.out))
    ts = int(time.time())
    # one file per picture, so the page can show the one that matches the DELAYED state (a live
    # picture would let a player watch the other side's site in real time)
    why = picture.render(html, os.path.join(DATA, "snap-%s-%d.png" % (name, ts)))
    for f in os.listdir(DATA):   # keep the delay plus some slack; old HTML snapshots from earlier builds go too
        m = re.fullmatch(r"snap-[a-z0-9_-]+-(\d+)\.(png|html)", f)
        if m and (m.group(2) == "html" or int(m.group(1)) < ts - KEEP_DELAY - 600): os.remove(os.path.join(DATA, f))
    return (None, why) if why else (ts, None)


# ---- AWS SSM telemetry --------------------------------------------------------------------
def telemetry(ssm, ec2, cache):
    """-> {private_ip: parsed dict} for every running instance that answers SSM."""
    insts = {}
    for r in ec2.describe_instances(Filters=[{"Name": "instance-state-name", "Values": ["running"]}, {"Name": "tag:Project", "Values": ["cyber-range"]}])["Reservations"]:
        for i in r["Instances"]:
            insts[i["InstanceId"]] = (i.get("PrivateIpAddress"), "windows" if i.get("Platform") == "windows" else "linux")
            if {t["Key"]: t["Value"] for t in i.get("Tags", [])}.get("Name", "").lower() == "bastion":
                cache["bastion_ip"] = i.get("PrivateIpAddress")
    cache["ips"] = {iid: v[0] for iid, v in insts.items()}
    # one instance SSM does not know (Kali has no agent) would make SSM reject the whole batch
    online = set()
    for page in ssm.get_paginator("describe_instance_information").paginate(Filters=[{"Key": "PingStatus", "Values": ["Online"]}]):
        online |= {i["InstanceId"] for i in page["InstanceInformationList"]}
    insts = {i: v for i, v in insts.items() if i in online}
    out = {}
    sent = []
    for osn, doc, script in (("linux", "AWS-RunShellScript", LINUX), ("windows", "AWS-RunPowerShellScript", WINDOWS)):
        ids = [i for i, v in insts.items() if v[1] == osn]
        if ids:
            try:
                cid = ssm.send_command(InstanceIds=ids, DocumentName=doc, Parameters={"commands": [script]}, TimeoutSeconds=30)["Command"]["CommandId"]
                sent.append((cid, ids))
            except Exception as e:
                print("ssm send failed:", e, file=sys.stderr)
    deadline = time.time() + 40
    pending = [(cid, i) for cid, ids in sent for i in ids]
    while pending and time.time() < deadline:
        time.sleep(3); still = []
        for cid, iid in pending:
            try:
                r = ssm.get_command_invocation(CommandId=cid, InstanceId=iid)
            except Exception:
                still.append((cid, iid)); continue
            if r["Status"] in ("Pending", "InProgress", "Delayed"): still.append((cid, iid)); continue
            if r["Status"] == "Success": out[insts[iid][0]] = parse(r.get("StandardOutputContent", ""))
        pending = still
    return out


def parse(text):
    d = {"who": [], "conn": [], "wg": []}
    for line in text.splitlines():
        k, _, v = line.strip().partition("=")
        if k in ("who", "conn", "wg"): d[k].append(v)
        elif k: d[k] = v
    return d


# ---- compose ------------------------------------------------------------------------------


def vpn_name(ip):
    """Tunnel address -> the config's name (provision/vpn.sh pools: team 1 blue .0.2-62, red .0.65-126, gold .0.129-190, coach .0.193-252;
    Blue team k >= 2 has the (k-2)th /26 of 10.208.0.0/12, config t<k>blue<n>)."""
    try: a, b, c, d = (int(x) for x in ip.split("."))
    except ValueError: return None
    if a != 10: return None
    if b == 200 and c == 0:
        return ("blue%d" % (d - 1) if d < 64 else "red%d" % (d - 64) if d < 128 else "gold%d" % (d - 128) if d < 192 else "coach%d" % (d - 192))
    if 208 <= b < 224:
        off = (b - 208) * 65536 + c * 256 + d
        return "t%dblue%d" % (off // 64 + 2, off % 64 - 1)
    return None


# the organizers sign in with the instance's own default login (their key pair) or the gold account; players never get these
GOLD_USERS = {"ubuntu", "ec2-user", "admin", "ssm-user"}


def role_of(user, tty, frm, box):
    u = user.lower(); v = vpn_name(frm) or ""
    if u.startswith("gold") or v.startswith("gold") or v.startswith("coach") or u in GOLD_USERS: return "gold"
    if u in ("redplayer", "kali") or u.startswith("red") or v.startswith("red") or box in RED_BOXES: return "red"
    return "blue"


def where_from(frm, bastion_ip):
    """What a spectator may see about where a login came from. Range addresses are shown; a player's own
    public address never is (it is their home or venue network)."""
    if not frm or frm in ("console", ":0") or frm.startswith(":") or frm.startswith("tty"): return "console", ""
    if frm == bastion_ip: return "via jump box", frm
    v = vpn_name(frm)
    if v: return "VPN " + v, frm
    if re.fullmatch(r"10\.\d+\.\d+\.\d+", frm): return frm, frm
    return "outside", ""


def peers(wg):
    """VPN peers on the bastion: role by address pool (provision/vpn.sh), online if a handshake in 3 min."""
    out = {"blue": [0, 0], "red": [0, 0], "gold": [0, 0]}   # [configs, online]
    now = time.time()
    for line in wg:
        try:
            ips, hs, _, _ = line.split(","); tip = ips.split("/")[0]; last = int(tip.split(".")[-1])
            third = int(tip.split(".")[2]); role = "blue" if third >= 2 or last < 64 else "red" if last < 128 else "gold"
            out[role][0] += 1
            on = bool(int(hs)) and now - int(hs) < 180
            if on:
                out[role][1] += 1
                out.setdefault("online", []).append({"name": vpn_name(tip), "ip": tip, "role": role})
        except ValueError:
            pass
    return out


def team_rows(teams, svc_rows):
    """Per Blue team: its network and difficulty, and how many of its scored services pass right now (None with one team)."""
    out = []
    for tm in teams:
        mine = [s for s in svc_rows if s.get("team") == tm.get("name")]
        out.append(dict(tm, services=len(mine), passing=sum(1 for s in mine if s.get("passing"))))
    return out


def main():
    import boto3
    os.makedirs(DATA, exist_ok=True)
    ssm, ec2 = boto3.client("ssm", region_name=REGION), boto3.client("ec2", region_name=REGION)
    tele, last_tele, last_snap = {}, 0, 0
    logs, traffic, last_traffic, traffic_err = None, None, 0, False
    if TRAFFIC_GROUP:
        import traffic as tr
        logs = boto3.client("logs", region_name=REGION)
    prev, prev_net, events, cache = {}, {}, [], {"ips": {}, "round": None}
    snaps, snap_why, history = {}, {}, []
    hl = health.Health()
    while True:
        t0 = time.time()
        if t0 - last_tele >= TELEMETRY_SEC:
            try: tele = telemetry(ssm, ec2, cache); hl.ok("telemetry")
            except Exception as e: print("telemetry failed:", e, file=sys.stderr); hl.fail("telemetry", e)
            last_tele = time.time()
        if t0 - last_snap >= 30:
            for n, (_, ip, port, path) in SNAPS.items():
                if n in spoilers.load().nosnap:
                    snaps.pop(n, None); snap_why[n] = "the organizers do not show this page"; continue
                ts, why = snapshot(n, ip, port, path)
                if ts: snaps[n] = ts; snap_why.pop(n, None); hl.ok("pictures")
                else: snap_why[n] = why; hl.fail("pictures", "%s: %s" % (n, why))
            last_snap = time.time()
        bastion_ip = cache.get("bastion_ip")   # its address is DHCP: found by its Name tag
        if logs and t0 - last_traffic >= TRAFFIC_SEC:
            end = int(t0 - max(DELAY_SEC, TRAFFIC_LAG_SEC)); start = end - TRAFFIC_WINDOW_SEC
            try: traffic = tr.summarize(tr.fetch(logs, TRAFFIC_GROUP, start, end), BOXES, bastion_ip, start, end, t0); traffic_err = False; hl.ok("traffic")
            except Exception as e: print("traffic failed:", e, file=sys.stderr); traffic_err = True; hl.fail("traffic", e)
            last_traffic = time.time()
        nodes, ip2id = [], {}
        for bid, label, ip, zone, osn, kind, ports in BOXES:
            ip = ip or bastion_ip or ""
            if ip: ip2id[ip] = bid
        for bid, label, ip, zone, osn, kind, ports in BOXES:
            ip = ip or bastion_ip or ""
            t = tele.get(ip, {})
            svcs = []
            for port, sname in ports:
                up, ms = probe(ip, port) if ip else (False, None)
                svcs.append({"port": port, "name": sname, "up": up, "ms": ms})
            up = any(s["up"] for s in svcs) or bool(t)
            now = time.time(); rate = {}
            if t.get("rx") and t.get("tx"):
                p = prev_net.get(bid)
                if p and now > p[0]: rate = {"rx": max(0, (int(t["rx"]) - p[1]) / (now - p[0])), "tx": max(0, (int(t["tx"]) - p[2]) / (now - p[0]))}
                prev_net[bid] = (now, int(t["rx"]), int(t["tx"]))
            people, seen = [], set()
            for w in t.get("who", []):
                u, tty, frm = (w.split(",") + ["", "", ""])[:3]
                if (u, frm) in seen or not u: continue
                frm = frm.strip("()"); seen.add((u, frm)); via, fip = where_from(frm, bastion_ip)
                people.append({"user": u, "from": via, "ip": fip, "role": role_of(u, tty, frm, bid)})
            if not t and bastion_ip and zone in ("red", "blue"):
                # no agent on this box (Kali has none by design): count the jump box's open SSH/RDP
                # connections to it, so a Red player on Kali still shows up as Red presence
                n_in = sum(1 for c in tele.get(bastion_ip, {}).get("conn", [])
                           if c.split(",")[-1] in ("%s:22" % ip, "%s:3389" % ip))
                for k in range(n_in):
                    people.append({"user": "session %d" % (k + 1), "from": "via jump box", "ip": bastion_ip,
                                   "role": "red" if zone == "red" else "blue"})
            conns = {}
            for c in t.get("conn", []):
                try:
                    loc, peer = c.split(","); pip = peer.rsplit(":", 1)[0].strip("[]")
                    other = ip2id.get(pip)
                    if other and other != bid: conns[other] = conns.get(other, 0) + 1
                except ValueError:
                    pass
            nodes.append({"id": bid, "label": label, "ip": ip, "zone": zone, "os": osn, "kind": kind, "up": up, "svcs": svcs,
                          "load": t.get("load"), "mem": t.get("mem"), "uptime": t.get("up"), "failed": t.get("failed"),
                          "rate": rate, "people": people, "conns": conns, "telemetry": bool(t), **({"team": TEAM_OF[bid]} if bid in TEAM_OF else {})})
        edges = {}
        for n in nodes:
            for other, c in n["conns"].items():
                k = tuple(sorted((n["id"], other))); edges[k] = edges.get(k, 0) + c
        vpn = peers(tele.get(bastion_ip, {}).get("wg", [])) if bastion_ip else {}
        # events: a box going up or down, a person arriving
        for n in nodes:
            was = prev.get(n["id"])
            if was is not None and was["up"] != n["up"]:
                events.append({"ts": int(t0), "kind": "up" if n["up"] else "down", "box": n["id"], "text": "%s is %s" % (n["label"], "back up" if n["up"] else "DOWN")})
            for p in n["people"]:
                key = (n["id"], p["user"], p["from"])
                if was is not None and key not in {(n["id"], q["user"], q["from"]) for q in was["people"]}:
                    if p["role"] == "red" and n["zone"] == "blue":   # the headline spectators came for
                        txt = "Red is inside %s (as %s)" % (n["label"], p["user"])
                    else:
                        txt = "%s %s signed in on %s (%s)" % (p["role"].capitalize(), p["user"], n["label"], p["from"])
                    events.append({"ts": int(t0), "kind": p["role"], "box": n["id"], "role": p["role"], "act": "red_in" if p["role"] == "red" and n["zone"] == "blue" else "signin", "text": txt})
            if was is not None:
                for sv in n["svcs"]:
                    ws = next((x for x in was["svcs"] if x["port"] == sv["port"]), None)
                    if ws and ws["up"] != sv["up"] and n["up"] == was["up"]:
                        events.append({"ts": int(t0), "kind": "up" if sv["up"] else "down", "box": n["id"], "svc": sv["name"], "text": "%s %s %s" % (n["label"], sv["name"], "restored" if sv["up"] else "DOWN")})
                now_p = {(q["user"], q["from"]) for q in n["people"]}
                for q in was["people"]:
                    if (q["user"], q["from"]) not in now_p:
                        events.append({"ts": int(t0), "kind": "left", "box": n["id"], "role": q["role"], "text": "%s %s left %s" % (q["role"].capitalize(), q["user"], n["label"])})
            prev[n["id"]] = n
        events = events[-60:]
        api_err = []
        overview = jget("/api/overview/data", api_err) or {}
        rnd = jget("/api/overview/get_round_data", api_err) or {}
        bar = jget("/api/scoreboard/get_bar_data", api_err) or {}
        if api_err: hl.fail("scoring", "; ".join(api_err))
        else: hl.ok("scoring")
        svc_rows = [{"team": team, "name": name, **v} for team, d in overview.items() if isinstance(d, dict) for name, v in d.items() if isinstance(v, dict)]
        rd = rnd.get("number") if isinstance(rnd, dict) else None
        if rd is not None and cache.get("round") is not None and rd != cache["round"] and rd % 5 == 0:
            events.append({"ts": int(t0), "kind": "round", "text": "Round %s scored" % rd})
        cache["round"] = rd
        paused = bool(isinstance(rnd, dict) and rnd.get("engine_paused"))
        if cache.get("paused") is not None and paused != cache["paused"]:
            events.append({"ts": int(t0), "kind": "round", "act": "paused" if paused else "resumed",
                           "text": "The organizers paused the event" if paused else "The event is running again"})
        cache["paused"] = paused
        state = {"ts": int(t0), "title": TITLE, "round": rnd, "score": {"labels": bar.get("labels", []), "service": bar.get("service_scores", []),
                 "inject": bar.get("inject_scores", []), "total": bar.get("adjusted_scores", [])},
                 "services": svc_rows, "nodes": nodes, "edges": [{"a": a, "b": b, "n": n} for (a, b), n in edges.items()],
                 "teams": team_rows(load_teams(), svc_rows), "vpn": vpn, "events": events, "snaps": dict(snaps), "snap_why": dict(snap_why), "telemetry_age": int(t0 - last_tele)}
        rules = spoilers.load()
        state = rules.scrub(state)
        new_ev = [e for e in state["events"] if e["ts"] > cache.get("fed", 0)]
        feed.append(os.path.join(DATA, "feed.jsonl"), new_ev)
        if new_ev: cache["fed"] = max(e["ts"] for e in new_ev)
        feed.append(os.path.join(DATA, "samples.jsonl"), [feed.sample(state)])
        if t0 - cache.get("trimmed", 0) > 600:
            for f in ("feed.jsonl", "samples.jsonl"): feed.trim(os.path.join(DATA, f), t0)
            cache["trimmed"] = t0
        history.append(state)
        due = [h for h in history if h["ts"] <= t0 - DELAY_SEC]
        shown = due[-1] if due else None
        del history[:max(0, len(history) - (KEEP_DELAY // CYCLE_SEC + 12))]
        out = dict(shown) if shown else {"starting": True, "delay": DELAY_SEC, "wait": int(DELAY_SEC - (t0 - history[0]["ts"]))}
        out["delay"] = DELAY_SEC
        out["motion_default"] = MOTION_DEFAULT
        # already older than the delay (its window ends TRAFFIC_LAG_SEC or more ago), so it is added as it is
        if shown and logs:
            # the page says why a list is empty: not read yet, or the last read failed
            if traffic and traffic["to"] <= shown["ts"]: out["traffic"] = dict(traffic, error=traffic_err)
            else: out["traffic"] = {"rows": [], "boxes": {}, "waiting": not traffic_err, "error": traffic_err}
        tmp = os.path.join(DATA, "state.json.tmp")
        open(tmp, "w").write(json.dumps(spoilers.load().scrub(out))); os.replace(tmp, os.path.join(DATA, "state.json"))
        if os.path.isdir(ORG_DIR):
            # the organizers' view: the newest state, no delay; still scrubbed, in case it is on a screen in the room
            live = dict(state, delay=0, organizer=True, motion_default=MOTION_DEFAULT)
            if logs: live["traffic"] = dict(traffic, error=traffic_err) if traffic else {"rows": [], "boxes": {}, "waiting": not traffic_err, "error": traffic_err}
            try:
                write_private("live.json", rules.scrub(live))
                if COACH_ON:   # the coach view's picture: its own delay, scrubbed like the public one
                    cdue = [h for h in history if h["ts"] <= t0 - COACH_DELAY_SEC]
                    cshown = dict(cdue[-1]) if cdue else {"starting": True, "wait": int(COACH_DELAY_SEC - (t0 - history[0]["ts"]))}
                    cshown.update(delay=COACH_DELAY_SEC, coach=True)
                    write_private("coach.json", rules.scrub(cshown), COACH_FEED)   # its own directory: the coach service never reads the undelayed organizer files
                write_private("health.json", rules.scrub(health.report(
                    hl, t0, time.time() - t0, CYCLE_SEC, DELAY_SEC, shown["ts"] if shown else None, nodes,
                    set(SNAPS), snaps, snap_why, traffic if logs else None, DATA)))
            except OSError as e: print("organizer files failed:", e, file=sys.stderr)
        time.sleep(max(1, CYCLE_SEC - (time.time() - t0)))


if __name__ == "__main__":
    main()
