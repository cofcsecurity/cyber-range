"""The spectator overview's web app: read-only, and it never serves a snapshot newer than the delayed picture."""
import json

import pytest

from conftest import load


@pytest.fixture
def client(tmp_path, monkeypatch):
    monkeypatch.setenv("OVERVIEW_DIR", str(tmp_path))
    app = load("scoring/overview/app.py", "overview_app").app
    app.config["TESTING"] = True
    return app.test_client(), tmp_path


def write_state(d, **state):
    (d / "state.json").write_text(json.dumps(state))


def test_starting_before_the_first_picture(client):
    c, _ = client
    r = c.get("/api/state")
    assert r.status_code == 200 and r.get_json() == {"starting": True}


def test_page_and_state_are_served_with_safe_headers(client):
    c, d = client
    write_state(d, ts=1, nodes=[], snaps={})
    r = c.get("/")
    assert r.status_code == 200 and b"Spectator overview" in r.data
    assert "default-src 'self'" in r.headers["Content-Security-Policy"]
    assert r.headers["Cache-Control"] == "no-store" and r.headers["X-Content-Type-Options"] == "nosniff"
    assert c.get("/api/state").get_json()["ts"] == 1


def test_snapshot_only_for_the_delayed_picture(client):
    c, d = client
    write_state(d, ts=1, snaps={"web": 1000})
    (d / "snap-web-1000.html").write_text("<p>old</p>")
    (d / "snap-web-2000.html").write_text("<p>live</p>")   # newer than what spectators are shown
    r = c.get("/api/snapshot/web/1000")
    assert r.status_code == 200 and b"old" in r.data
    csp = r.headers["Content-Security-Policy"]
    assert "default-src 'none'" in csp and "frame-ancestors 'self'" in csp and "script-src" not in csp
    assert c.get("/api/snapshot/web/2000").status_code == 404
    assert c.get("/api/snapshot/mail/1000").status_code == 404


@pytest.mark.parametrize("path", ["/api/snapshot/..%2Fstate/1000", "/api/snapshot/web/-1", "/api/snapshot/web/abc"])
def test_snapshot_rejects_odd_names(client, path):
    c, d = client
    write_state(d, ts=1, snaps={"web": 1000})
    assert c.get(path).status_code == 404


@pytest.mark.parametrize("path", ["/", "/api/state", "/api/snapshot/web/1000"])
def test_read_only(client, path):
    c, d = client
    write_state(d, ts=1, snaps={"web": 1000})
    for verb in (c.post, c.put, c.delete):
        assert verb(path).status_code == 405
