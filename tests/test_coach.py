"""WHITE TEAM coach view (docs/coach-view.md): one login per team, a coach sees only their own team, delayed by default."""
import base64
import json
import subprocess
import time

import pytest
from werkzeug.security import generate_password_hash

from conftest import REPO, load

BOXES = """web|Web|10.0.10.10|blue|linux|server|80:http|/
web-t2|Web 2|10.0.11.10|blue|linux|server|80:http|/|2
mysql-t2|DB 2|10.0.11.20|blue|linux|server|3306:mysql|-|2
kali|Kali|10.0.30.10|red|linux|server|22:ssh|-
"""


@pytest.fixture
def env(tmp_path, monkeypatch):
    d = {k: tmp_path / k for k in ("data", "org", "coach")}
    for p in d.values(): p.mkdir()
    (tmp_path / "boxes.tsv").write_text(BOXES)
    (tmp_path / "coach.json").write_text(json.dumps({"coach": {"team": "1", "hash": generate_password_hash("pw1")},
                                                     "coach2": {"team": "2", "hash": generate_password_hash("pw2")}}))
    for k, v in (("OVERVIEW_DIR", d["data"]), ("OVERVIEW_ORG_DIR", d["org"]), ("COACH_DIR", d["coach"]),
                 ("OVERVIEW_BOXES", tmp_path / "boxes.tsv"), ("COACH_USERS", tmp_path / "coach.json")):
        monkeypatch.setenv(k, str(v))
    monkeypatch.setenv("COACH_DELAY_SEC", "300")
    app = load("scoring/overview/coach.py", "coach_app").app
    app.config["TESTING"] = True
    return app.test_client(), d


def auth(user, pw):
    return {"Authorization": "Basic " + base64.b64encode(f"{user}:{pw}".encode()).decode()}


def put_shell(d, box, rows):
    (d["coach"] / "shell").mkdir(exist_ok=True)
    (d["coach"] / "shell" / f"{box}.jsonl").write_text("".join(json.dumps(r) + "\n" for r in rows))


def test_needs_a_login(env):
    c, _ = env
    assert c.get("/api/me").status_code == 401
    assert c.get("/api/me", headers=auth("coach", "nope")).status_code == 401


def test_a_coach_sees_only_their_team(env):
    c, _ = env
    me = c.get("/api/me", headers=auth("coach", "pw1")).get_json()
    assert me["team"] == "1" and [b["id"] for b in me["boxes"]] == ["web"] and me["live"] is False
    me2 = c.get("/api/me", headers=auth("coach2", "pw2")).get_json()
    assert [b["id"] for b in me2["boxes"]] == ["web-t2", "mysql-t2"]


def test_another_teams_box_is_a_404(env):
    c, d = env
    put_shell(d, "web-t2", [{"ts": 1, "user": "a", "text": "x"}])
    assert c.get("/api/shell/web-t2", headers=auth("coach", "pw1")).status_code == 404
    assert c.get("/api/shell/kali", headers=auth("coach", "pw1")).status_code == 404
    assert c.get("/api/shell/web-t2", headers=auth("coach2", "pw2")).status_code == 200


def test_delayed_shell_hides_recent_rows(env):
    c, d = env
    now = int(time.time())
    put_shell(d, "web", [{"ts": now - 900, "user": "a", "text": "old"}, {"ts": now - 10, "user": "a", "text": "fresh"}])
    rows = c.get("/api/shell/web", headers=auth("coach", "pw1")).get_json()["rows"]
    assert [r["text"] for r in rows] == ["old"]


def test_live_shell_when_the_coach_delay_is_off(tmp_path, monkeypatch, env):
    monkeypatch.setenv("COACH_DELAY_SEC", "0")
    c = load("scoring/overview/coach.py", "coach_app_live").app.test_client()
    _, d = env
    now = int(time.time())
    put_shell(d, "web", [{"ts": now - 10, "user": "a", "text": "fresh"}])
    assert c.get("/api/me", headers=auth("coach", "pw1")).get_json()["live"] is True
    assert [r["text"] for r in c.get("/api/shell/web", headers=auth("coach", "pw1")).get_json()["rows"]] == ["fresh"]


def test_state_and_snapshots_are_per_team(env):
    c, d = env
    (d["org"] / "coach.json").write_text(json.dumps({"ts": 5, "delay": 300, "nodes": [{"id": "web"}, {"id": "web-t2"}],
                                                      "teams": [{"team": "1", "name": "Blue"}, {"team": "2", "name": "Blue2"}],
                                                      "snaps": {"web": 111, "web-t2": 222}}))
    (d["data"] / "snap-web-111.png").write_bytes(b"\x89PNG a")
    (d["data"] / "snap-web-t2-222.png").write_bytes(b"\x89PNG b")
    s = c.get("/api/state", headers=auth("coach", "pw1")).get_json()
    assert [n["id"] for n in s["nodes"]] == ["web"] and list(s["snaps"]) == ["web"]
    assert c.get("/api/snapshot/web/111", headers=auth("coach", "pw1")).status_code == 200
    assert c.get("/api/snapshot/web-t2/222", headers=auth("coach", "pw1")).status_code == 404
    assert c.get("/api/snapshot/web/999", headers=auth("coach", "pw1")).status_code == 404


def test_read_only(env):
    c, _ = env
    assert c.post("/api/shell/web", headers=auth("coach", "pw1")).status_code == 405


def test_capture_cleans_terminal_output():
    cap = load("scoring/overview/coach_capture.py", "coach_capture")
    assert cap.clean(b"ls\r\nabc\rX\x08Y\r\n\x1b[1mhi\x1b[0m\r\n") == "ls\nY\nhi"
    line = "@@alice:" + base64.b64encode(b"\x1b[31mcat /etc/passwd\r\n").decode()
    assert cap.parse(line + "\n@@bad/name:AAAA\n") == [("alice", "cat /etc/passwd")]


def sel(*args):
    return subprocess.run([REPO + "/scripts/range-select.sh", "--check", *args], capture_output=True, text=True, cwd=REPO).stdout


def test_selector_defaults_keep_today():
    out = sel()
    assert "ENABLE_SPECTATOR_DELAY=1" in out and "ENABLE_COACH=0" in out and "WARN" not in out.split("public spectator")[0]


def test_selector_warns_when_the_public_page_is_live():
    out = sel("--set", "SPECTATOR_DELAY=off")
    assert "WARN\tthe public spectator page is LIVE" in out
    assert "coach views: LIVE" in sel("--set", "COACH=on", "--set", "COACH_DELAY=off")
    assert "coach views: delayed" in sel("--set", "COACH=on")


def test_wrapper_scripts_parse():
    for f in ("provision/whiteteam-shell.sh", "scoring/deploy.sh", "scripts/provision-range.sh"):
        assert subprocess.run(["bash", "-n", REPO + "/" + f]).returncode == 0
