"""The spectator overview's collector: the box list, what it reveals about players, and the snapshot sanitizer."""
import glob
import os
import re

import pytest

from conftest import REPO, load


@pytest.fixture
def col(monkeypatch):
    monkeypatch.setenv("OVERVIEW_BOXES", os.path.join(REPO, "setups/acme/overview-boxes.tsv"))
    return load("scoring/overview/collector.py", "overview_collector")


@pytest.mark.parametrize("tsv", sorted(glob.glob(os.path.join(REPO, "setups/*/overview-boxes.tsv"))))
def test_every_setup_box_list_is_valid(tsv):
    ids = set()
    for n, line in enumerate(open(tsv), 1):
        if not line.strip() or line.startswith("#"):
            continue
        f = line.rstrip("\n").split("|")
        assert len(f) == 8, "%s:%d needs 8 fields: id|label|ip|zone|os|kind|ports|snapshot" % (tsv, n)
        bid, label, ip, zone, osn, kind, ports, snap = f
        assert re.fullmatch(r"[a-z0-9][a-z0-9_-]{0,23}", bid), "%s:%d bad id %r" % (tsv, n, bid)
        assert bid not in ids, "%s:%d duplicate id %s" % (tsv, n, bid)
        ids.add(bid)
        assert label and len(label) <= 40
        assert ip == "-" or re.fullmatch(r"10\.\d+\.\d+\.\d+", ip), "%s:%d ip must be a range address or -" % (tsv, n)
        assert zone in ("edge", "white", "red", "blue") and osn in ("linux", "windows") and kind in ("server", "pc", "gateway")
        for pn in ports.split(","):
            po, _, nm = pn.partition(":")
            assert po.isdigit() and nm, "%s:%d port list is port:name,port:name" % (tsv, n)
        assert snap == "-" or snap.startswith("/")


def test_acme_boxes_load(col):
    ids = [b[0] for b in col.BOXES]
    assert len(ids) == 14 and "bastion" in ids and "scoring" in ids
    assert col.RED_BOXES == {"kali", "caldera"}
    assert set(col.SNAPS) == {"web", "mail"}


def test_missing_box_list_falls_back_to_the_white_team_boxes(monkeypatch, tmp_path):
    monkeypatch.setenv("OVERVIEW_BOXES", str(tmp_path / "none.tsv"))
    c = load("scoring/overview/collector.py", "overview_collector")
    assert [b[0] for b in c.BOXES] == ["bastion", "scoring"]


@pytest.mark.parametrize("ip,name", [("10.200.0.2", "blue1"), ("10.200.0.63", "blue62"), ("10.200.0.65", "red1"),
                                     ("10.200.0.129", "gold1"), ("10.0.10.10", None), ("10.200.0.x", None)])
def test_vpn_names_follow_the_vpn_pools(col, ip, name):
    assert col.vpn_name(ip) == name


def test_players_home_addresses_are_never_shown(col):
    assert col.where_from("203.0.113.7", "10.0.0.5") == ("outside", "")
    assert col.where_from("10.0.0.5", "10.0.0.5") == ("via jump box", "10.0.0.5")
    assert col.where_from("10.200.0.66", "10.0.0.5") == ("VPN red2", "10.200.0.66")
    assert col.where_from("10.0.30.10", "10.0.0.5") == ("10.0.30.10", "10.0.30.10")
    assert col.where_from("", "10.0.0.5")[0] == "console"


def test_roles(col):
    assert col.role_of("gold", "pts/0", "10.0.0.5", "web") == "gold"
    assert col.role_of("webdev", "pts/0", "10.200.0.66", "web") == "red"      # red's VPN pool
    assert col.role_of("anyone", "pts/0", "10.0.0.5", "kali") == "red"        # on a red box
    assert col.role_of("webdev", "pts/0", "10.200.0.3", "web") == "blue"


def test_peers_count_online_by_pool(col):
    import time
    now = int(time.time())
    p = col.peers(["10.200.0.2/32,%d,0,0" % now, "10.200.0.66/32,0,0,0", "10.200.0.130/32,%d,0,0" % (now - 600), "junk"])
    assert p["blue"] == [1, 1] and p["red"] == [1, 0] and p["gold"] == [1, 0]
    assert p["online"] == [{"name": "blue1", "ip": "10.200.0.2", "role": "blue"}]


def clean(col, html, monkeypatch, fetched=b""):
    monkeypatch.setattr(col, "http", lambda url, t=6, limit=0: (fetched, "text/css"))
    c = col.Clean("http://10.0.10.10/index.php")
    c.feed(html)
    return "".join(c.out)


def test_snapshots_are_inert(col, monkeypatch):
    out = clean(col, '<h1 onclick="x()">Hi</h1><script>steal()</script><iframe src="//evil"></iframe>'
                     '<form action="/login" method="post"><input name="p" type="password" onfocus="y()">'
                     '<button formaction="/go">Go</button></form><a href="javascript:z()">j</a><a href="/next">n</a>', monkeypatch)
    for bad in ("onclick", "onfocus", "steal", "<script", "<iframe", "action=", "formaction", "javascript:", "/next"):
        assert bad not in out, bad
    assert "<h1>Hi</h1>" in out and "<form" in out and 'href="#"' in out


def test_inlined_css_cannot_close_its_style_tag(col, monkeypatch):
    out = clean(col, '<link rel="stylesheet" href="/s.css">', monkeypatch, b"body{}</style><script>alert(1)</script>")
    # one real end tag: what was inside the CSS stays CSS text, not markup
    assert out.lower().count("</style") == 1 and out.endswith("</style>")
