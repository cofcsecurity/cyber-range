#!/usr/bin/env python3
"""Spectator overview: the traffic view (optional, ENABLE_SPECTATOR_TRAFFIC).

Where it comes from: VPC Flow Logs (spectator-traffic.tf) deliver one line per connection per minute to a
CloudWatch log group. AWS records them outside the boxes, so nothing runs on a Blue box, nothing appears on
the wire and no player can see or stop it. A flow log line holds addresses, ports, protocol, packet and byte
counts and whether the security group let it through. It never holds what was said.
https://docs.aws.amazon.com/vpc/latest/userguide/flow-log-records.html

The collector reads the group once a minute (summarize(fetch(...))) and turns the lines into a short list of
conversations: who talks to whom, on which service, and roughly what it is ("SSH from Red", "Scoring check",
"Caldera beacon", "Port scan"). Every address is replaced by a box name or a network name, and a port
that is not a well-known service is shown as "other port", so a planted backdoor's port number is never
shown. The window it reads always ends at least the spectator delay ago.
"""
import ipaddress, time

# the log format spectator-traffic.tf asks for: one record per line, space separated
FIELDS = ("flow-direction", "srcaddr", "dstaddr", "srcport", "dstport", "protocol", "packets", "bytes", "start", "end", "action", "tcp-flags")
LOG_FORMAT = " ".join("${%s}" % f for f in FIELDS)

# well-known services (port -> name). A port not here, and not named in the setup's box list, is "other port".
KNOWN = {21: "ftp", 22: "ssh", 23: "telnet", 25: "smtp", 53: "dns", 80: "http", 88: "kerberos", 110: "pop3",
         123: "ntp", 135: "rpc", 137: "netbios", 138: "netbios", 139: "netbios", 143: "imap", 389: "ldap",
         443: "https", 445: "smb", 464: "kerberos", 465: "smtps", 587: "smtp", 636: "ldaps", 993: "imaps",
         995: "pop3s", 1433: "mssql", 3268: "ldap", 3306: "mysql", 3389: "rdp", 5432: "postgres",
         5985: "winrm", 5986: "winrm", 8080: "http", 8443: "https", 27017: "mongo", 51820: "wireguard"}
PROTO = {6: "tcp", 17: "udp", 1: "icmp"}
# a network name for an address that is in the range but not a box on the map
NETS = [(ipaddress.ip_network("10.0.0.0/24"), "edge", "Edge network"), (ipaddress.ip_network("10.0.10.0/24"), "blue", "Blue network"),
        # Blue teams 2-10 (docs/multi-team.md): 10.0.11.0/24 ... ; teams 11 and up are one /24 each in the blue supernet (docs/scale-plan.md)
        *[(ipaddress.ip_network("10.0.%d.0/24" % (9 + k)), "blue", "Blue team %d network" % k) for k in range(2, 11)],
        (ipaddress.ip_network("10.16.0.0/12"), "blue", "Blue team network"),
        (ipaddress.ip_network("10.0.20.0/24"), "white", "White network"), (ipaddress.ip_network("10.0.30.0/24"), "red", "Red network")]
RANGE = (ipaddress.ip_network("10.0.0.0/16"), ipaddress.ip_network("10.16.0.0/12"))
AWS_DNS = "10.0.0.2"           # the VPC resolver: every box's lookups, nothing to watch
SCAN_PORTS = 15                # one source touching this many ports on one box in the window is a scan
CALDERA_PORTS = (8888, 7010, 7011, 7012)
KEEP = 40                      # rows kept in state.json (the page shows the first few; a box's detail filters them)


def parse(line):
    """One flow log line -> dict, or None for a line to skip (egress copy, NODATA, malformed)."""
    f = line.split()
    if len(f) != len(FIELDS) or f[0] != "ingress":
        # each packet between two boxes is logged leaving one and arriving at the other: count arrivals only
        return None
    try:
        return {"src": f[1], "dst": f[2], "sport": int(f[3]), "dport": int(f[4]), "proto": int(f[5]),
                "packets": int(f[6]), "bytes": int(f[7]), "start": int(f[8]), "end": int(f[9]),
                "action": f[10], "flags": int(f[11]) if f[11].isdigit() else 0}
    except ValueError:
        return None


def fetch(logs, group, start, end, max_pages=10):
    """Flow log lines whose capture window overlaps [start, end] (unix seconds). At most max_pages calls of
    FilterLogEvents (10,000 lines each): the view is a sample of a busy minute, not an audit log."""
    out, token, pages = [], None, 0
    # CloudWatch stamps a record near its capture window; read a little past it so late stamps are kept,
    # then keep only records whose own window overlaps
    kw = {"logGroupName": group, "startTime": (start - 60) * 1000, "endTime": (end + 120) * 1000, "filterPattern": "ingress"}
    while pages < max_pages:
        r = logs.filter_log_events(**kw, **({"nextToken": token} if token else {}))
        pages += 1
        for e in r.get("events", []):
            rec = parse(e.get("message", ""))
            if rec and rec["end"] >= start and rec["start"] <= end:
                out.append(rec)
        token = r.get("nextToken")
        if not token:
            break
    return out


class Names:
    """Address -> (id, label, zone) for the spectator: a box on the map, else a network name, else None
    (outside the range: AWS endpoints, package mirrors, a player's own address. Never shown)."""
    def __init__(self, boxes, bastion_ip=None):
        self.ip = {}
        self.ports = {}
        for bid, label, ip, zone, osn, kind, ports in boxes:
            ip = ip or bastion_ip
            if ip:
                self.ip[ip] = (bid, label, zone)
                for po, nm in ports:
                    self.ports[(ip, po)] = nm

    def who(self, addr):
        if addr in self.ip:
            return self.ip[addr]
        if addr == AWS_DNS:
            return None
        try:
            a = ipaddress.ip_address(addr)
        except ValueError:
            return None
        if not any(a in r for r in RANGE):
            return None
        for net, zone, label in NETS:
            if a in net:
                return ("net-" + zone, label, zone)
        return None

    def service(self, addr, port):
        """A name for a port on that address, or None when it is not a known service."""
        return self.ports.get((addr, port)) or KNOWN.get(port)


def side(rec, names):
    """Which end is the server: the one on a known service port, else the lower port. -> (client, server, port)"""
    s, d = rec["src"], rec["dst"]
    if rec["proto"] == 1:
        return (s, d, None) if s <= d else (d, s, None)
    if names.service(d, rec["dport"]):
        return s, d, rec["dport"]
    if names.service(s, rec["sport"]):
        return d, s, rec["sport"]
    return (s, d, rec["dport"]) if rec["dport"] <= rec["sport"] else (d, s, rec["sport"])


def what(client, server, svc, port):
    """Roughly what the conversation is, in a spectator's words, and its kind (the colour on the page)."""
    cz, sz = client[2], server[2]
    if client[0] == "scoring" or (cz == "white" and sz in ("blue", "edge")):
        return "Scoring check", "white"
    if sz == "red" and port in CALDERA_PORTS and cz in ("blue", "edge"):
        return "Caldera beacon", "red"
    if cz == "red":
        return "from Red", "red"
    if sz == "red":
        return "to Red", "red"
    if cz == "edge":
        return "player session", "edge"
    if cz == "blue" and sz == "blue":
        return "inside Blue", "blue"
    return "", "other"


def summarize(records, boxes, bastion_ip=None, start=None, end=None, now=None):
    """Flow records -> the traffic block of state.json: a capped, sorted list of conversations."""
    names = Names(boxes, bastion_ip)
    conv, ports = {}, {}
    total_p = total_b = 0
    for r in records:
        proto = PROTO.get(r["proto"])
        if not proto:
            continue
        c_ip, s_ip, port = side(r, names)
        client, server = names.who(c_ip), names.who(s_ip)
        if not client or not server or client[0] == server[0]:
            continue
        svc = "ping" if proto == "icmp" else names.service(s_ip, port) or "other port"
        key = (client[0], server[0], svc, proto)
        c = conv.get(key)
        if not c:
            note, kind = what(client, server, svc, port)
            c = conv[key] = {"from": client[0], "from_label": client[1], "from_zone": client[2],
                             "to": server[0], "to_label": server[1], "to_zone": server[2],
                             "service": svc, "proto": proto, "port": port if svc not in ("other port", "ping") else None,
                             "what": note, "kind": kind, "packets": 0, "bytes": 0, "blocked": 0, "flows": 0}
        c["packets"] += r["packets"]; c["bytes"] += r["bytes"]; c["flows"] += 1
        if r["action"] == "REJECT":
            c["blocked"] += r["packets"]
        total_p += r["packets"]; total_b += r["bytes"]
        if proto != "icmp" and c_ip == r["src"]:   # the ports the client knocked on
            ports.setdefault((client[0], server[0]), set()).add(port)
    # a scan: many ports from one source to one box in the window. One row, not hundreds.
    rows = []
    scans = {k for k, p in ports.items() if len(p) >= SCAN_PORTS}
    merged = {}
    for key, c in conv.items():
        pair = (c["from"], c["to"])
        if pair in scans:
            m = merged.get(pair)
            if not m:
                m = merged[pair] = dict(c, service="port scan", port=None, proto="tcp", what=what((c["from"], c["from_label"], c["from_zone"]), (c["to"], c["to_label"], c["to_zone"]), "", None)[0],
                                        kind="red" if c["from_zone"] == "red" else c["kind"], packets=0, bytes=0, blocked=0, flows=0,
                                        ports=len(ports[pair]))
            for k in ("packets", "bytes", "blocked", "flows"):
                m[k] += c[k]
        else:
            rows.append(c)
    rows += merged.values()
    # every box's own totals, before the cap: a box whose rows were cut still says how busy it was
    per = {}
    for c in rows:
        for me, other in ((c["from"], c["to"]), (c["to"], c["from"])):
            b = per.setdefault(me, {"packets": 0, "bytes": 0, "peers": set()})
            b["packets"] += c["packets"]; b["bytes"] += c["bytes"]; b["peers"].add(other)
    per = {k: {"packets": v["packets"], "bytes": v["bytes"], "peers": len(v["peers"])} for k, v in per.items()}
    # Red's moves first (what spectators came for), then by volume
    rows.sort(key=lambda c: (c["kind"] != "red", -c["bytes"]))
    return {"ts": int(now or time.time()), "from": start, "to": end, "rows": rows[:KEEP], "more": max(0, len(rows) - KEEP),
            "packets": total_p, "bytes": total_b, "boxes": per}
