"""Replay, score over time and moment links (docs/spectator-plan.md, stage 5): the page rebuilds a past moment
from /api/feed only, a link can name a moment, and the chart is described in words."""
import json
import os
import re
import shutil
import subprocess

import pytest

from conftest import REPO

HTML = open(os.path.join(REPO, "scoring/overview/static/index.html")).read()


def fn(name):
    """The source of one top-level function in the page's script."""
    m = re.search(r"^function %s\(.*?^\}" % name, HTML, re.S | re.M)
    return m.group(0)


@pytest.mark.skipif(not shutil.which("node"), reason="node is not installed")
def test_replayed_state_comes_from_the_samples(tmp_path):
    live = {"ts": 1000, "delay": 300, "score": {"labels": ["Blue"], "total": [900]}, "services": [
                {"name": "range-http", "host": "10.0.10.10", "port": 80, "passing": True}],
            "nodes": [{"id": "web", "ip": "10.0.10.10", "zone": "blue", "up": True, "svcs": [{"port": 80, "name": "http", "up": True, "ms": 2}],
                       "people": [{"user": "blue1", "role": "blue"}], "conns": {"mail": 1}, "telemetry": True, "rate": {"rx": 1}}],
            "edges": [{"a": "web", "b": "mail", "n": 1}], "traffic": {"rows": []}, "snaps": {"web": 990}}
    feed = {"upto": 1000, "events": [{"ts": 500, "kind": "red", "text": "Red is inside Web server"}, {"ts": 800, "kind": "down", "text": "later"}],
            "samples": [{"ts": 400, "score": 100, "round": 1, "paused": False, "box": {"web": {"up": True, "failing": [], "people": {}}}},
                        {"ts": 600, "score": 300, "round": 2, "paused": True, "box": {"web": {"up": True, "failing": ["http"], "people": {"red": 2}}}},
                        {"ts": 900, "score": 700, "round": 3, "paused": False, "box": {"web": {"up": False, "failing": [], "people": {}}}}]}
    js = "let feedData = %s;\n%s\n%s\nconsole.log(JSON.stringify(replayed(%s, 650)));" % (json.dumps(feed), fn("sampleAt"), fn("replayed"), json.dumps(live))
    f = tmp_path / "r.js"
    f.write_text(js)
    out = json.loads(subprocess.run(["node", str(f)], capture_output=True, text=True, check=True).stdout)
    assert out["ts"] == 600 and out["replay"] and out["round"] == {"number": 2, "engine_paused": True}
    assert out["score"]["total"] == [300]
    web = out["nodes"][0]
    assert web["up"] and web["svcs"][0]["up"] is False and [p["role"] for p in web["people"]] == ["red", "red"]
    assert out["services"][0]["passing"] is False
    # nothing live leaks into a past moment: no traffic, pictures, connections or later events
    assert out["edges"] == [] and "traffic" not in out and out["snaps"] == {} and web["conns"] == {}
    assert [e["text"] for e in out["events"]] == ["Red is inside Web server"]


def test_moment_links_and_controls():
    assert "h.match(/^t=(\\d+)$/)" in HTML
    assert 'history.replaceState(null, "", "#t=" + replayTs)' in HTML
    assert "Math.min(ts, feedData ? feedData.upto : ts)" in HTML          # never past the delayed picture
    for el in ('id="rp-range" type="range"', 'aria-label="Replay time"', 'for="rp-link">Link to this moment', 'id="rp-live"'):
        assert el in HTML
    assert 'setAttribute("aria-valuetext"' in HTML
    # the Latest slot follows the replay, quietly: no pop and nothing read out for an old event
    assert 'key = (rp ? "R" : "")' in HTML and "Nothing had happened yet" in HTML
    assert "const fresh = lastEventKey !== null && !rp" in HTML and "if (fresh) announce(newest)" in HTML


def test_chart_is_described_in_words_and_not_by_colour_alone():
    c = fn("chartSection")
    assert 'role="img" aria-label=' in c and "Score from" in c
    assert "stroke-dasharray:5 3" in HTML.split(".chart .sv")[1].split("}")[0]     # services line is dashed
    assert "mk-red" in c and "<path" in c and "mk-down" in c and "<rect" in c     # markers differ by shape
