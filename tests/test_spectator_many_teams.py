"""The spectator view with many Blue teams (a raised cap, docs/multi-team.md): the page has no team limit of its own, only the
Terraform and selector check does. Dummy data only (scripts/spectator-dummy-state.py): no boxes, no AWS."""
import importlib.util, json, os, re, shutil, socket, subprocess, sys, time

import pytest

from conftest import REPO, load

CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
spec = importlib.util.spec_from_file_location("dummy", os.path.join(REPO, "scripts", "spectator-dummy-state.py"))
dummy = importlib.util.module_from_spec(spec); spec.loader.exec_module(dummy)
feed = load("scoring/overview/feed.py", "ov_feed")
story = load("scoring/overview/story.py", "ov_story")
COUNTS = [1, 6, 10, 50, 100, 150]


@pytest.mark.parametrize("n", COUNTS)
def test_state_payload_is_bounded(n):
    s = dummy.make(n)
    assert len(s["teams"]) == n and len(s["score"]["labels"]) == n
    assert len(json.dumps(s)) < 4000 * n + 10000               # about 3.7 kB a team: 150 teams stay near half a megabyte


@pytest.mark.parametrize("n", COUNTS)
def test_samples_stay_small(n):
    smp = feed.sample(dummy.make(n))
    assert len(json.dumps(smp)) < 700 * n + 3000               # the per-cycle line keeps only boxes with something to say
    assert smp["boxes"] == len(dummy.make(n)["nodes"])


def test_an_outage_closes_when_the_box_leaves_the_sample():
    down = {"ts": 10, "box": {"web": {"up": False, "failing": [], "red": False, "people": {}}}}
    healthy = {"ts": 70, "box": {}}                            # a healthy box with nobody on it is left out
    assert story.outages([down, healthy]) == [("web", 10, 70)]


def test_holders_list_is_short():
    smp = [{"ts": 5, "owned": 40, "box": {"b%d" % i: {"red": True} for i in range(40)}}]
    h = [x for x in story.highlights([], smp, {}, 100) if x["key"] == "held"][0]
    assert "40 at once" in h["text"] and "34 more" in h["text"] and len(h["text"]) < 120


def test_page_has_no_team_limit_of_its_own():
    html = open(os.path.join(REPO, "scoring/overview/static/index.html")).read()
    assert "MAX_BLUE_TEAMS" not in html and "blue-teams-max" not in html
    assert "COMPACT_AT" in html and "LIST_MAX" in html and "Leader of" in html
    assert re.search(r"function teamTiles\(", html)


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0)); return s.getsockname()[1]


@pytest.fixture
def server(tmp_path):
    procs = []
    def start(n):
        d = tmp_path / ("t%d" % n); d.mkdir()
        (d / "state.json").write_text(json.dumps(dummy.make(n)))
        port = free_port()
        p = subprocess.Popen([sys.executable, "-c", "import app; app.app.run(port=%d)" % port], cwd=os.path.join(REPO, "scoring/overview"),
                             env=dict(os.environ, OVERVIEW_DIR=str(d)), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        procs.append(p)
        for _ in range(50):
            try: socket.create_connection(("127.0.0.1", port), 0.2).close(); break
            except OSError: time.sleep(0.1)
        return port
    yield start
    for p in procs: p.terminate()


@pytest.mark.skipif(not os.path.exists(CHROME), reason="Chrome not installed")
@pytest.mark.parametrize("n", [6, 10, 150])
def test_page_renders_many_teams(server, n):
    port = server(n)
    t0 = time.time()
    r = subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--window-size=1600,1000", "--virtual-time-budget=8000", "--dump-dom", "http://127.0.0.1:%d/" % port],
                       capture_output=True, text=True, timeout=90)
    dom = r.stdout
    assert time.time() - t0 < 60
    tiles = len(re.findall(r'class="tile', dom))
    if n > 8: assert tiles == n                                # one tile per team, no box cards for Blue
    else: assert tiles == 0 and 'class="zone z-blue"' in dom
    assert "Uncaught" not in r.stderr
    if n > 3: assert "Leader of %d teams" % n in dom
    assert len(re.findall(r'class="who"', dom)) < 120          # lists are capped however many teams there are
    assert dom.count("<span class=\"q ") < 80                  # and so is the tape
