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
ws1|WS 1|10.0.10.50|blue|windows|workstation|3389:rdp|-
ws1-t2|WS 1b|10.0.11.50|blue|windows|workstation|3389:rdp|-|2
kali|Kali|10.0.30.10|red|linux|server|22:ssh|-
"""


@pytest.fixture
def env(tmp_path, monkeypatch):
    d = {k: tmp_path / k for k in ("data", "org", "coach")}
    for p in d.values(): p.mkdir()
    (tmp_path / "boxes.tsv").write_text(BOXES)
    (tmp_path / "coach.json").write_text(json.dumps({"coach": {"team": "1", "hash": generate_password_hash("pw1")},
                                                     "coach2": {"team": "2", "hash": generate_password_hash("pw2")}}))
    for k, v in (("OVERVIEW_DIR", d["data"]), ("OVERVIEW_ORG_DIR", d["org"]), ("OVERVIEW_COACH_FEED", d["org"]), ("COACH_DIR", d["coach"]),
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
    assert me["team"] == "1" and [b["id"] for b in me["boxes"]] == ["web", "ws1"] and me["live"] is False
    me2 = c.get("/api/me", headers=auth("coach2", "pw2")).get_json()
    assert [b["id"] for b in me2["boxes"]] == ["web-t2", "mysql-t2", "ws1-t2"]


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


def test_interactive_is_off_by_default(env):
    c, _ = env
    assert c.get("/api/me", headers=auth("coach", "pw1")).get_json()["interactive"] is False
    assert c.get("/api/sessions/web", headers=auth("coach", "pw1")).status_code == 404


def test_interactive_needs_the_coachs_own_linux_box(tmp_path, monkeypatch, env):
    c0, d = env
    (d["coach"] / "keys").mkdir()
    for b in ("web", "web-t2"): (d["coach"] / "keys" / b).write_text("k")
    monkeypatch.setenv("ENABLE_COACH_INTERACTIVE", "1")
    c = load("scoring/overview/coach.py", "coach_app_inter").app.test_client()
    assert c.get("/api/me", headers=auth("coach", "pw1")).get_json()["interactive"] is True
    assert c.get("/api/sessions/web-t2", headers=auth("coach", "pw1")).status_code == 404     # another team's box
    assert c.get("/api/sessions/kali", headers=auth("coach", "pw1")).status_code == 404      # not a Blue box


def test_vendor_files_are_whitelisted(env):
    c, _ = env
    assert c.get("/vendor/xterm.js", headers=auth("coach", "pw1")).status_code == 200
    assert c.get("/vendor/../coach.py", headers=auth("coach", "pw1")).status_code == 404
    assert c.get("/vendor/xterm-LICENSE.txt", headers=auth("coach", "pw1")).status_code == 404


def test_site_proxy_is_per_team_and_strips_the_login(tmp_path, monkeypatch, env):
    import http.server, threading
    seen = {}

    class Site(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            seen["auth"] = self.headers.get("Authorization"); seen["path"] = self.path
            self.send_response(200); self.send_header("Content-Length", "2"); self.end_headers(); self.wfile.write(b"hi")
        def log_message(self, *a): pass
    srv = http.server.HTTPServer(("127.0.0.1", 0), Site); threading.Thread(target=srv.serve_forever, daemon=True).start()
    _, d = env
    monkeypatch.setenv("COACH_DIR", str(d["coach"]))
    px = load("scoring/overview/coach_proxy.py", "coach_proxy")
    H = px.make_handler("web", "1", "127.0.0.1", srv.server_address[1], 8100)
    ps = http.server.HTTPServer(("127.0.0.1", 0), H); threading.Thread(target=ps.serve_forever, daemon=True).start()
    import urllib.request, urllib.error
    url = "http://127.0.0.1:%d/page?x=1" % ps.server_address[1]
    for who in (None, ("coach2", "pw2"), ("coach", "bad")):                                  # no login, other team, wrong password
        req = urllib.request.Request(url)
        if who: req.add_header("Authorization", auth(*who)["Authorization"])
        try: urllib.request.urlopen(req); assert False
        except urllib.error.HTTPError as e: assert e.code == 401
    req = urllib.request.Request(url); req.add_header("Authorization", auth("coach", "pw1")["Authorization"])
    assert urllib.request.urlopen(req).read() == b"hi"
    assert seen["auth"] is None and seen["path"] == "/page?x=1"                              # the coach login never reaches the site
    log = (d["coach"] / "audit.jsonl").read_text()
    assert '"event": "site"' in log and "x=1" not in log                                     # path only, no query, no body
    srv.shutdown(); ps.shutdown()


def test_windows_pictures_are_per_team_and_delayed(env):
    c, d = env
    w = d["coach"] / "win" / "ws1"; w.mkdir(parents=True)
    old, new = int(time.time()) - 900, int(time.time()) - 30
    for ts in (old, new): (w / f"alice.{ts}.jpg").write_bytes(b"\xff\xd8x")
    r = c.get("/api/win/ws1", headers=auth("coach", "pw1")).get_json()
    assert r["shots"] == [{"user": "alice", "ts": old}]                    # the newer one is inside the delay
    assert c.get(f"/api/winshot/ws1/alice/{old}", headers=auth("coach", "pw1")).status_code == 200
    assert c.get(f"/api/winshot/ws1/alice/{new}", headers=auth("coach", "pw1")).status_code == 404
    assert c.get("/api/win/ws1", headers=auth("coach2", "pw2")).status_code == 404   # another team's box
    assert c.get("/api/win/web", headers=auth("coach", "pw1")).status_code == 404    # not a Windows box
    assert c.get("/api/wincred/ws1", headers=auth("coach", "pw1")).status_code == 404  # interactive is off


def test_shadow_entries_are_per_team_and_logged(tmp_path, monkeypatch, env):
    c0, d = env
    (d["coach"] / "winpw").mkdir()
    (d["coach"] / "winpw" / "ws1").write_text("pw-ws1"); (d["coach"] / "winpw" / "ws1-t2").write_text("pw-ws1-t2")
    monkeypatch.setenv("ENABLE_COACH_INTERACTIVE", "1")
    c = load("scoring/overview/coach.py", "coach_app_win").app.test_client()
    me = c.get("/api/me", headers=auth("coach", "pw1")).get_json()
    assert list(me["guac"]) == ["ws1"] and set(me["guac"]["ws1"]) == {"view", "control"}
    assert "ws1-t2" not in me["guac"]
    assert c.post("/api/shadow/ws1-t2/view", headers=auth("coach", "pw1")).status_code == 404   # another team's box
    assert c.post("/api/shadow/ws1/view", headers=auth("coach", "pw1")).status_code == 200
    assert '"event": "shadow"' in (d["coach"] / "audit.jsonl").read_text()


def test_guacamole_login_file_is_per_team_and_has_no_password_in_the_clear_for_coaches(tmp_path, monkeypatch, env):
    import hashlib
    c0, d = env
    (d["coach"] / "winpw").mkdir()
    (d["coach"] / "winpw" / "ws1").write_text("pw-ws1"); (d["coach"] / "winpw" / "ws1-t2").write_text("pw-ws1-t2")
    users = {"coach": {"team": "1", "hash": "x", "sha256": hashlib.sha256(b"pw1").hexdigest()},
             "coach2": {"team": "2", "hash": "x", "sha256": hashlib.sha256(b"pw2").hexdigest()}}
    (tmp_path / "coach.json").write_text(json.dumps(users))
    monkeypatch.setenv("GUAC_MAPPING", str(tmp_path / "map.xml"))
    g = load("scoring/overview/coach_guac.py", "guac_test")
    assert g.write()
    xml = (tmp_path / "map.xml").read_text()
    t1, t2 = xml.split('<authorize username="coach2"')
    assert "10.0.10.50" in t1 and "10.0.11.50" not in t1 and "10.0.11.50" in t2 and "10.0.10.50" not in t2
    assert "pw-ws1-t2" not in t1 and 'name="read-only">true' in t1 and "pw1" not in xml


def test_windows_script_only_allows_consented_shadowing():
    s = open(str(REPO) + "/scoring/overview/whiteteam-win.ps1").read()
    assert "Shadow -Value $mode" in s and "-eq '3') { 3 } else { 1 }" in s     # 1 or 3 only, never the silent 2 and 4


def test_failed_logins_lock_only_that_coach(env):
    c, d = env
    for _ in range(10): c.get("/api/boxes", headers=auth("coach", "wrong"))
    assert c.get("/api/boxes", headers=auth("coach", "pw1")).status_code == 429       # that login is locked...
    assert c.get("/api/boxes", headers=auth("coach2", "pw2")).status_code != 429      # ...the other coach is not
