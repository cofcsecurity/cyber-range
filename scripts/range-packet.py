#!/usr/bin/env python3
"""Compile the Blue team packet: one PDF a Blue team can read before the event, set out like the
SECCDC team packet (cover, contents, 1 Schedule, 2 Rules, 3 Scoring, 4 Initial Connection
Information, 5 Competition Network Information), filled in from this build.

    scripts/range-packet.py [--out handout/blue-team-packet.pdf]   (scripts/range-handout.sh runs it)

Inputs, all from this checkout: .range-selection.env (what was built), setups/<setup>/overview-boxes.tsv
(the boxes), scoring/competition.yaml.tmpl (scored services and points), provision/range.env and
setups/<setup>/users.csv (the jump box login). The addresses come from the environment:
JUMP_IP, SCORING_IP (public), SCORING_PRIVATE, SPECTATOR_URL. Blue-safe only: no Red or Gold boxes,
no planted weaknesses, no organizer notes. The PDF is made by headless Chrome from an HTML page in
the same serif, numbered-section style; --html keeps the HTML instead.
Standard library only."""
import argparse, csv, datetime, html, os, re, shutil, subprocess, sys, tempfile

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
E = html.escape


def read_env(path):
    out = {}
    try:
        for line in open(path):
            m = re.match(r'^(?:export\s+)?([A-Z_][A-Z0-9_]*)=(.*)$', line.strip())
            if m:
                out[m.group(1)] = m.group(2).strip().strip('"').strip("'")
    except OSError:
        pass
    return out


SEL = read_env(os.path.join(REPO, ".range-selection.env"))
SETUP = SEL.get("RANGE_SETUP", "acme")
ENV = lambda k, d="": os.environ.get(k) or d
JUMP, SC_PUB, SC_PRIV = ENV("JUMP_IP", "<jump box IP>"), ENV("SCORING_IP", "<scoring IP>"), ENV("SCORING_PRIVATE", "10.0.20.10")
SPECT = ENV("SPECTATOR_URL")
VPN = SEL.get("ENABLE_VPN", "0") == "1"
PRACTICE = int(SEL.get("PRACTICE_MIN", "0") or 0)
GRACE = int(SEL.get("GRACE_MIN", "0") or 0)
ATTACKS = SEL.get("ENABLE_ATTACKS", "1") != "0"

# Several Blue teams (docs/multi-team.md): one packet per team (--team K, or TEAM_ID). BLUE_TEAMS is "players:network,...";
# with none, one full team of 8 on 10.0.10, the packet exactly as it was.
TEAM = int(os.environ.get("TEAM_ID") or 1)
_specs = [x.strip() for x in (SEL.get("BLUE_TEAMS") or os.environ.get("BLUE_TEAMS") or "").split(",") if x.strip()] or ["8:full"]
MULTI = len(_specs) > 1
_p, _, _n = (_specs[TEAM - 1] if TEAM <= len(_specs) else "8:full").partition(":")
PEOPLE, NETWORK = int(_p or 8), (_n or "full")
PREFIX = "10.0.10" if TEAM == 1 else "10.0.%d" % (9 + TEAM)
PLAYER = "player" if TEAM == 1 else "player%d" % TEAM
MISSING = {"full": set(), "standard": {"fs", "ws2"}, "mini": {"samba", "dc", "fs", "ws1", "ws2"}}[NETWORK]
WIN_OFF = SEL.get("ENABLE_WINDOWS", "1") == "0"
BOX_OCTET = {"dns": "5", "web": "10", "mysql": "20", "samba": "30", "mail": "40", "mongo": "80", "dc": "60", "fs": "50", "ws1": "15", "ws2": "25"}
OCTET_BOX = {v: k for k, v in BOX_OCTET.items()}


def has_box(box):
    return box not in MISSING and not (WIN_OFF and box in ("dc", "fs", "ws1", "ws2"))


def level():
    n = sum(1 for b in BOX_OCTET if has_box(b)); load = (n / max(PEOPLE, 1)) / (10 / 8)
    return n, load, ("Easy" if load < 0.8 else "Even" if load <= 1.25 else "Hard"), int(float(SEL.get("CALDERA_ATTACK_INTERVAL_MIN") or 20) / min(2, max(0.5, load)) + 0.5)


def hm(m):
    return ("%d h %02d min" % (m // 60, m % 60)) if m >= 60 and m % 60 else ("%d h" % (m // 60) if m >= 60 else "%d min" % m)


def player_password():
    root = REPO if TEAM == 1 else os.path.join(REPO, ".teams", "team-%d" % TEAM)
    try:
        for r in csv.DictReader(open(os.path.join(root, "setups", SETUP, "users.csv"))):
            if r["box"] == "bastion" and r["user"] == PLAYER:
                return r["password"]
    except OSError:
        pass
    return "(given by the organizers)"


def blue_boxes():
    out = []
    for line in open(os.path.join(REPO, "setups", SETUP, "overview-boxes.tsv")):
        if not line.strip() or line.startswith("#"):
            continue
        f = [x.strip() for x in line.split("|")] + [""] * 8
        if f[3] == "blue" and has_box(f[0]):
            out.append(dict(id=f[0], label=f[1], ip=f[2], os=f[4], kind=f[5], ports=f[6]))
    return out


CHECKS = {"DNSCheck": "DNS lookup", "HTTPCheck": "Web page", "MYSQLCheck": "MySQL query", "SMBCheck": "SMB file transfer",
          "SMTPCheck": "Mail delivery (SMTP)", "IMAPCheck": "Mailbox read (IMAP)", "TCPCheck": "Port answers"}
NICE = {"range-dns": "DNS", "range-web": "Company website", "range-webmail": "Webmail", "range-mysql": "Database (MySQL)",
        "range-samba": "File share (Samba)", "range-mail-smtp": "Mail, sending", "range-mail-imap": "Mail, reading",
        "range-fileserver": "Windows file server", "range-ad": "Active Directory", "range-ws-1": "Workstation 1",
        "range-ws-2": "Workstation 2", "range-mongo": "Document database (MongoDB)"}


def services():
    out, cur = [], None
    for line in open(os.path.join(REPO, "scoring", "competition.yaml.tmpl")):
        m = re.match(r"^  - name: (range-[\w-]+)", line)
        if m:
            cur = dict(name=m.group(1)); out.append(cur)
        elif cur is not None:
            m = re.match(r"^    (check_name|host|port|points): (\S+)", line)
            if m:
                cur.setdefault(m.group(1), m.group(2))
    return [v for v in out if has_box(OCTET_BOX.get(v.get("host", "").rsplit(".", 1)[-1], ""))]


def table(head, rows, cap=None):
    t = "<table><thead><tr>%s</tr></thead><tbody>%s</tbody></table>" % (
        "".join("<th>%s</th>" % E(h) for h in head),
        "".join("<tr>%s</tr>" % "".join("<td>%s</td>" % c for c in r) for r in rows))
    return t + ("<p class=cap>%s</p>" % E(cap) if cap else "")


def teamnote():
    """With several teams: which team you are, and how hard your network is (nothing with one team)."""
    if not MULTI:
        return ""
    n, load, lvl, every = level()
    return ("<p><b>You are Blue team %d.</b> Your team has %d players defending %d machines (the %s network). Your difficulty is <b>%s</b>: "
            "%.2f machines per player, where a full network of 8 players is 1.00. Red attacks a smaller or lighter team less often "
            "and a heavier one more often, so scheduled attacks on your network come about every %d minutes. "
            "Your scoreboard team is %s, your Help Desk login is <code>blueteam%s</code>, and every other Blue team is on a separate network you cannot reach.</p>" % (
                TEAM, PEOPLE, n, E(NETWORK), lvl, load, every, "Blue" if TEAM == 1 else "Blue%d" % TEAM, "" if TEAM == 1 else TEAM))


def build():
    today = datetime.date.today().strftime("%B %d, %Y")
    svcs = services(); total = sum(int(s.get("points", 0)) for s in svcs)
    bl = blue_boxes()
    scen = ", ".join(SEL.get("RANGE_SCENARIOS", "").split()) or "baseline"
    sched = [("Range built and opened to Blue", "Before hands on keyboard"),
             ("Hands on keyboard begins", "T0 (the organizers announce it)")]
    if ATTACKS and GRACE:
        sched.append(("Red Team activity may begin", "T0 + %s" % hm(GRACE)))
    if PRACTICE:
        sched.append(("Event ends", "T0 + %s" % hm(PRACTICE)))
    sched.append(("Debrief", "After the event ends"))
    s = []
    s.append("<section class=cover><h1>ACMEE Corporation Cyber Defense Range</h1><hr><h2>Blue Team Packet</h2><p>%s</p></section>" % today)
    toc = [("1", "Competition Schedule", []), ("2", "Competition Rules", ["Roles", "Conduct", "Boundaries"]),
           ("3", "Scoring", ["Service scoring", "Injects", "Red Team deductions", "Incident response"]),
           ("4", "Initial Connection Information", []), ("5", "Competition Network Information", [])]
    s.append("<section><h2 class=toc>Contents</h2>%s</section>" % "".join(
        "<p class=t1><a href='#s%s'>%s&nbsp;&nbsp;%s</a></p>" % (n, n, E(t)) + "".join(
            "<p class=t2>%s.%d&nbsp;&nbsp;%s</p>" % (n, i + 1, E(x)) for i, x in enumerate(sub)) for n, t, sub in toc))
    s.append("<section id=s1><h2>1&nbsp;&nbsp;Competition Schedule</h2><p>You are the new IT team at ACMEE Corporation, a (slightly dangerous) "
             "anvil and rocket supplier. Everything on the network is live and scored. Find out what you own, secure it, and keep the services up. "
             "The important moments are below.</p>%s%s</section>" % (
                 table(["Event", "When"], [[E(a), E(b)] for a, b in sched], "Table 1: High-Level Schedule"),
                 "<ul><li><b>Length</b>: %s</li></ul>" % (E(hm(PRACTICE)) if PRACTICE else "set by the organizers")))
    s.append("""<section id=s2><h2>2&nbsp;&nbsp;Competition Rules</h2>
<p>The range tests each team's ability to secure and administer a networked business while keeping it running. Your team inherits a set of
identically configured systems and must keep the public services up, find and fix vulnerabilities and misconfigurations, and control any unauthorized access.</p>
<h3>2.1&nbsp;&nbsp;Roles</h3><ul>
<li><b>Gold Team</b>: the organizers who run the event, answer your Help Desk tickets and score injects.</li>
<li><b>Red Team</b>: simulated attackers. Their activity is part of the event and may come from inside the network.</li>
<li><b>Blue Team</b>: you, the defenders of ACMEE Corporation.</li>
<li><b>Team Captain</b>: the Blue player who is the main contact for the Gold Team.</li></ul>
<h3>2.2&nbsp;&nbsp;Conduct</h3><ol>
<li>Behave professionally toward other players, organizers and Red Team members.</li>
<li>Operate only on the systems assigned to you. Tampering with anything else is prohibited.</li>
<li>Do not remove malware samples, indicators of compromise or other technical material from the range. This includes uploading it to sites such as VirusTotal.</li>
<li>Do not use personal accounts, social media or outside communication platforms for the competition network.</li></ol>
<h3>2.3&nbsp;&nbsp;Boundaries</h3><ol>
<li>The jump box is not a target. Do not attack, block or reconfigure it.</li>
<li>The scoreboard, Help Desk, injects portal and spectator view are competition infrastructure: do not attack, block or interfere with them.</li>
<li>Do not break services you are scored on, and do not block the scoring engine.</li>
<li>Red Team activity is part of the event. Defend against it; do not report it as a bug.</li></ol></section>""")
    sr = [[E(NICE.get(v["name"], v["name"])), E(CHECKS.get(v.get("check_name", ""), "")), v.get("points", "")] for v in svcs]
    s.append("""<section id=s3><h2>3&nbsp;&nbsp;Scoring</h2>
<p>The winner is the team with the highest cumulative score at the end of the event. Points come from the following sources.</p>
<ul><li><b>Critical services</b> earn points every scoring round that the check passes (%d points per round when everything answers).</li>
<li><b>Injects</b> are business tasks from the Gold Team. Points vary by task and are part of the cumulative total.</li>
<li><b>Successful Red Team actions</b> deduct points from your service score for as long as the access lasts.</li></ul>
<h3>3.1&nbsp;&nbsp;Service scoring</h3>
<p>A service must be up <b>and</b> do its job. The scoring engine logs in, fetches a page, sends mail or runs a query and compares the answer with what it
expects. An unresponsive or wrong answer scores nothing. Changing a password a check logs in with, without telling the Help Desk, makes that service fail.</p>%s
<h3>3.2&nbsp;&nbsp;Injects</h3><p>Injects are posted on the injects portal on the scoreboard. Complete them in the format asked for and submit before the deadline.
The portal is a trusted asset: Red Team cannot post to it.</p>
<h3>3.3&nbsp;&nbsp;Red Team deductions</h3><p>Red Team periodically proves access to your systems. While access is proven, a penalty is assessed against that machine's service score.
Remove the access and the deduction stops.</p>
<h3>3.4&nbsp;&nbsp;Incident response</h3><p>You may submit incident response reports to earn back part of the points lost. Reports are graded per host, time period, completeness and quality.
Each report must contain:</p><ul>
<li><b>Affected Hosts</b>, by host name, with evidence for each.</li>
<li><b>Time Frame</b>: when the access started and stopped.</li>
<li><b>Observed Activity</b> from the malicious actor.</li>
<li><b>Persistence or Access Method</b>, and how it works.</li>
<li><b>Technical Analysis</b>, such as the logins or network connections that show it.</li>
<li><b>Remediation Steps</b> taken and any impact on business operations.</li>
<li><b>Evidence Appendix</b>: screenshots that support the report.</li></ul></section>""" % (
        total, table(["Service", "How it is checked", "Points per round"], sr, "Table 2: Scored Services")))
    vpn = ("<p>You may also connect with <b>WireGuard</b>. Your organizer will send you your own config file in a direct message. Do not share it. "
           "In WireGuard choose <i>Import tunnel from file</i>, select it and <i>Activate</i>. Check with <code>ping %s.5</code>. "
           "You can then reach the boxes, the scoreboard and the Help Desk directly.</p>") % PREFIX if VPN else ""
    s.append("""<section id=s4><h2>4&nbsp;&nbsp;Initial Connection Information</h2>
<p>The jump box is your way into the network. Log in with SSH, then map and reach the rest of the network from there. The organizers will tell you
which team member uses the jump box.</p>
<pre>ssh %s@%s\nPassword: %s</pre>
<p>The jump box has <code>nmap</code>. Plain ping misses most boxes, so scan with TCP probes:</p>
<pre>nmap -sn -PS22,80,445,3389 %s.0/24\nnmap -sV -T4 %s.&lt;host&gt;</pre>
<p><b>Windows (RDP).</b> Forward a port through the jump box, then point an RDP client at it:</p>
<pre>ssh -L 50000:%s.&lt;host&gt;:3389 %s@%s\nRDP client: localhost:50000</pre>
<p><b>Accounts.</b> A list of every login the IT department knows about, with its password, is attached to the announcement (<code>player-credentials.txt</code>). It
does not say which system each belongs to. Assume the attackers have the same list. The company brief and the staff roster are attached too.</p>%s</section>""" % (
        E(PLAYER), E(JUMP), E(player_password()), PREFIX, PREFIX, PREFIX, E(PLAYER), E(JUMP), vpn))
    rows = [[E(b["label"]), E(b["os"].capitalize() if b["os"] != "linux" else "Linux"), E(", ".join(p.split(":")[1] for p in b["ports"].split(",") if ":" in p))] for b in bl]
    s.append("""<section id=s5><h2>5&nbsp;&nbsp;Competition Network Information</h2>
%s<p>Here are the machines on your network, <b>%s.0/24</b>. Your team is responsible for auditing every host on it. The boxes are named but not numbered:
mapping the network is part of the job. The scoreboard shows each scored service.</p>%s
<p><b>Off-limits.</b> The jump box and the supporting infrastructure below are not managed by Blue Team and must not be interfered with or blocked.</p>
<p><b>Supporting infrastructure</b> occupies 10.0.20.0/24 and includes the scoring engine and the Help Desk.</p><ul>
<li>Scoreboard, Service Status and Inject Portal: <code>https://%s</code> (accept the certificate warning)</li>
<li>Help Desk, to talk to the Gold Team: <code>http://%s:8080</code>. Without the VPN, tunnel it first:
<code>ssh -L 8080:%s:8080 %s@%s</code> then open <code>http://localhost:8080</code>. Use it to send a new password for any account the scoreboard logs in with, or the service shows as down, and to ask for help when you are locked out of a box.</li>%s</ul></section>""" % (
        teamnote(), PREFIX, table(["Hostname", "System", "Services"], rows, "Table 3: Machines on the Blue Network"),
        E(SC_PUB), E(SC_PRIV), E(SC_PRIV), E(PLAYER), E(JUMP),
        "<li>Spectator view: <code>%s</code> (read-only, runs behind the live range)</li>" % E(SPECT) if SPECT else ""))
    css = """@page{size:Letter;margin:1in}body{font:11pt/1.35 'Latin Modern Roman','Computer Modern',Georgia,'Times New Roman',serif;color:#000}
h1{font-size:19pt;text-align:center;margin:0}h2{font-size:17pt;margin:0 0 .8em}h3{font-size:13pt;margin:1.3em 0 .5em}
section{page-break-after:always}section:last-child{page-break-after:auto}
.cover{text-align:center;padding-top:3.2in}.cover hr{border:0;border-top:1px solid #000;margin:1em 0}.cover h2{font-size:15pt}
.toc{font-size:17pt}.t1{margin:.9em 0 .2em;font-weight:bold}.t2{margin:.1em 0 .1em 1.4em}a{color:#00c;text-decoration:none}
table{border-collapse:collapse;margin:1em auto;min-width:55%}th{text-align:left;border-top:1px solid #000;border-bottom:1px solid #000;padding:2px 10px}
td{padding:1px 10px}tbody tr:last-child td{border-bottom:1px solid #000}.cap{text-align:center;font-size:10pt;margin-top:-.4em}
code,pre{font-family:'Courier New',monospace;font-size:10pt;color:#075}pre{background:#f4f4f4;padding:8px 12px}li{margin:.3em 0}"""
    return "<!doctype html><meta charset=utf-8><title>Blue Team Packet</title><style>%s</style>%s" % (css, "".join(s))


def chrome():
    for c in (os.environ.get("CHROME"), "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
              shutil.which("google-chrome"), shutil.which("chromium"), shutil.which("chrome"),
              "/Applications/Chromium.app/Contents/MacOS/Chromium"):
        if c and os.path.exists(c):
            return c


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--out", default=os.path.join(REPO, "handout", "blue-team-packet.pdf"))
    ap.add_argument("--html", action="store_true", help="write HTML instead of a PDF")
    ap.add_argument("--team", type=int, default=0, help="Blue team number (default: TEAM_ID, else 1)")
    a = ap.parse_args()
    if a.team:
        sys.exit(subprocess.call([sys.executable, os.path.abspath(__file__)] + [x for x in sys.argv[1:] if x not in ("--team", str(a.team))], env=dict(os.environ, TEAM_ID=str(a.team))))
    os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
    page = build()
    if a.html:
        open(a.out, "w").write(page); print(a.out); return 0
    c = chrome()
    html_path = os.path.splitext(a.out)[0] + ".html"
    if not c:
        open(html_path, "w").write(page)
        print("No Chrome found for the PDF; wrote %s (open it and print to PDF)." % html_path, file=sys.stderr); return 1
    with tempfile.TemporaryDirectory() as d:
        src = os.path.join(d, "packet.html"); open(src, "w").write(page)
        r = subprocess.run([c, "--headless=new", "--disable-gpu", "--no-pdf-header-footer", "--user-data-dir=" + d,
                            "--print-to-pdf=" + os.path.abspath(a.out), "file://" + src], capture_output=True, text=True, timeout=90)
    if not os.path.exists(a.out):
        print("PDF failed:", r.stderr[-300:], file=sys.stderr); return 1
    print(a.out); return 0


if __name__ == "__main__":
    sys.exit(main())
