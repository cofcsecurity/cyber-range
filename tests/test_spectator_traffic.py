"""The spectator traffic view (scoring/overview/traffic.py): flow log lines become a short, named list of
conversations. No addresses outside the range, no unknown port numbers, nothing newer than the delay."""
import json
import os
import re

import pytest

from conftest import REPO, load

BOXES = [
    ("bastion", "Jump box + VPN", None, "edge", "linux", "gateway", [(22, "ssh")]),
    ("scoring", "Scoring + help desk", "10.0.20.10", "white", "linux", "server", [(443, "scoreboard")]),
    ("kali", "Kali (red toolkit)", "10.0.30.10", "red", "linux", "pc", [(22, "ssh")]),
    ("caldera", "Caldera + clock", "10.0.30.20", "red", "linux", "server", [(8888, "caldera")]),
    ("web", "Web server", "10.0.10.10", "blue", "linux", "server", [(80, "http")]),
    ("mysql", "MySQL", "10.0.10.20", "blue", "linux", "server", [(3306, "mysql")]),
]
BASTION = "10.0.0.37"


@pytest.fixture
def tr():
    return load("scoring/overview/traffic.py", "overview_traffic")


def line(src, dst, sport, dport, proto=6, packets=10, nbytes=1000, start=1000, end=1060, action="ACCEPT", direction="ingress"):
    return "%s %s %s %d %d %d %d %d %d %d %s 2" % (direction, src, dst, sport, dport, proto, packets, nbytes, start, end, action)


def summarize(tr, lines, **kw):
    recs = [r for r in (tr.parse(l) for l in lines) if r]
    return tr.summarize(recs, BOXES, BASTION, 1000, 1120, now=5000, **kw)


def test_terraform_log_format_matches_the_parser(tr):
    tf = open(os.path.join(REPO, "spectator-traffic.tf")).read()
    fmt = re.search(r'flow_log_format = "([^"]+)"', tf).group(1).replace("$${", "${")
    assert fmt == tr.LOG_FORMAT


def test_only_arrivals_are_counted(tr):
    assert tr.parse(line("10.0.30.10", "10.0.10.10", 40000, 22, direction="egress")) is None
    assert tr.parse("ingress - - - - - - - 1000 1060 NODATA -") is None
    r = tr.parse(line("10.0.30.10", "10.0.10.10", 40000, 22))
    assert r["src"] == "10.0.30.10" and r["dport"] == 22 and r["action"] == "ACCEPT"


def test_both_directions_make_one_conversation_named_by_box(tr):
    t = summarize(tr, [line("10.0.30.10", "10.0.10.10", 40000, 22, nbytes=3000),
                       line("10.0.10.10", "10.0.30.10", 22, 40000, nbytes=9000)])
    assert len(t["rows"]) == 1
    c = t["rows"][0]
    assert (c["from"], c["to"], c["service"], c["port"]) == ("kali", "web", "ssh", 22)
    assert c["what"] == "from Red" and c["kind"] == "red" and c["bytes"] == 12000


def test_labels(tr):
    t = summarize(tr, [line("10.0.20.10", "10.0.10.10", 50000, 80),                    # the scoring engine
                       line("10.0.10.10", "10.0.30.20", 41000, 8888),                  # an agent calling home
                       line(BASTION, "10.0.10.20", 42000, 3306),                       # a player through the jump box
                       line("10.0.10.10", "10.0.10.20", 43000, 3306)])                 # web to its database
    what = {(c["from"], c["to"]): (c["what"], c["kind"]) for c in t["rows"]}
    assert what[("scoring", "web")] == ("Scoring check", "white")
    assert what[("web", "caldera")] == ("Caldera beacon", "red")
    assert what[("bastion", "mysql")] == ("player session", "edge")
    assert what[("web", "mysql")] == ("inside Blue", "blue")
    assert t["rows"][0]["kind"] == "red"          # Red's moves come first


def test_outside_addresses_and_the_aws_resolver_are_never_shown(tr):
    t = summarize(tr, [line("203.0.113.9", "10.0.10.10", 50000, 80),       # a player's own address
                       line("10.0.10.10", "10.0.0.2", 50001, 53, proto=17),  # the VPC resolver
                       line("10.0.10.10", "52.94.1.1", 50002, 443)])         # an AWS endpoint
    assert t["rows"] == []
    blob = json.dumps(summarize(tr, [line("10.0.10.99", "10.0.10.10", 50000, 80)]))
    assert "10.0." not in blob and "Blue network" in blob     # an unlisted host gets its network's name


def test_unknown_ports_are_not_shown(tr):
    # a planted listener on an odd port: spectators see that something talked, not which port to look at
    t = summarize(tr, [line("10.0.30.10", "10.0.10.10", 40000, 31337)])
    c = t["rows"][0]
    assert c["service"] == "other port" and c["port"] is None
    assert "31337" not in json.dumps(t)


def test_a_scan_is_one_row(tr):
    lines = [line("10.0.30.10", "10.0.10.10", 40000, p, packets=1, nbytes=60, action="REJECT") for p in range(1, 400)]
    t = summarize(tr, lines)
    assert len(t["rows"]) == 1
    c = t["rows"][0]
    assert c["service"] == "port scan" and c["what"] == "from Red" and c["ports"] == 399 and c["blocked"] == c["packets"] == 399
    assert not re.search(r'"port": \d', json.dumps(t))


def test_rows_are_capped(tr):
    lines = [line("10.0.10.%d" % (100 + i), "10.0.10.10", 40000, 80) for i in range(60)]
    t = summarize(tr, lines)
    assert len(t["rows"]) == 1          # every unlisted Blue host shares one name: one conversation
    boxes = BOXES + [("h%d" % i, "Host %d" % i, "10.0.10.%d" % (100 + i), "blue", "linux", "pc", []) for i in range(60)]
    recs = [tr.parse(l) for l in lines]
    t = tr.summarize(recs, boxes, BASTION, 1000, 1120, now=5000)
    assert len(t["rows"]) == tr.KEEP and t["more"] == 60 - tr.KEEP


class FakeLogs:
    def __init__(self, pages):
        self.pages, self.calls = pages, []

    def filter_log_events(self, **kw):
        self.calls.append(kw)
        i = len(self.calls) - 1
        return {"events": [{"message": m} for m in self.pages[i]], **({"nextToken": "t%d" % i} if i + 1 < len(self.pages) else {})}


def test_fetch_keeps_only_the_window_and_stops_at_the_page_limit(tr):
    inside, late = line("10.0.30.10", "10.0.10.10", 40000, 22, start=1050, end=1110), line("10.0.30.10", "10.0.10.10", 40000, 22, start=1200, end=1260)
    logs = FakeLogs([[inside, late]] * 20)
    recs = tr.fetch(logs, "/cyber-range/spectator-traffic", 1000, 1120, max_pages=3)
    assert len(logs.calls) == 3 and len(recs) == 3
    assert logs.calls[0]["filterPattern"] == "ingress" and "nextToken" not in logs.calls[0] and logs.calls[1]["nextToken"] == "t0"


def test_collector_reads_the_window_ending_at_least_the_delay_ago(monkeypatch):
    monkeypatch.setenv("SPECTATOR_DELAY_SEC", "600")
    monkeypatch.setenv("TRAFFIC_LAG_SEC", "420")
    col = load("scoring/overview/collector.py", "overview_collector_t")
    assert col.TRAFFIC_GROUP == ""                  # off unless the build made a group
    src = open(os.path.join(REPO, "scoring/overview/collector.py")).read()
    assert "max(DELAY_SEC, TRAFFIC_LAG_SEC)" in src and 'traffic["to"] <= shown["ts"]' in src


def test_option_is_off_by_default_and_needs_the_spectator():
    row = next(l for l in open(os.path.join(REPO, "scripts/range-options.tsv")) if l.startswith("ENABLE_SPECTATOR_TRAFFIC|"))
    f = row.rstrip("\n").split("|")
    assert f[1] == "0" and f[4] == "ENABLE_SPECTATOR"
    tf = open(os.path.join(REPO, "variables.tf")).read()
    assert re.search(r'variable "spectator_traffic" \{[^}]*default\s*=\s*false', tf)


def test_every_box_keeps_its_totals_past_the_cap(tr):
    boxes = BOXES + [("h%d" % i, "Host %d" % i, "10.0.10.%d" % (100 + i), "blue", "linux", "pc", []) for i in range(60)]
    lines = [line("10.0.10.%d" % (100 + i), "10.0.10.10", 40000, 80, nbytes=1000 + i) for i in range(60)]
    t = tr.summarize([tr.parse(l) for l in lines], boxes, BASTION, 1000, 1120, now=5000)
    assert t["boxes"]["h0"] == {"packets": 10, "bytes": 1000, "peers": 1}     # the quietest, cut from the rows
    assert not any(c["from"] == "h0" for c in t["rows"])
    assert t["boxes"]["web"]["peers"] == 60


def test_page_says_why_a_box_has_no_traffic():
    html = open(os.path.join(REPO, "scoring/overview/static/index.html")).read()
    for words in ("Not observable yet", "Not observable from here", "No traffic captured for this box",
                  "quieter than the conversations kept", "Open connections at its last health check"):
        assert words in html


def test_collector_tells_the_page_when_traffic_is_waiting_or_failing():
    src = open(os.path.join(REPO, "scoring/overview/collector.py")).read()
    assert '"waiting": not traffic_err' in src and "error=traffic_err" in src
