"""The story (docs/spectator-plan.md, stage 4): the timeline, highlights, caption and pause are worded from the
shared feed, never newer than the delayed picture, and scrubbed of spoilers."""
import json

import pytest

from conftest import load

NODES = [{"id": "web", "label": "Web server", "zone": "blue"}, {"id": "mail", "label": "Mail", "zone": "blue"},
         {"id": "kali", "label": "Kali", "zone": "red"}]
EVENTS = [
    {"ts": 100, "kind": "red", "act": "red_in", "box": "web", "role": "red", "text": "Red is inside Web server (as redplayer)"},
    {"ts": 130, "kind": "blue", "act": "signin", "box": "mail", "role": "blue", "text": "Blue blue1 signed in on Mail"},
    {"ts": 200, "kind": "down", "box": "mail", "svc": "smtp", "text": "Mail smtp DOWN"},
    {"ts": 380, "kind": "up", "box": "mail", "svc": "smtp", "text": "Mail smtp restored"},
    {"ts": 400, "kind": "down", "box": "web", "text": "Web server is DOWN"},
    {"ts": 1000, "kind": "up", "box": "web", "text": "Web server is back up"},
    {"ts": 1100, "kind": "left", "box": "web", "role": "red", "text": "Red redplayer left Web server"},
]


def samples(paused_from=None):
    out = []
    for t in range(0, 1210, 10):
        web_up = not (400 <= t < 1000)
        mail_up = not (600 <= t < 660)
        out.append({"ts": t, "paused": paused_from is not None and t >= paused_from, "svc_up": 13, "svc_total": 14,
                    "owned": (1 if 100 <= t < 1100 else 0) + (1 if 500 <= t < 700 else 0),
                    "box": {"web": {"up": web_up, "red": 100 <= t < 1100}, "mail": {"up": mail_up, "red": 500 <= t < 700}}})
    return out


@pytest.fixture
def st():
    return load("scoring/overview/story.py", "overview_story")


def test_timeline_in_plain_words_newest_first(st):
    t = [x["text"] for x in st.timeline(EVENTS, st.names(NODES))]
    assert t == ["Red is no longer signed in on Web server", "Web server is back after 10 min", "Web server went down",
                 "Mail smtp is back (down 3 min)", "Mail smtp stopped answering", "Red got a foothold on Web server"]


def test_highlights(st):
    h = {x["key"]: x["text"] for x in st.highlights(EVENTS, samples(), st.names(NODES), 1200)}
    assert h["first"] == "Red on Web server"
    assert h["longest"] == "Web server, 10 min"
    assert h["fastest"] == "Mail, back in 1 min"
    assert h["held"] == "2 at once (Web server, Mail)"


def test_an_outage_still_open_is_counting(st):
    sm = [{"ts": t, "box": {"web": {"up": t < 100}}} for t in range(0, 500, 10)]
    h = {x["key"]: x["text"] for x in st.highlights([], sm, st.names(NODES), 700)}
    assert h["longest"] == "Web server, 10 min and counting" and "fastest" not in h


def test_pause(st):
    assert st.paused_since([], samples()) is None
    ev = EVENTS + [{"ts": 900, "kind": "round", "act": "paused", "text": "The organizers paused the event"}]
    assert st.paused_since(ev, samples(paused_from=900)) == 900
    b = st.build(ev, samples(paused_from=900), NODES, 1200)
    assert b["caption"].startswith("The organizers have paused the event")


def test_caption_explains_the_latest_thing_or_sums_up(st):
    b = st.build(EVENTS[:1], samples()[:15], NODES, 140)
    assert b["caption"] == "Red got a foothold on Web server. Red can now try to break things from inside."
    b = st.build(EVENTS[:1], samples()[:15], NODES, 5000)
    assert b["caption"] == "Blue is keeping 13 of 14 scored services up; Red is inside 1 of Blue's boxes."


@pytest.fixture
def client(tmp_path, monkeypatch):
    monkeypatch.setenv("OVERVIEW_DIR", str(tmp_path))
    monkeypatch.setenv("OVERVIEW_NEVER_SHOW", str(tmp_path / "never-show.txt"))
    load("scoring/overview/spoilers.py", "spoilers")
    load("scoring/overview/story.py", "story")
    app = load("scoring/overview/app.py", "overview_app_story").app
    app.config["TESTING"] = True
    return app.test_client(), tmp_path


def test_story_endpoint_stops_at_the_delayed_picture_and_scrubs(client):
    c, d = client
    (d / "never-show.txt").write_text("text: Web server\n")
    (d / "state.json").write_text(json.dumps({"ts": 450, "nodes": NODES}))
    (d / "feed.jsonl").write_text("".join(json.dumps(e) + "\n" for e in EVENTS))
    (d / "samples.jsonl").write_text("".join(json.dumps(s) + "\n" for s in samples()))
    r = c.get("/api/story").get_json()
    assert r["upto"] == 450 and max(t["ts"] for t in r["timeline"]) <= 450
    assert "Web server" not in json.dumps(r) and "Red got a foothold on [hidden]" in json.dumps(r)
    assert c.get("/api/story").get_json() == r          # cached for the same picture


def test_story_before_the_first_picture(client):
    c, _ = client
    assert c.get("/api/story").get_json()["upto"] is None
