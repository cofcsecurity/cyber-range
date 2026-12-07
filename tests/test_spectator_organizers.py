"""The organizers' live view and health page (docs/spectator-plan.md, stage 7): a separate copy of the app, on
loopback only, behind a password made for it alone; the public app never has its routes or reads its files."""
import base64
import json
import os
import re

import pytest
from werkzeug.security import generate_password_hash

from conftest import REPO, load

PASSWORD = "test-only-" + os.urandom(6).hex()     # made up per run; never a real one
_n = [0]


def make_app(tmp_path, monkeypatch, organizers, with_hash=True):
    data, org = tmp_path / "data", tmp_path / "org"
    data.mkdir(exist_ok=True); org.mkdir(exist_ok=True)
    (data / "state.json").write_text(json.dumps({"ts": 1000, "delay": 300, "nodes": [], "snaps": {"web": 990}}))
    (org / "live.json").write_text(json.dumps({"ts": 1300, "delay": 0, "organizer": True, "nodes": [], "snaps": {"web": 1290}}))
    (org / "health.json").write_text(json.dumps({"ts": 1300, "sources": {}, "boxes": []}))
    h = tmp_path / "organizers.hash"
    if with_hash:
        h.write_text(generate_password_hash(PASSWORD))
    monkeypatch.setenv("OVERVIEW_DIR", str(data)); monkeypatch.setenv("OVERVIEW_ORG_DIR", str(org))
    monkeypatch.setenv("OVERVIEW_ORG_HASH", str(h))
    if organizers:
        monkeypatch.setenv("OVERVIEW_ORGANIZERS", "1")
    else:
        monkeypatch.delenv("OVERVIEW_ORGANIZERS", raising=False)
    _n[0] += 1
    app = load("scoring/overview/app.py", "overview_app_org%d" % _n[0]).app
    app.config["TESTING"] = True
    return app.test_client(), data


def auth(user="organizers", pw=PASSWORD):
    return {"Authorization": "Basic " + base64.b64encode(("%s:%s" % (user, pw)).encode()).decode()}


# ---- the public app is unchanged ---------------------------------------------------------------------

def test_public_app_has_no_organizer_routes_and_never_reads_the_live_file(tmp_path, monkeypatch):
    c, _ = make_app(tmp_path, monkeypatch, organizers=False)
    assert c.get("/api/state").get_json()["ts"] == 1000                # the delayed picture, not live.json
    assert c.get("/health").status_code == 404 and c.get("/api/health").status_code == 404
    assert c.get("/api/state", headers=auth()).get_json()["ts"] == 1000  # a password changes nothing here
    assert c.get("/api/feed").get_json()["upto"] == 1000


# ---- the organizers' copy ----------------------------------------------------------------------------

def test_organizer_copy_needs_the_password(tmp_path, monkeypatch):
    c, _ = make_app(tmp_path, monkeypatch, organizers=True)
    r = c.get("/api/state")
    assert r.status_code == 401 and r.headers["WWW-Authenticate"].startswith("Basic realm=")
    assert c.get("/api/state", headers=auth(pw="wrong")).status_code == 401
    assert c.get("/api/state", headers=auth(user="gold1")).status_code == 401   # only user "organizers"
    for path in ("/", "/health", "/api/health", "/summary", "/api/feed", "/api/story"):
        assert c.get(path).status_code == 401, path


def test_organizer_copy_serves_live_data(tmp_path, monkeypatch):
    c, data = make_app(tmp_path, monkeypatch, organizers=True)
    s = c.get("/api/state", headers=auth()).get_json()
    assert s["ts"] == 1300 and s["organizer"] and s["delay"] == 0
    assert c.get("/api/feed", headers=auth()).get_json()["upto"] == 1300
    assert c.get("/api/health", headers=auth()).get_json()["ts"] == 1300
    assert c.get("/health", headers=auth()).status_code == 200
    (data / "snap-web-1290.png").write_bytes(b"\x89PNG\r\n\x1a\n")
    (data / "snap-web-990.png").write_bytes(b"\x89PNG\r\n\x1a\n")
    assert c.get("/api/snapshot/web/1290", headers=auth()).status_code == 200   # the live picture
    assert c.get("/api/snapshot/web/990", headers=auth()).status_code == 404    # only the one live.json names


def test_not_set_up_without_a_hash(tmp_path, monkeypatch):
    c, _ = make_app(tmp_path, monkeypatch, organizers=True, with_hash=False)
    r = c.get("/api/state", headers=auth())
    assert r.status_code == 503 and b"no password" in r.data


def test_wrong_passwords_lock_everyone_out_for_a_while(tmp_path, monkeypatch):
    c, _ = make_app(tmp_path, monkeypatch, organizers=True)
    for _ in range(10):
        assert c.get("/api/state", headers=auth(pw="guess")).status_code == 401
    r = c.get("/api/state", headers=auth())
    assert r.status_code == 429 and int(r.headers["Retry-After"]) > 200      # even the right password waits
    assert c.get("/api/state").status_code == 429


def test_a_checked_password_is_remembered_not_rechecked(tmp_path, monkeypatch):
    c, _ = make_app(tmp_path, monkeypatch, organizers=True)
    mod = [m for k, m in __import__("sys").modules.items() if k.startswith("overview_app_org")][-1]
    calls = []
    real = mod.check_password_hash
    monkeypatch.setattr(mod, "check_password_hash", lambda h, p: calls.append(1) or real(h, p))
    for _ in range(5):
        assert c.get("/api/state", headers=auth()).status_code == 200
    assert len(calls) == 1


# ---- health ------------------------------------------------------------------------------------------

def test_health_gaps_say_why_a_box_is_not_fully_in_view():
    h = load("scoring/overview/health.py", "health_t")
    node = lambda **k: dict({"id": "web", "label": "Web", "ip": "10.0.10.10", "up": True, "telemetry": True}, **k)
    assert h.gaps(node(), {"web"}, {"web": 5}, {}, {"boxes": {"web": {}}}) == []
    assert h.gaps(node(ip=""), set(), {}, {}, None) == ["no address yet"]
    assert h.gaps(node(up=False), set(), {}, {}, None) == ["down"]
    assert h.gaps(node(telemetry=False), set(), {}, {}, None) == ["no health report (load, people, connections)"]
    assert h.gaps(node(), {"web"}, {}, {"web": "the page did not answer"}, None) == ["no picture: the page did not answer"]
    assert h.gaps(node(), set(), {}, {}, {"boxes": {}}) == ["no traffic captured in the last window"]


def test_health_records_successes_and_errors(tmp_path):
    h = load("scoring/overview/health.py", "health_t2")
    x = h.Health(now=100)
    x.ok("scoring", now=110); x.fail("traffic", RuntimeError("denied " + "x" * 400), now=120)
    (tmp_path / "feed.jsonl").write_text("{}\n")
    r = h.report(x, 130, 2.5, 10, 300, 820, [], set(), {}, {}, None, str(tmp_path))
    assert r["sources"]["scoring"]["ok"] == 110 and r["sources"]["traffic"]["errors"] == 1
    assert len(r["sources"]["traffic"]["error"]) == 200                    # long errors are cut
    assert r["files"] == {"feed.jsonl": 3, "samples.jsonl": None, "state.json": None}
    assert set(r) >= {"ts", "started", "cycle_sec", "cycle_target", "delay", "shown_ts", "boxes"}


# ---- the collector and deploy.sh ---------------------------------------------------------------------

COLLECTOR = open(os.path.join(REPO, "scoring/overview/collector.py")).read()
DEPLOY = open(os.path.join(REPO, "scoring/deploy.sh")).read()


def test_collector_writes_the_live_files_privately_and_scrubbed():
    assert "if os.path.isdir(ORG_DIR):" in COLLECTOR                        # nothing unless deploy made the directory
    assert "os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o640" in COLLECTOR
    assert 'write_private("live.json", rules.scrub(live))' in COLLECTOR
    assert "live = dict(state, delay=0, organizer=True" in COLLECTOR


def test_deploy_keeps_the_organizer_copy_on_loopback_with_its_own_user_and_password():
    unit = DEPLOY[DEPLOY.index("overview-organizers.service >/dev/null <<UNIT"):]
    unit = unit[:unit.index("\nUNIT\n")]
    assert "User=overview-org" in unit and "Environment=OVERVIEW_ORGANIZERS=1" in unit
    assert "-b 127.0.0.1:8091" in unit and "0.0.0.0" not in unit and "-w 1 " in unit
    assert "sudo install -d -o root -g overview-org -m 750 /var/lib/overview-org" in DEPLOY
    assert "chgrp overview-org /etc/overview/organizers.hash && sudo chmod 640 /etc/overview/organizers.hash" in DEPLOY
    assert "OP=$(openssl rand -hex 12)" in DEPLOY
    assert "printf '%s' \"$OP\" | python3 -c" in DEPLOY and "sys.stdin.read()" in DEPLOY   # never on a command line
    assert not re.search(r"usermod[^\n]*-G[^\n]*overview-org overview\b", DEPLOY)          # the public user stays out
    assert "overview-web overview-organizers" in DEPLOY


def test_page_marks_the_live_copy():
    html = open(os.path.join(REPO, "scoring/overview/static/index.html")).read()
    assert 'd.textContent = "Live: organizers only"' in html and "Keep this screen away from players." in html
    assert "${state.organizer ? '<a class=\"rbtn\" href=\"/health\">Overview health</a>' : \"\"}" in html
