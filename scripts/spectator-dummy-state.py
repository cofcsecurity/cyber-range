#!/usr/bin/env python3
"""A dummy spectator state for any number of Blue teams: no boxes, no AWS. For the stress tests and for looking at the page.

    scripts/spectator-dummy-state.py --teams 150 --out DIR [--seed N]      DIR/state.json, to serve with OVERVIEW_DIR=DIR

Teams get mixed networks (full, standard, mini), mixed states (up, degraded, down), scores, long and odd names, and events.
The page has no team limit of its own: the cap lives in blue-teams-max.env (docs/multi-team.md)."""
import argparse, json, os, random, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import addrplan

NETS = {  # network -> (boxes, per box: (id, label, os, kind, ports))
    "full": ["dns", "web", "mysql", "samba", "mail", "mongo", "dc", "fs", "ws1", "ws2"],
    "standard": ["dns", "web", "mysql", "samba", "mail", "mongo", "dc", "ws1"],
    "mini": ["dns", "web", "mysql", "mail", "mongo"],
}
BOX = {"dns": ("DNS", "linux", "server", [(53, "dns")]), "web": ("Web server", "linux", "server", [(80, "http")]),
       "mysql": ("MySQL", "linux", "server", [(3306, "mysql")]), "samba": ("Samba", "linux", "server", [(445, "smb")]),
       "mail": ("Mail", "linux", "server", [(25, "smtp"), (143, "imap"), (80, "webmail")]), "mongo": ("MongoDB", "linux", "server", [(27017, "mongo")]),
       "dc": ("Domain controller", "windows", "server", [(389, "ldap"), (3389, "rdp")]), "fs": ("File server", "windows", "server", [(445, "smb"), (3389, "rdp")]),
       "ws1": ("Workstation 1", "windows", "pc", [(3389, "rdp")]), "ws2": ("Workstation 2", "windows", "pc", [(3389, "rdp")])}
LONG = ["Blue", "The Fabulous Anvil Defence Syndicate of Greater Metropolitan Acmeville", "Ünïcödé Team Ñ", "Team <b>bold</b> & co", "X"]


def make(n, seed=1, now=None, kali=1):
    rnd = random.Random(seed); now = int(now or time.time())
    nodes, services, teams, labels, svc_sc, inj_sc, tot_sc, edges = [], [], [], [], [], [], [], []
    edge = [{"id": "bastion", "label": "Jump box + VPN", "ip": "203.0.113.10", "zone": "edge", "os": "linux", "kind": "gateway", "svcs": [{"port": 22, "name": "ssh", "up": True, "ms": 3}]},
            {"id": "scoring", "label": "Scoring + help desk", "ip": "10.0.20.10", "zone": "white", "os": "linux", "kind": "server", "svcs": [{"port": 443, "name": "scoreboard", "up": True, "ms": 5}]},
            *[{"id": "kali" if i == 1 else "kali%d" % i, "label": "Kali (red toolkit)" if i == 1 else "Kali %d" % i, "ip": "10.0.30.%d" % (9 + i), "zone": "red", "os": "linux", "kind": "pc", "svcs": [{"port": 22, "name": "ssh", "up": True, "ms": 5}]} for i in range(1, kali + 1)],
            {"id": "caldera", "label": "Caldera + clock", "ip": "10.0.30.20", "zone": "red", "os": "linux", "kind": "server", "svcs": [{"port": 8888, "name": "caldera", "up": True, "ms": 5}]}]
    for b in edge: b.update(up=True, load=0.1, mem=30, uptime="1h", failed=0, rate={}, people=[], conns={}, telemetry=True); nodes.append(b)
    events = []
    for k in range(1, n + 1):
        net = rnd.choice(["full", "standard", "mini"]); name = "Blue" if k == 1 else "Blue%d" % k
        state = rnd.choices(["up", "degraded", "down"], [6, 3, 1])[0]
        passing = tot = 0
        for bid in NETS[net]:
            label, osn, kind, ports = BOX[bid]
            svcs = []
            for po, nm in ports:
                up = state == "up" or (state == "degraded" and rnd.random() < .6)
                svcs.append({"port": po, "name": nm, "up": up, "ms": rnd.randint(2, 90) if up else None})
                services.append({"team": name, "name": "%s %s" % (label, nm), "passing": up, "host": bid}); tot += 1; passing += up
            nid = bid if k == 1 else "%s-t%d" % (bid, k)
            up_box = any(s["up"] for s in svcs)
            j = rnd.randint(1, kali)   # which Kali box this red login came from (red<j> lives on Kali j)
            ppl = [{"user": "red%d" % j if kali > 1 else "red", "from": "Kali" if j == 1 else "Kali %d" % j, "ip": "10.0.30.%d" % (9 + j), "role": "red"}] if up_box and rnd.random() < (.04 if n > 10 else .2) else []
            nodes.append({"id": nid, "label": label, "ip": "%s.%d" % (addrplan.prefix(k), 5 + len(nodes) % 90), "zone": "blue", "os": osn, "kind": kind, "up": up_box, "svcs": svcs,
                          "load": round(rnd.random(), 2), "mem": rnd.randint(10, 90), "uptime": "2h", "failed": 0, "rate": {}, "people": ppl, "conns": {}, "telemetry": True, "team": str(k)})
        players = rnd.choice([2, 4, 6, 8]); load = len(NETS[net]) / players / 1.25
        teams.append({"team": str(k), "name": name, "people": players, "network": net, "boxes": len(NETS[net]), "level": "Easy" if load < .8 else "Even" if load <= 1.25 else "Hard",
                      "pressure": round(load, 2), "cadence_min": 20, "services": tot, "passing": passing})
        labels.append(name); s = rnd.randint(0, 4000); i = rnd.randint(0, 800)
        svc_sc.append(s); inj_sc.append(i); tot_sc.append(s + i)
        if state != "up" and len(events) < 60: events.append({"ts": now - rnd.randint(1, 600), "kind": "down", "box": "web" if k == 1 else "web-t%d" % k, "text": "%s Web server DOWN" % name})
    events.sort(key=lambda e: e["ts"])
    return {"ts": now, "title": "Range overview", "round": {"number": 42, "engine_paused": False},
            "score": {"labels": labels, "service": svc_sc, "inject": inj_sc, "total": tot_sc},
            "services": services, "nodes": nodes, "edges": edges, "teams": teams, "vpn": {}, "events": events, "snaps": {}, "snap_why": {}, "telemetry_age": 5, "delay": 300, "motion_default": "still"}


if __name__ == "__main__":
    ap = argparse.ArgumentParser(); ap.add_argument("--teams", type=int, default=6); ap.add_argument("--out", required=True); ap.add_argument("--seed", type=int, default=1); ap.add_argument("--kali", type=int, default=1)
    a = ap.parse_args(); os.makedirs(a.out, exist_ok=True)
    s = make(a.teams, a.seed, kali=a.kali)
    open(os.path.join(a.out, "state.json"), "w").write(json.dumps(s)); print("%d teams, %d nodes, %d bytes" % (a.teams, len(s["nodes"]), len(json.dumps(s))))
