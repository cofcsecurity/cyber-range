"""Spoiler control and the shared feed (docs/spectator-plan.md, stage 1): what is on the never-show list
never reaches a spectator, and the feed is never newer than the delayed picture."""
import json
import os

import pytest

from conftest import REPO, load

RULES = """# a comment
text: hunter2pass
backup_exposed
re: flag\\{[^}]*\\}
event: (?i)secret admin
field: user
nosnap: web
text: ab
re: (unclosed
"""


@pytest.fixture
def sp():
    return load("scoring/overview/spoilers.py", "overview_spoilers")


@pytest.fixture
def fd():
    return load("scoring/overview/feed.py", "overview_feed")


def test_rules_hide_words_fields_and_events(sp):
    r = sp.Rules(RULES)
    assert r.nosnap == {"web"} and r.fields == {"user"}
    out = r.scrub({"text": "the HUNTER2PASS and flag{abc} in backup_exposed", "user": "redplayer",
                   "events": [{"ts": 1, "kind": "red", "text": "Red found the secret admin page"},
                              {"ts": 2, "kind": "down", "text": "Web DOWN"}],
                   "nested": [{"user": "x", "ok": "ab stays"}]})
    assert out["text"] == "the [hidden] and [hidden] in [hidden]"
    assert "user" not in out and "user" not in out["nested"][0]
    assert [e["text"] for e in out["events"]] == ["Web DOWN"]
    assert out["nested"][0]["ok"] == "ab stays"        # words under three letters are not rules


def test_missing_or_changed_file(sp, tmp_path):
    f = tmp_path / "never-show.txt"
    assert not sp.load(str(f))
    f.write_text("text: alpha123\n")
    assert sp.load(str(f)).text("x alpha123") == "x [hidden]"
    os.utime(f, (1, 1)); f.write_text("text: beta456\n"); os.utime(f, (2, 2))
    assert sp.load(str(f)).text("alpha123 beta456") == "alpha123 [hidden]"


def test_feed_reads_a_window_and_trims(fd, tmp_path):
    p = str(tmp_path / "feed.jsonl")
    fd.append(p, [{"ts": t, "kind": "info", "text": str(t)} for t in (100, 200, 300, 400)])
    assert [r["ts"] for r in fd.read(p, upto=300, since=100)] == [200, 300]
    fd.trim(p, now=450, keep=200)
    assert [r["ts"] for r in fd.read(p, upto=10 ** 9)] == [300, 400]


def test_sample_is_small_and_counts_red_inside(fd):
    s = fd.sample({"ts": 5, "round": {"number": 3, "engine_paused": True}, "score": {"total": [1200]},
                   "services": [{"passing": True}, {"passing": False}],
                   "nodes": [{"id": "web", "zone": "blue", "up": True, "svcs": [{"name": "http", "up": False}],
                              "people": [{"role": "red", "user": "r"}]},
                             {"id": "kali", "zone": "red", "up": True, "svcs": [], "people": [{"role": "red", "user": "r"}]}]})
    assert s["paused"] and s["score"] == 1200 and (s["svc_up"], s["svc_total"]) == (1, 2)
    assert s["owned"] == 1 and s["box"]["web"] == {"up": True, "failing": ["http"], "red": True, "people": {"red": 1}}
    assert "user" not in json.dumps(s)


@pytest.fixture
def client(tmp_path, monkeypatch):
    monkeypatch.setenv("OVERVIEW_DIR", str(tmp_path))
    monkeypatch.setenv("OVERVIEW_NEVER_SHOW", str(tmp_path / "never-show.txt"))
    load("scoring/overview/spoilers.py", "spoilers")
    app = load("scoring/overview/app.py", "overview_app_feed").app
    app.config["TESTING"] = True
    return app.test_client(), tmp_path


def test_feed_endpoint_stops_at_the_delayed_picture(client):
    c, d = client
    (d / "state.json").write_text(json.dumps({"ts": 1000, "delay": 300}))
    with open(d / "feed.jsonl", "w") as f:
        for t in (800, 1000, 1200):               # 1200 is newer than what spectators are shown
            f.write(json.dumps({"ts": t, "kind": "down", "text": "e%d" % t}) + "\n")
    with open(d / "samples.jsonl", "w") as f:
        for t in range(0, 1300, 10):
            f.write(json.dumps({"ts": t, "score": t}) + "\n")
    r = c.get("/api/feed?since=0").get_json()
    assert r["upto"] == 1000 and [e["ts"] for e in r["events"]] == [800, 1000]
    assert max(s["ts"] for s in r["samples"]) == 1000
    assert c.get("/api/feed?since=abc").status_code == 200


def test_web_app_scrubs_state_and_feed_again(client):
    c, d = client
    (d / "never-show.txt").write_text("text: s3cretpw\nevent: planted\n")
    (d / "state.json").write_text(json.dumps({"ts": 1000, "title": "pw is s3cretpw", "events": []}))
    (d / "feed.jsonl").write_text(json.dumps({"ts": 900, "kind": "red", "text": "Red used the planted key"}) + "\n"
                                  + json.dumps({"ts": 950, "kind": "red", "text": "Red tried s3cretpw"}) + "\n")
    assert "s3cretpw" not in c.get("/api/state").get_data(as_text=True)
    r = c.get("/api/feed?since=0").get_json()
    assert [e["text"] for e in r["events"]] == ["Red tried [hidden]"]


def test_feed_before_the_first_picture(client):
    c, _ = client
    assert c.get("/api/feed").get_json() == {"upto": None, "events": [], "samples": []}


def test_deploy_builds_the_never_show_list():
    src = open(os.path.join(REPO, "scoring/deploy.sh")).read()
    assert "spectator-never-show.txt" in src and "/etc/overview/never-show.txt" in src
    assert "RANGE_DB_PASSWORD" in src.split("never_show() {")[1].split("\n}\n")[0]


def test_sample_keeps_every_teams_score_for_replay(fd):
    s = fd.sample({"ts": 5, "score": {"total": [900, 450, 300]}, "services": [], "nodes": []})
    assert s["scores"] == [900, 450, 300]
    one = fd.sample({"ts": 5, "score": {"total": [900]}, "services": [], "nodes": []})
    assert "scores" not in one


def test_replay_uses_the_replayed_moments_per_team_scores():
    html = open("scoring/overview/static/index.html").read()
    assert "s.scores && s.scores.length ===" in html and ": [s.score]" in html   # falls back to one score only for old samples
