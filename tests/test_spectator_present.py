"""Projector mode, explain mode and the event summary (docs/spectator-plan.md, stage 6): wording and layout over
the same delayed, scrubbed APIs, with nothing new asked of the scoring box."""
import json
import os
import re
import shutil
import subprocess

import pytest

from conftest import REPO, load

HTML = open(os.path.join(REPO, "scoring/overview/static/index.html")).read()
SUMMARY = open(os.path.join(REPO, "scoring/overview/static/summary.html")).read()


def fn(src, name):
    m = re.search(r"^function %s\(.*?^\}" % name, src, re.S | re.M)
    return m.group(0)


# ---- explain mode ----------------------------------------------------------------------------------

def test_every_timeline_step_says_why_it_matters():
    st = load("scoring/overview/story.py", "story_present")
    nodes = [{"id": "web", "label": "Web server", "zone": "blue"}, {"id": "kali", "label": "Kali", "zone": "red"}]
    ev = [{"ts": 1, "act": "red_in", "kind": "red", "box": "web"},
          {"ts": 2, "kind": "down", "box": "web", "svc": "http"}, {"ts": 3, "kind": "up", "box": "web", "svc": "http"},
          {"ts": 4, "kind": "down", "box": "web"}, {"ts": 5, "kind": "up", "box": "web"},
          {"ts": 6, "kind": "left", "role": "red", "box": "web"},
          {"ts": 7, "act": "paused", "kind": "info", "text": "The organizers paused the event"},
          {"ts": 8, "act": "resumed", "kind": "info", "text": "The organizers started the event again"},
          # steps on a box that is not Blue's are explained too: they do not touch Blue's points
          {"ts": 9, "kind": "down", "box": "kali", "svc": "ssh"}, {"ts": 10, "kind": "up", "box": "kali", "svc": "ssh"},
          {"ts": 11, "kind": "down", "box": "kali"}, {"ts": 12, "kind": "up", "box": "kali"}]
    t = st.timeline(ev, st.names(nodes))
    assert len(t) == 12 and all(x["why"] for x in t)
    assert len({x["why"] for x in t}) == 10                      # each kind of step has its own sentence (the not-Blue ones share two)
    assert set(st.WHY.values()) == {x["why"] for x in t}


def test_explain_switch_is_a_remembered_switch():
    assert re.search(r'<button id="explain" class="tg" type="button" role="switch" aria-checked="false"', HTML)
    assert 'localStorage.getItem("overview-explain")' in HTML and 'localStorage.setItem("overview-explain", v)' in HTML
    # off unless chosen, or for one visit from a /?explain link
    assert 'document.documentElement.dataset.explain = x === "on" || /[?&]explain(=|&|$)/.test(location.search) ? "on" : "off"' in HTML
    assert '$("explainlbl").textContent = on ? "Explain on" : "Explain off"' in HTML        # the state in words too


@pytest.mark.skipif(not shutil.which("node"), reason="node is not installed")
def test_explanation_uses_the_numbers_on_screen(tmp_path):
    state = {"delay": 300, "services": [{"passing": True}, {"passing": False}],
             "nodes": [{"zone": "blue", "people": [{"role": "red"}]}, {"zone": "blue", "people": []}, {"zone": "red", "people": []}]}
    js = ("const LEGEND = '[legend]', owned = n => n.zone === 'blue' && n.people.some(q => q.role === 'red');\n"
          "let state = %s;\n%s\nconsole.log(introSection());" % (json.dumps(state), fn(HTML, "introSection")))
    f = tmp_path / "i.js"
    f.write_text(js)
    out = subprocess.run(["node", str(f)], capture_output=True, text=True, check=True).stdout
    assert "the 2 computers in the blue area" in out and "Red is inside 1 of them" in out
    assert "1 of 2 right now" in out and "5 minutes behind the game" in out and out.rstrip().endswith("[legend]")


def test_why_lines_show_only_in_explain_mode():
    t = fn(HTML, "timelineSection")
    assert "why = explaining()" in t and '${why && e.why ? `<span class="why">' in t
    assert '(explaining() ? "" : LEGEND)' in HTML                 # the key moves up under the introduction


# ---- projector mode --------------------------------------------------------------------------------

def test_projector_mode_from_the_url_and_the_board():
    assert '/[?&]projector(=|&|$)/.test(location.search)' in HTML
    assert '<button class="rbtn" id="proj" type="button">Projector mode</button>' in HTML
    assert '<button id="leave" class="rbtn" type="button">Leave projector mode</button>' in HTML
    assert 'if (projector()) setProjector(false)' in HTML              # Escape leaves
    assert "requestFullscreen().catch(() => {})" in HTML                # full screen when the browser allows it


def test_projector_board_is_the_story_and_nothing_to_open():
    p = fn(HTML, "projectorBoard")
    assert p.index("timelineSection(5)") < p.index("introSection()")    # the story first on a wall screen
    for absent in ("presence()", "trafficSection", "tools()", "who"):
        assert absent not in p
    assert "const n = !projector() && selected" in HTML                 # no box detail
    assert 'if (c && !projector()) pick(c.dataset.id)' in HTML
    assert '[data-projector="on"] #replay' in HTML and '[data-projector="on"] body:not(.awake) { cursor:none; }' in HTML


def test_projector_mode_polls_no_more_than_the_page():
    sched = re.search(r"^function schedule\(\).*$", HTML, re.M).group(0)
    assert "projector" not in sched and "setInterval(tick, still() ? 30000 : 4000)" in sched


# ---- event summary ---------------------------------------------------------------------------------

@pytest.fixture
def client(tmp_path, monkeypatch):
    monkeypatch.setenv("OVERVIEW_DIR", str(tmp_path))
    app = load("scoring/overview/app.py", "overview_app_present").app
    app.config["TESTING"] = True
    return app.test_client(), tmp_path


def test_summary_page_is_served_like_the_page(client):
    c, _ = client
    r = c.get("/summary")
    assert r.status_code == 200 and b"event summary" in r.data
    csp = r.headers["Content-Security-Policy"]
    assert "default-src 'self'" in csp and "connect-src 'self'" in csp and "form-action 'none'" in csp
    assert c.post("/summary").status_code == 405


def test_summary_reads_only_the_delayed_apis():
    assert set(re.findall(r'j\("(/api/[a-z]+)', SUMMARY)) == {"/api/state", "/api/story", "/api/feed"}
    assert SUMMARY.count("fetch(") == 1 and "await fetch(u, {cache:\"no-store\"})" in SUMMARY
    assert "http://" not in SUMMARY and "https://" not in SUMMARY       # nothing leaves the page


def test_summary_saves_as_pdf_and_as_image_in_the_browser():
    assert '$("pdf").addEventListener("click", () => print())' in SUMMARY
    assert "@media print" in SUMMARY and ".bar { display:none; }" in SUMMARY
    assert 'image().toBlob(' in SUMMARY and "a.download = `event-summary-" in SUMMARY
    assert 'role="img" aria-label="Score from' in SUMMARY                 # the chart in words


@pytest.mark.skipif(not shutil.which("node"), reason="node is not installed")
def test_summary_chart_numbers(tmp_path):
    S = {"ts": 1000, "feed": {"upto": 1000, "samples": [{"ts": 0, "score": 0, "svc_up": 2, "svc_total": 2},
                                                         {"ts": 1000, "score": 500, "svc_up": 1, "svc_total": 2}],
                              "events": [{"ts": 500, "act": "red_in", "text": "Red is inside Web"}, {"ts": 600, "kind": "down", "text": "Mail is DOWN"},
                                         {"ts": 700, "kind": "down", "svc": "smtp", "text": "Mail smtp DOWN"}]}}
    js = "const clock = t => String(t); let S = %s;\n%s\nconsole.log(JSON.stringify(chart(112, 100)));" % (json.dumps(S), fn(SUMMARY, "chart"))
    f = tmp_path / "c.js"
    f.write_text(js)
    c = json.loads(subprocess.run(["node", str(f)], capture_output=True, text=True, check=True).stdout)
    assert c["score"][0] == [6, 78] and c["score"][1] == [106, 10]   # low left, high right
    assert c["svc"][1][1] == 44                                        # half the services up: halfway
    assert [m["red"] for m in c["marks"]] == [True, False]             # a service going down is not a box down
