#!/usr/bin/env python3
"""Compile the Blue team packet: one PDF a Blue team can read before the event, set out like the
SECCDC team packet (cover, contents, company letter, 1 Schedule, 2 Rules, 3 Scoring, 4 Initial Connection
Information, 5 Competition Network Information, 6 Communication and reporting, 7 Quick start, glossary),
filled in from this build and dressed in the setup's own theme (setups/<setup>/theme.json, docs/blue-packet.md).

    scripts/range-packet.py [--out handout/blue-team-packet.pdf]   (scripts/range-handout.sh runs it)

Inputs, all from this checkout: .range-selection.env (what was built), setups/<setup>/overview-boxes.tsv
(the boxes), scoring/competition.yaml.tmpl (scored services and points), provision/range.env and
setups/<setup>/users.csv (the jump box login). The addresses come from the environment:
JUMP_IP, SCORING_IP (public), SCORING_PRIVATE, SPECTATOR_URL. Blue-safe only: no Red or Gold boxes,
no planted weaknesses, no organizer notes. The PDF is made by headless Chrome from an HTML page in
the same serif, numbered-section style; --html keeps the HTML instead.
Standard library only."""
import argparse, csv, datetime, html, json, os, re, shutil, subprocess, sys, tempfile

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


SEL = read_env(os.environ.get("PACKET_SELECTION") or os.path.join(REPO, ".range-selection.env"))
SETUP = SEL.get("RANGE_SETUP", "acme")
SETUP_DIR = os.environ.get("PACKET_SETUP_DIR") or os.path.join(REPO, "setups", SETUP)   # tests point this at a scratch setup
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
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import addrplan
PREFIX = addrplan.prefix(TEAM)
PLAYER = "player" if TEAM == 1 else "player%d" % TEAM
MISSING = {"full": set(), "standard": {"fs", "ws2"}, "mini": {"samba", "dc", "fs", "ws1", "ws2"}}[NETWORK]
WIN_OFF = SEL.get("ENABLE_WINDOWS", "1") == "0"
BOX_OCTET = {"dns": "5", "web": "10", "mysql": "20", "samba": "30", "mail": "40", "mongo": "80", "dc": "60", "fs": "50", "ws1": "15", "ws2": "25"}
OCTET_BOX = {v: k for k, v in BOX_OCTET.items()}


def has_box(box):
    return box not in MISSING and not (WIN_OFF and box in ("dc", "fs", "ws1", "ws2"))


def level():
    """(machines, machines per player against a full network of 8, Easy | Even | Hard). No Red figures: the packet only says more or less often."""
    n = sum(1 for b in BOX_OCTET if has_box(b)); load = (n / max(PEOPLE, 1)) / (10 / 8)
    return n, load, ("Easy" if load < 0.8 else "Even" if load <= 1.25 else "Hard"), None


def hm(m):
    return ("%d h %02d min" % (m // 60, m % 60)) if m >= 60 and m % 60 else ("%d h" % (m // 60) if m >= 60 else "%d min" % m)


def player_password():
    if os.environ.get("PACKET_PLAYER_PASSWORD"): return os.environ["PACKET_PLAYER_PASSWORD"]
    root = REPO if TEAM == 1 else os.path.join(REPO, ".teams", "team-%d" % TEAM)
    try:
        for r in csv.DictReader(open(os.path.join(root, "setups", SETUP, "users.csv"))):
            if r["box"] == "bastion" and r["user"] == PLAYER:
                return r["password"]
    except OSError:
        pass
    return "(given by the White Team)"


def blue_boxes():
    out = []
    for line in open(os.path.join(SETUP_DIR, "overview-boxes.tsv")):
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


def table(head, rows, cap=None, cls=""):
    t = "<table%s><thead><tr>%s</tr></thead><tbody>%s</tbody></table>" % (
        (" class=%s" % cls) if cls else "",
        "".join("<th>%s</th>" % E(h) for h in head),
        "".join("<tr>%s</tr>" % "".join("<td>%s</td>" % c for c in r) for r in rows))
    return t + ("<p class=cap>%s</p>" % E(cap) if cap else "")


def note(text, label="By design"):
    """A short boxed line for something that is deliberate, so nobody mistakes it for a gap."""
    return "<p class=note><b>%s.</b> %s</p>" % (E(label), text)


# ---- the setup's theme (setups/<setup>/theme.json, optional; docs/blue-packet.md) -----------------------------------------------
DEFAULT_THEME = {
    "name": "", "short": "", "tagline": "", "event": "Cyber Defense Range", "logo": "", "footer": "", "blurb": "",
    "colors": {"ink": "#111111", "paper": "#ffffff", "accent": "#2b4a7a", "accent2": "#8a8f98", "tint": "#eef1f6", "muted": "#555555"},
    "fonts": {"heading": "Georgia, 'Times New Roman', serif", "body": "Georgia, 'Times New Roman', serif", "mono": "'Courier New', Menlo, monospace"},
    "intro": {}, "glossary_extra": [],
}
_HEX = re.compile(r"^#[0-9a-fA-F]{3,8}$")
INFO = []     # one-line notes about what fell back to a default (printed by main, never an error)


def load_theme(setup_dir=None):
    """The setup's theme merged over a neutral default. A missing or unreadable file, a bad value or a missing logo falls back, quietly."""
    setup_dir = setup_dir or SETUP_DIR
    t = json.loads(json.dumps(DEFAULT_THEME)); path = os.path.join(setup_dir, "theme.json")
    try:
        raw = json.load(open(path))
        if not isinstance(raw, dict): raise ValueError("not an object")
    except FileNotFoundError:
        INFO.append("no theme.json in %s: using the neutral theme" % setup_dir); raw = {}
    except (OSError, ValueError) as e:
        INFO.append("theme.json unreadable (%s): using the neutral theme" % e); raw = {}
    for k in ("name", "short", "tagline", "event", "logo", "footer", "blurb"):
        if isinstance(raw.get(k), str): t[k] = raw[k]
    for grp in ("colors", "fonts"):
        if isinstance(raw.get(grp), dict):
            for k, v in raw[grp].items():
                if k in t[grp] and isinstance(v, str) and (grp == "fonts" and re.fullmatch(r"[\w ,'\"-]+", v) or grp == "colors" and _HEX.match(v)): t[grp][k] = v
    if isinstance(raw.get("intro"), dict):   # only text survives: a number or a list in a text field is ignored, not shown or crashed on
        i = raw["intro"]
        t["intro"] = {k: i[k] for k in ("title", "from", "role") if isinstance(i.get(k), str)}
        if isinstance(i.get("paragraphs"), list): t["intro"]["paragraphs"] = [x for x in i["paragraphs"] if isinstance(x, str)]
    if isinstance(raw.get("glossary_extra"), list):
        t["glossary_extra"] = [x for x in raw["glossary_extra"] if isinstance(x, list) and len(x) == 2 and all(isinstance(y, str) for y in x)]
    if not t["name"]:
        nm = ""
        try: nm = re.search(r'SETUP_NAME="?([^"\n]*)', open(os.path.join(setup_dir, "setup.env")).read()).group(1).strip()
        except (OSError, AttributeError): pass
        t["name"] = nm or os.path.basename(os.path.normpath(setup_dir)).capitalize() or "The company"
    t["short"] = t["short"] or t["name"]
    t["logo_svg"] = ""
    if t["logo"]:
        try:
            svg = open(os.path.join(setup_dir, t["logo"]), encoding="utf-8").read()
            if "<svg" not in svg[:2000].lower(): raise ValueError("not an svg")
            if re.search(r"<script|onload\s*=|<foreignObject|xlink:href\s*=\s*[\"']https?:", svg, re.I): raise ValueError("an svg with scripts or remote links")
            t["logo_svg"] = svg[svg.lower().index("<svg"):]
        except (OSError, ValueError, UnicodeDecodeError) as e:
            INFO.append("logo %s not used (%s): using a text wordmark" % (t["logo"], e))
    return t


THEME = load_theme()


def css(t):
    c, f = t["colors"], t["fonts"]
    return """@page{size:Letter;margin:.9in .9in 1in .9in;
 @top-left{content:string(runhead);font:8.5pt %(body)s;color:%(muted)s;border-bottom:.6pt solid %(accent)s;padding-bottom:3pt;width:100%%}
 @bottom-left{content:string(runfoot);font:8.5pt %(body)s;color:%(muted)s}
 @bottom-right{content:"Page " counter(page);font:8.5pt %(body)s;color:%(muted)s}}
@page :first{@top-left{content:none;border:0}@bottom-left{content:none}@bottom-right{content:none}}
:root{--ink:%(ink)s;--paper:%(paper)s;--accent:%(accent)s;--accent2:%(accent2)s;--tint:%(tint)s;--muted:%(muted)s}
body{font:10.5pt/1.42 %(body)s;color:var(--ink);margin:0}
.rh{string-set:runhead attr(data-h);display:none}.rf{string-set:runfoot attr(data-f);display:none}
h1,h2,h3,h4{font-family:%(heading)s;color:var(--ink);margin:0}
h2{font-size:19pt;margin:0 0 .6em;padding-bottom:.2em;border-bottom:3pt solid var(--accent);break-after:avoid}
h2 .n{color:var(--accent)}h3{font-size:12.5pt;margin:1.25em 0 .4em;color:var(--accent);break-after:avoid}h4{font-size:10.5pt;margin:.9em 0 .2em;break-after:avoid}
section{break-before:page}section.flow{break-before:auto;margin-top:1.4em}table,pre,.note,.example,dl>div{break-inside:avoid}p:has(+pre){break-after:avoid}dt{break-after:avoid}
p{margin:.45em 0}ul,ol{margin:.35em 0 .5em;padding-left:1.4em}li{margin:.22em 0}
a{color:var(--accent);text-decoration:none}b{font-weight:bold}
.cover{break-before:auto;text-align:center;padding-top:1.3in;min-height:7.4in;position:relative}
.cover .logo svg{width:2.1in;height:2.1in}.cover .wordmark{font:bold 44pt %(heading)s;letter-spacing:.04em;color:var(--accent)}
.cover .co{font:bold 26pt %(heading)s;margin-top:.15in}.cover .tag{font-style:italic;color:var(--muted);margin-top:.05in}
.cover .bar{height:6pt;background:linear-gradient(90deg,var(--accent) 0 70%%,var(--accent2) 70%% 100%%);margin:.4in 0 .3in}
.cover h1{font-size:25pt;font-weight:bold}.cover .team{font:bold 15pt %(heading)s;margin-top:.25in;color:var(--accent)}.cover .date{color:var(--muted);margin-top:.15in}
.toc .t1{margin:.7em 0 .15em;font-weight:bold;font-family:%(heading)s}.toc .t2{margin:.05em 0 .05em 1.6em;color:var(--muted)}
.letter{background:var(--tint);border-left:5pt solid var(--accent);padding:.25in .3in;margin-top:.1in}.letter p{margin:.6em 0}.letter .sig{margin-top:1.1em;font-family:%(heading)s}
table{border-collapse:collapse;margin:.8em auto;min-width:60%%;font-size:10pt}th{text-align:left;background:var(--accent);color:#fff;padding:3pt 9pt;font-family:%(heading)s;font-weight:bold}
td{padding:2.5pt 9pt;border-bottom:.5pt solid #d9d3c8;vertical-align:top}tbody tr:nth-child(even) td{background:var(--tint)}table.wide{width:100%%}
.cap{text-align:center;font-size:9pt;color:var(--muted);margin-top:-.3em}
code,pre{font-family:%(mono)s;font-size:9.2pt;color:#7a2d0b}pre{background:#f6f3ee;border-left:3pt solid var(--accent2);padding:6pt 10pt;margin:.5em 0;white-space:pre-wrap}
.note{border-left:3pt solid var(--accent2);background:var(--tint);padding:4pt 9pt;font-size:9.8pt;margin:.7em 0}
.box{border:.8pt solid var(--accent);padding:2pt 12pt 6pt;margin:.8em 0;break-inside:avoid}.box h4{color:var(--accent);margin-top:.5em}
.check li{list-style:none;margin-left:-1.1em}.check li:before{content:"\\2610\\00a0";color:var(--accent)}
dl{margin:.4em 0}dt{font-weight:bold;font-family:%(heading)s;margin-top:.5em}dd{margin:0 0 0 1.2em}
tr,li{break-inside:avoid}""" % dict(c, **f)


def teamnote():
    """With several teams: which team you are and how hard your network is, with no Red numbers (nothing with one team)."""
    if not MULTI:
        return ""
    n, load, lvl, _ = level()
    rel = {"Easy": "Red attacks a team with this few machines per player less often than a full one.", "Even": "Red's attention to your team is the baseline.",
           "Hard": "Red attacks a team with this many machines per player more often than a full one."}[lvl]
    return ("<p><b>You are Blue team %d.</b> Your team has %d players defending %d machines (the %s network). Your difficulty is <b>%s</b>: "
            "%.2f machines per player, where a full network of 8 players is 1.00. %s "
            "Your scoreboard team is %s and your Help Desk login is <code>blueteam%s</code>. Every other Blue team is on a separate network you cannot reach: "
            "that is by design.</p>" % (TEAM, PEOPLE, n, E(NETWORK), lvl, load, rel, "Blue" if TEAM == 1 else "Blue%d" % TEAM, "" if TEAM == 1 else TEAM))


def hd():
    """The Help Desk settings of this build, from the selection."""
    g = lambda k, d: SEL.get(k, os.environ.get(k, d))
    return dict(recovery=g("ENABLE_RECOVERY", "1") != "0", delay=int(g("RECOVERY_DELAY_MIN", "10") or 10), cost=int(g("RECOVERY_COST", "0") or 0),
                budget=int(g("RECOVERY_BUDGET", "0") or 0), auto_rec=g("HD_AUTO_RECOVERY", "1") != "0", auto_apply=g("HD_AUTO_APPLY", "1") != "0")


def build():
    t = THEME; co = E(t["name"]); short = E(t["short"])
    today = datetime.date.today().strftime("%B %d, %Y")
    svcs = services(); total = sum(int(s.get("points", 0)) for s in svcs)
    bl = blue_boxes(); h = hd()
    coach = SEL.get("ENABLE_COACH", "0") == "1"; interactive = SEL.get("ENABLE_COACH_INTERACTIVE", "0") == "1"
    pts = {s["name"]: int(s.get("points", 0)) for s in svcs}
    sched = [("Range built and opened to Blue", "Before hands on keyboard"), ("Hands on keyboard begins", "T0 (the White Team announces it)")]
    if PRACTICE:
        sched.append(("Event ends", "T0 + %s" % hm(PRACTICE)))
    sched.append(("Debrief", "After the event ends"))
    team_label = ("Blue Team %d" % TEAM) if MULTI else "Blue Team"
    sec = []
    # cover and contents ---------------------------------------------------------------------------------------------
    logo = ("<div class=logo>%s</div>" % t["logo_svg"]) if t["logo_svg"] else "<div class=wordmark>%s</div>" % short
    sec.append("<section class=cover>%s<div class=co>%s</div>%s<div class=bar></div><h1>%s: Blue Team Packet</h1><div class=team>%s%s</div><div class=date>%s</div></section>" % (
        logo, co if t["logo_svg"] else "", ("<div class=tag>%s</div>" % E(t["tagline"])) if t["tagline"] else "", E(t["event"]), E(team_label),
        (", %d players, %s network" % (PEOPLE, E(NETWORK))) if MULTI else "", today))
    toc = [("", "A Letter from %s" % t["short"], []), ("1", "Competition Schedule", ["How an event usually goes"]),
           ("2", "Competition Rules", ["Terms", "Team composition and the captain", "Competition rules", "Professional conduct", "Observation of Blue Team work", "Judging, penalties and disputes"]),
           ("3", "Scoring", ["Service scoring", "Injects", "Red Team activity", "Incident response reports", "Help Desk and recovery"]),
           ("4", "Initial Connection Information", []), ("5", "Competition Network Information", ["Machines", "Service expectations", "Off-limits and supporting infrastructure"]),
           ("6", "Communication and Reporting", ["Who to talk to", "What to document", "Reports", "If something goes wrong"]), ("7", "Quick Start", []), ("8", "Questions Teams Ask", ["Captain's checklist"]), ("9", "Glossary", [])]
    sec.append("<section class=toc><h2>Contents</h2>%s</section>" % "".join(
        "<p class=t1>%s</p>" % ("%s&nbsp;&nbsp;%s" % (n, E(tt)) if n else E(tt)) + "".join("<p class=t2>%s.%d&nbsp;&nbsp;%s</p>" % (n, i + 1, E(x)) for i, x in enumerate(sub)) for n, tt, sub in toc))
    # company letter -------------------------------------------------------------------------------------------------
    intro = t.get("intro") or {}
    paras = [x for x in intro.get("paragraphs", []) if isinstance(x, str)]
    if paras:
        sec.append("<section><h2>%s</h2><div class=letter>%s<p class=sig>%s%s</p></div></section>" % (
            E(intro.get("title") or "A letter from %s" % t["short"]), "".join("<p>%s</p>" % E(x) for x in paras),
            E(intro.get("from", "")), ("<br><i>%s</i>" % E(intro["role"])) if intro.get("role") else ""))
    # 1 schedule ------------------------------------------------------------------------------------------------------
    sec.append("<section id=s1><h2><span class=n>1</span>&nbsp;&nbsp;Competition Schedule</h2><p>%s You are the new IT team. Everything on the network is live and scored from the moment hands on keyboard begins. "
               "The White Team announces each moment below in the event's Discord channel.</p>%s%s</section>" % (
                   E(t["blurb"]) if t["blurb"] else "", table(["Event", "When"], [[E(a), E(b)] for a, b in sched], "Table 1: High-Level Schedule"),
                   ("<ul><li><b>Length of the event</b>: %s from T0.</li><li><b>Red Team activity</b> is part of the event and can begin once hands on keyboard does.</li></ul>" % E(hm(PRACTICE))) if PRACTICE else
                   "<ul><li><b>Red Team activity</b> is part of the event and can begin once hands on keyboard does.</li></ul>"))
    sec[-1] = sec[-1].replace("</section>", """<h3>1.1&nbsp;&nbsp;How an event usually goes</h3>
<p>There is no fixed script, and the White Team does not tell you when anything will happen. Teams that do well tend to move through the same phases, often overlapping:</p>
<ol><li><b>Orientation.</b> Read this packet, the company brief and the staff roster. Connect, open the scoreboard and the Help Desk, and name your Captain.</li>
<li><b>Inventory.</b> Find out what you own: machines, services, accounts, who may sign in where. Write it down before changing it.</li>
<li><b>Securing.</b> Change what the credential list shows, close what the company does not need, and compare what you find with the company brief.</li>
<li><b>Keeping it running.</b> The scoreboard checks every scored service on a schedule for the whole event. Watch it after every change, and do the injects as they arrive.</li>
<li><b>When something happens.</b> Contain it, restore service, and write it up for the incident report (section 3.4).</li>
<li><b>Debrief.</b> After the event ends, the White Team reviews what happened with every team. Notes kept during the event are what make it useful.</li></ol>""" + "</section>")
    # 2 rules ----------------------------------------------------------------------------------------------------------
    sec.append("""<section id=s2 class=flow><h2><span class=n>2</span>&nbsp;&nbsp;Competition Rules</h2>
<p>The range tests a team's ability to secure and administer a networked business while keeping its services running. Your team takes over a set of
identically configured systems and must keep the public services up, find and fix vulnerabilities and misconfigurations, and control and prevent unauthorized access.
These rules apply from the first moment the range is open to you until the debrief.</p>
<h3>2.1&nbsp;&nbsp;Terms</h3><dl>
<dt>White Team</dt><dd>Officials who run the event, watch the range, judge conduct and rule compliance, and operate the scoring and support systems on the white subnet.</dd>
<dt>Gold Team</dt><dd>The White Team members who answer the Help Desk, release and grade injects, and score reports.</dd>
<dt>Red Team</dt><dd>Simulated attackers. Their activity is part of the event.</dd>
<dt>Blue Team</dt><dd>You: the defenders of %s.</dd>
<dt>Team Captain</dt><dd>The Blue player who is the main contact between your team and the White and Gold Teams. A Co-Captain steps in when the Captain is away.</dd></dl>
<h3>2.2&nbsp;&nbsp;Team composition and the captain</h3><ol>
<li>Your team is the group of players the White Team assigned to your network%s. Name a Captain and a Co-Captain before hands on keyboard and tell the White Team who they are.</li>
<li>Once the event has begun the team stays as it started. A player who arrives late may join your team only through the White Team, which issues that player a VPN configuration; do not share your own.</li>
<li>Substitutions, removals and additions during the event need the White Team's approval, through your Captain.</li>
<li>Coaches and faculty may not coach, assist or advise your team during the event, and may not discuss injects, configurations, Red Team activity or your performance with you.</li>
<li>The Captain answers White and Gold Team messages promptly.</li></ol>""" % (
        co, (" (Blue team %d, %d players)" % (TEAM, PEOPLE)) if MULTI else ""))
    sec.append("""<h3>2.3&nbsp;&nbsp;Competition rules</h3><h4>Staying in bounds</h4><ol>
<li>Follow every rule, regulation and instruction from the White Team. Instructions given in the event's Discord channel count as given to every team.</li>
<li>Operate only on the systems assigned to you. Tampering with another team's network or accounts is prohibited and results in disqualification.</li>
<li>Do not attack, scan, block, overload or reconfigure the jump box, the scoring engine, the scoreboard, the Help Desk, the injects portal, the VPN or any other
white-subnet system (section 5). The same goes for the White Team's management logins and the monitoring files the company brief lists.</li>
<li>Do not use tools or actions meant to disrupt another team, the range or the event's infrastructure.</li>
<li>Do not remove material from the range that you find on it, such as malware, indicators of compromise or other technical artifacts. Saving it to your own computer and uploading it to
sites such as VirusTotal, or to anything that forwards samples to antivirus vendors, are both prohibited.</li>
<li>While you are engaged in the event, do not use personal email, social media or other outside communication platforms, and do not log in to personal accounts while researching.
Do not run keystroke, screen or video recording software.</li></ol>
<h4>Keeping the business running</h4><ol>
<li>Services must stay <i>functional</i>, not merely listening. Breaking a service you are scored on costs you points; block nothing the scoring engine at <code>%s</code> needs to reach.</li>
<li>Do not change the IP address, host name or DNS name of a machine, or an account name that a scored check uses. You may change passwords; the scoring engine must then be told (section 3.5).</li>
<li>You may install, replace, reconfigure or rebuild software, as long as the services keep passing their checks. Passwords are yours to choose; use at least 8 characters.</li>
<li>Staff accounts, admin rights and sign-ins should follow the company brief's policy. Removing or disabling an account the policy says must exist can break a scored check.</li>
<li>Injects are business tasks from the Gold Team. Complete them in the format asked for and submit them on time (section 3.2).</li></ol>
<h4>Access and recovery</h4><ol>
<li>Everyone on your team connects through the jump box, with the team's jump box login from section 4, or over WireGuard when the VPN is on.</li>
<li>If you lock yourself out of a machine, open an access-recovery ticket on the Help Desk (section 3.5). Nobody else will restore your access.</li></ol>""" % E(SC_PRIV))
    sec.append("""<h3>2.4&nbsp;&nbsp;Professional conduct</h3><ol>
<li>Everyone, competitors and officials alike, behaves professionally at all times during the event and the sessions around it, toward other players, the White, Gold and Red Teams.</li>
<li>Swearing, harassment, disrespectful or unruly behavior, becoming argumentative with officials, and any threat or intimidation have no place here and are not tolerated.</li>
<li>A first offense of unprofessional conduct normally earns a warning from the White Team. Egregious actions, or further violations after a warning, can bring a penalty against your team,
disqualification, or removal from the event.</li>
<li>The White Team decides whether an action was intentional or malicious.</li></ol>
<h3>2.5&nbsp;&nbsp;Observation of Blue Team work</h3>
<p>The White Team observes your activity and may review your commands, logs and submissions afterwards. Staff logins on the machines are the White Team's own, and the monitoring agent and files named in the company brief belong to the event.</p>%s
<h3>2.6&nbsp;&nbsp;Judging, penalties and disputes</h3><ol>
<li>Scoring combines service uptime, inject performance and incident reports, as the White Team evaluates them (section 3).</li>
<li>The White Team may assess point penalties for rule violations, including excessive or repeated recovery requests when the Help Desk is configured to price them (section 3.5), and for blocking the scoring engine or other infrastructure.</li>
<li>The White Team's decision on a rule question or on a penalty is final during the event.</li>
<li>An appeal of a result must be made in writing to the White Team within one hour after the event ends. Its decision is final.</li>
<li>For questions about the rules, ask the White Team in the event's Discord channel before you act, not after.</li></ol></section>""" % (
        note("While the coach view is on, your shell sessions on the Linux machines are labelled <code>[WHITE TEAM]</code> in the status line, and coaches may watch them%s. The company's employee accounts on those machines are wrapped the same way, because they are ordinary logins. The jump box logins and the White Team's own infrastructure accounts are not, and the Windows machines are not wrapped (their desktops may be watched by picture instead)." %
             (": when coaches take part in a session live, a message in that terminal says so" if interactive else ""), "On purpose") if coach else
        note("The spectator view, if the White Team opens one, runs about five minutes behind the range, so it cannot be used to read the live state for you.", "On purpose") if SPECT else ""))
    # 3 scoring ---------------------------------------------------------------------------------------------------------
    sr = [[E(NICE.get(v["name"], v["name"])), E(CHECKS.get(v.get("check_name", ""), "")), v.get("points", "")] for v in svcs]
    ex_a = max(pts, key=pts.get) if pts else ""; ex_pts = pts.get(ex_a, 0)
    sec.append("""<section id=s3 class=flow><h2><span class=n>3</span>&nbsp;&nbsp;Scoring</h2>
<p>The winner is the team with the highest cumulative score at the end of the event. Points come from service uptime and from injects.</p>
<h3>3.1&nbsp;&nbsp;Service scoring</h3>
<p>Each scored service is checked every scoring round. A passing check earns that service's points for the round; a failing one earns nothing. The scoring engine
logs in, fetches a page, sends mail or runs a query, and compares the answer with what it expects, so a service that is up but wrong counts as down.
When every service answers, a round is worth %d points.</p>%s
<div class=box><h4>Example</h4><p>In one round every service passes except <i>%s</i> (%d points), whose login failed after a password change that the Help Desk was never told about:
the team earns %d of %d points that round. Fix it and the next round scores in full; the missed round is not made up.</p></div>
<p>The scoreboard shows each round's result per service. A red cell means the last check failed; the scoreboard does not say why, so read the service's own logs first.</p>""" % (
        total, table(["Service", "How it is checked", "Points per round"], sr, "Table 2: Scored Services"),
        E(NICE.get(ex_a, ex_a)), ex_pts, total - ex_pts, total))
    sec.append("""<h3>3.2&nbsp;&nbsp;Injects</h3>
<p>Injects are tasks from the Gold Team, such as an inventory, an account review or a write-up, released through the event on the injects portal of the scoreboard. Each one states
what to hand in, in what form, and its deadline. A grader scores your submission against a rubric that is shown with the task.</p><ul>
<li>Submit through the portal before the deadline; a late submission can lose points or score nothing.</li>
<li>Say how you know. A conclusion with the evidence behind it (a command and its output, a screenshot) scores better than a conclusion alone.</li>
<li>Material downloaded from the portal is trusted: Red Team cannot post to it.</li></ul>
<h3>3.3&nbsp;&nbsp;Red Team activity</h3>
<p>Red Team actions affect your score through your services: an attacker who takes a service down, or locks your scoring login out, costs you that service's points until you restore it.
Red does not use the scoring engine, the Help Desk, or the jump box against you.</p>
<h3>3.4&nbsp;&nbsp;Incident response reports</h3>
<p>The Incident Report inject, and any report you choose to write during the event, is graded on completeness and quality, per host and time period. Each report states:</p><ul>
<li><b>Affected hosts</b>, by host name, each with evidence. &ldquo;All Linux machines&rdquo; does not count.</li>
<li><b>Time frame</b>: when the access started and stopped, with evidence. If it began before hands on keyboard, say so and show why.</li>
<li><b>Observed activity</b> by the actor.</li>
<li><b>Persistence or access method</b>, and how it works.</li>
<li><b>Technical analysis</b>, such as the logins from an address, or where a program called back to.</li>
<li><b>Remediation steps</b> taken, and any effect on the business.</li>
<li><b>Evidence appendix</b>: screenshots that support the report.</li></ul>
<p>A report is valid for the activity it covers and must be submitted during the event. Do not upload samples outside the range to analyze them.</p>""")
    rec = ""
    if h["recovery"]:
        rec = ("<li><b>Access recovery</b>: if you are locked out of a Linux machine, file a ticket naming the machine and the account. %s%s%s</li>" % (
            ("The Help Desk restores your access automatically after a delay of about %d minutes and returns a new password in the ticket." % h["delay"]) if h["auto_rec"] else "The Gold Team works each recovery ticket by hand.",
            (" Each applied ticket costs %d points." % h["cost"]) if h["cost"] else " It costs no points, only the wait.",
            (" Your team may open %d recovery tickets in all." % h["budget"]) if h["budget"] else ""))
    sec.append("""<h3>3.5&nbsp;&nbsp;Help Desk and recovery</h3>
<p>The Help Desk (section 5) is how Blue talks to the Gold Team about the range itself. There are four kinds of ticket:</p><ul>
<li><b>Scoring credential update</b>: after you change the password of an account the scoring engine logs in with (the database login, the file share login, the mailbox login), send the new password here. %s Until it is applied that service scores nothing.</li>
%s
<li><b>Service issue</b>: a failing service you want the Gold Team to know about. It is logged and read when the Gold Team can; look at the service yourself first.</li>
<li><b>Question</b>: for the White Team. Rules, scoring and injects are on the scoreboard; anything else, ask in the event's Discord channel.</li></ul>
%s</section>""" % ("It is applied the moment you submit it." if h["auto_apply"] else "The Gold Team approves each one before it is applied.", rec,
         note("Recovery restores your way in to a machine. It does not undo your changes or bring a broken service back; that part is your work.", "Worth knowing") if h["recovery"] else ""))
    # 4 initial connection ----------------------------------------------------------------------------------------------
    vpn = ("<p><b>WireGuard.</b> Your own config file comes by direct message. It is yours alone: two people on one file knock each other off. Import it in the WireGuard app (<i>Import tunnel from file</i>), "
           "<i>Activate</i>, and check with <code>ping %s.5</code>. The VPN reaches your team's network, the scoreboard and the Help Desk directly, and nothing of any other team. "
           "A player who joins late asks the White Team for a config of their own.</p>") % PREFIX if VPN else ""
    sec.append("""<section id=s4 class=flow><h2><span class=n>4</span>&nbsp;&nbsp;Initial Connection Information</h2>
<p>%sEvery player on your team uses the jump box, each in their own session, with the team's jump box login below. From there you go on to the first box in the network, <code>%s.5</code>. The other machines are reached from that one.</p>
<pre>ssh %s@%s
Password: %s</pre>
<p><b>Windows (RDP).</b> Forward a port through the jump box, then point an RDP client at it:</p>
<pre>ssh -L 50000:%s.&lt;host&gt;:3389 %s@%s
RDP client: localhost:50000</pre>
%s
%s
<p><b>Accounts.</b> The list of every login the IT department knows about, with its password, is attached to the announcement (<code>player-credentials.txt</code>); it does not say which machine each belongs to.
The company brief and the staff roster are attached too. The jump box login is not on that list.</p>
<p>Assume the attackers have the same list.</p></section>""" % (
        "Bring WireGuard up first (below). " if VPN else "", PREFIX, E(PLAYER), E(JUMP), E(player_password()), PREFIX, E(PLAYER), E(JUMP),
        note("The jump box is deliberately minimal: no scanning tools, no sudo for players, and it reaches only your own team's network. Whatever you need beyond that comes from the machines you defend."),
        vpn))
    # 5 network ---------------------------------------------------------------------------------------------------------
    rows = [[E(b["label"]), E(b["os"].capitalize() if b["os"] != "linux" else "Linux"), E(", ".join(p.split(":")[1] for p in b["ports"].split(",") if ":" in p))] for b in bl]
    exp = {"DNSCheck": "Answers a lookup of the company's web name with a correct address, from the DNS server itself.",
           "HTTPCheck": "Serves the site's pages from its database with no error code; the page content must be the real one, not a placeholder.",
           "MYSQLCheck": "Accepts the site's database login and returns the right rows.",
           "SMBCheck": "Accepts the share login and serves the file that belongs in the share, exactly as it is.",
           "SMTPCheck": "Accepts mail for the company mailbox.", "IMAPCheck": "Lets the mailbox login in and read the message the check sent.",
           "TCPCheck": "Accepts a connection on its service port."}
    exprows = [[E(NICE.get(v["name"], v["name"])), E(exp.get(v.get("check_name", ""), ""))] for v in svcs]
    sec.append("""<section id=s5><h2><span class=n>5</span>&nbsp;&nbsp;Competition Network Information</h2>
%s<h3>5.1&nbsp;&nbsp;Machines</h3>
<p>These are the machines on your network, <b>%s.0/24</b>. Your team is responsible for auditing every host on it. The machines are named but not numbered: mapping the network is part of the job.</p>%s
<h3>5.2&nbsp;&nbsp;Service expectations</h3>
<p>What each check needs in order to pass. The list is not exhaustive; a check may test more than is written here.</p>%s
<h3>5.3&nbsp;&nbsp;Off-limits and supporting infrastructure</h3>
<p>The jump box and the supporting infrastructure are not managed by Blue Team and must not be interfered with or blocked. The supporting infrastructure occupies <b>10.0.20.0/24</b>, the white subnet, and includes the scoring engine and the Help Desk.</p><ul>
<li>Scoreboard, Service Status and Inject Portal: <code>https://%s</code> (accept the certificate warning).</li>
<li>Help Desk: <code>http://%s:8080</code>. Without the VPN, tunnel it first with <code>ssh -L 8080:%s:8080 %s@%s</code> and open <code>http://localhost:8080</code>.</li>%s</ul>
<p>Scoring checks arrive from <code>%s</code>. Blocking that address, or the white subnet, makes every service fail and can cut you off from the event.</p></section>""" % (
        teamnote(), PREFIX, table(["Hostname", "System", "Services"], rows, "Table 3: Machines on the Blue Network"),
        table(["Service", "What it must do"], exprows, "Table 4: Service expectations", "wide"),
        E(SC_PUB), E(SC_PRIV), E(SC_PRIV), E(PLAYER), E(JUMP),
        ("<li>Spectator view: <code>%s</code>, read-only and delayed.</li>" % E(SPECT)) if SPECT else "", E(SC_PRIV)))
    # 6 communication ---------------------------------------------------------------------------------------------------
    sec.append("""<section id=s6 class=flow><h2><span class=n>6</span>&nbsp;&nbsp;Communication and Reporting</h2>
<h3>6.1&nbsp;&nbsp;Who to talk to</h3>
<table class=wide><thead><tr><th>You need</th><th>Use</th></tr></thead><tbody>
<tr><td>A scoring password applied</td><td>Help Desk, a scoring credential ticket.</td></tr>
<tr><td>Back in to a machine</td><td>Help Desk, an access-recovery ticket.</td></tr>
<tr><td>A ruling on a rule, or to report a problem with the range itself</td><td>The White Team, in the event's Discord channel. Your Captain asks; everyone reads.</td></tr>
<tr><td>A late teammate connected</td><td>The White Team, by direct message: it issues one VPN config per player.</td></tr>
<tr><td>To hand in an inject or a report</td><td>The injects portal on the scoreboard.</td></tr></tbody></table>
<p>Do not post passwords, VPN files or the jump box login in a shared channel.</p>
<h3>6.2&nbsp;&nbsp;What to document</h3>
<p>The company expects its IT team to write things down as it goes, and your injects and reports draw on it. Keep one shared log, with the time of each entry:</p><ul>
<li>what you found, on which machine, and how you found it;</li>
<li>what you changed, and the old value if you can say what it was;</li>
<li>every password you changed, and whether the Help Desk has the new one;</li>
<li>anything that looks wrong but that you have not touched yet;</li>
<li>screenshots or command output for anything you may want to report.</li></ul>
<p>A log entry can be as short as this:</p>
<pre>14:20  web   found an extra admin account (name); disabled it; old state noted in the log
14:35  web   changed the site's database password; sent it to the Help Desk (ticket open)</pre>
<h3>6.3&nbsp;&nbsp;Reports</h3>
<p>When you find evidence of an intrusion, write it up as soon as you have the facts, while they are fresh. For each incident give:</p><ol>
<li>the machine and account involved, and the time it started and stopped, with the evidence for each;</li>
<li>how it got in, what it did, and whether it left anything behind to come back by;</li>
<li>what you did about it and what effect it had on the business;</li>
<li>screenshots or command output that support all of the above.</li></ol>
<p>A report that is accurate and specific scores better than a long one that guesses. Say what you know and what you do not. Reports go in through the injects portal, one per incident, and a report that covers several incidents says so clearly.</p>
<h3>6.4&nbsp;&nbsp;If something goes wrong</h3><ul>
<li><b>You are locked out.</b> Open an access-recovery ticket (section 3.5). Do not wait.</li>
<li><b>A service will not come back.</b> Check what changed and when, in your log, before you change anything else.</li>
<li><b>The range itself looks broken</b> (the scoreboard, the Help Desk or the VPN). Tell the White Team in the Discord channel and say what you saw. Do not try to fix it.</li>
<li><b>You think you broke a rule.</b> Tell the White Team at once, through your Captain, and say what happened.</li></ul></section>""")
    # 7 quick start -----------------------------------------------------------------------------------------------------
    sec.append("""<section id=s7 class=flow style='break-inside:avoid'><h2><span class=n>7</span>&nbsp;&nbsp;Quick Start</h2>
<p>Before hands on keyboard:</p><ul class=check>
<li>Connect to the jump box%s and reach <code>%s.5</code>.</li><li>Open the scoreboard and the Help Desk; confirm your team's login works on both.</li>
<li>Read the company brief and the staff roster, and compare them with the credential list.</li><li>Name your Captain and Co-Captain; tell the White Team.</li>
<li>Start the shared log.</li></ul>
<p>In the first hour:</p><ul class=check>
<li>Map the network and list every machine, service and account you find.</li><li>Confirm every scored service is green, and note which login each check uses.</li>
<li>Change the passwords the credential list shows, starting with administrators, and send each scoring password to the Help Desk.</li>
<li>Compare accounts and admin rights with the company brief's policy; write down what does not match before you change it.</li>
<li>Back up anything you are about to change.</li></ul>
<p>Throughout:</p><ul class=check><li>Watch the scoreboard after every change.</li><li>Check your inject list.</li><li>Write down what you do.</li></ul></section>""" % (" or the VPN" if VPN else "", PREFIX))
    sec.append("""<section id=s8 class=flow><h2><span class=n>8</span>&nbsp;&nbsp;Questions Teams Ask</h2>
<p>Things that look like faults and are not, and the answers to questions every team asks.</p>
<dl><dt>Why can I not run a scanner from the jump box?</dt><dd>The jump box is deliberately minimal, with no scanning tools and no sudo for players. The machines you defend are yours to use however you need.</dd>
<dt>Why can I not reach another team's network or the jump box's other subnets?</dt><dd>Your access is limited to your own team's network by design. Another team's network is out of bounds, and the range keeps it that way.</dd>
<dt>Why does a status line say the White Team can see my session?</dt><dd>Where coach view is on, command-line sessions on the Linux machines are watched by the White Team, and the line says so. It is a stated rule, not a fault, and the Windows machines may be watched the same way.</dd>
<dt>Why is the spectator view behind the game?</dt><dd>It is deliberately delayed, so nobody can use it to see what is happening now. Do not rely on it, and do not expect it to match the scoreboard.</dd>
<dt>Why did the scoreboard go red when I changed a password?</dt><dd>The scoring engine signs in with a stored password for some services. Send the new one to the Help Desk (section 3.5) and the service scores again from the next round.</dd>
<dt>A machine is not how I expected it to be. Is the range broken?</dt><dd>Ordinary systems are not tidy. Treat anything unexpected as part of the work: find it, fix it and write it down. If you believe the range itself is at fault, ask the White Team before you act.</dd>
<dt>Can I rebuild or reset a machine?</dt><dd>The Help Desk does not rebuild machines. Its recovery restores your way in, not your changes or a broken service, so keep a note of what you change and back up before you do.</dd>
<dt>Can I have help from someone outside the team?</dt><dd>No. Coaches, faculty and former players may not help during the event.</dd></dl>
<h3>8.1&nbsp;&nbsp;Captain's checklist</h3><ul class=check>
<li>Every player has a login for the jump box%s and has tested it.</li><li>The shared log exists and everyone can write to it.</li>
<li>One person owns the Help Desk, one the injects, and everyone knows who.</li>
<li>Passwords you change are recorded and, for scoring logins, sent to the Help Desk.</li>
<li>Nobody is working on a machine they have not told the team about.</li>
<li>Reports and injects go in before their deadlines, not at them.</li></ul></section>""" % (", and the VPN set up" if VPN else ""))
    gl = [("Hands on keyboard", "The start of the event, T0, when Blue may begin work."), ("Inject", "A business task from the Gold Team, graded against a rubric."),
          ("Help Desk", "The ticket system for talking to the Gold Team about the range itself."), ("Jump box", "The machine you connect through to reach your network."),
          ("Scoring round", "One pass of the scoring engine over every scored service."), ("Scored service", "A service with a check that earns points when it passes."),
          ("White subnet", "The network of the event's own systems, 10.0.20.0/24, which is out of scope for Blue and Red."), ("Incident report", "A write-up of an intrusion, graded per host and time frame.")] + [tuple(x) for x in t["glossary_extra"]]
    sec.append("<section id=s9 class=flow style='break-inside:avoid'><h2><span class=n>9</span>&nbsp;&nbsp;Glossary</h2><dl style='column-count:2;column-gap:.4in'>%s</dl></section>" % "".join("<dt>%s</dt><dd>%s</dd>" % (E(a), E(b)) for a, b in sorted(gl)))
    runhead = "%s | %s" % (t["name"], "%s: Blue Team Packet" % t["event"])
    runfoot = t["footer"] or t["name"]
    return ("<!doctype html><meta charset=utf-8><title>%s</title><style>%s</style><div class=rh data-h=\"%s\"></div><div class=rf data-f=\"%s\"></div>%s" % (
        E("%s: Blue Team Packet" % t["name"]), css(t), E(runhead, quote=True), E(runfoot, quote=True), "".join(sec)))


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
    for line in INFO: print("packet: " + line, file=sys.stderr)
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
