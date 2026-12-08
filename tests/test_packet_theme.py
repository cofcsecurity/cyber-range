"""The Blue packet: per-setup theme, the neutral default, a broken logo, and what must never reach Blue."""
import json, os, pathlib, re, shutil, subprocess, sys

import pytest

ROOT = pathlib.Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "scripts" / "range-packet.py"
SEL = "BLUE_TEAMS=4:mini,4:full\nENABLE_VPN=1\nENABLE_COACH=1\nENABLE_SPECTATOR=1\nRECOVERY_DELAY_MIN=10\n"


def build(tmp_path, setup_dir, team=2):
    sel = tmp_path / "sel.env"; sel.write_text(SEL)
    env = dict(os.environ, PACKET_SETUP_DIR=str(setup_dir), PACKET_SELECTION=str(sel),
               JUMP_IP="203.0.113.10", SCORING_IP="203.0.113.20", SCORING_PRIVATE="10.0.20.10")
    out = tmp_path / "p.html"
    r = subprocess.run([sys.executable, str(SCRIPT), "--team", str(team), "--html", "--out", str(out)], env=env, capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    return out.read_text(), r.stderr


def setup(tmp_path, theme=None, logo=None):
    d = tmp_path / "setup"; d.mkdir()
    shutil.copy(ROOT / "setups" / "acme" / "overview-boxes.tsv", d)      # the box list is the setup's own, the theme is separate
    if theme is not None: (d / "theme.json").write_text(json.dumps(theme))
    if logo is not None: (d / "logo.svg").write_text(logo)
    return d


def test_no_theme_is_neutral(tmp_path):
    html, err = build(tmp_path, setup(tmp_path))
    assert "ACMEE" not in html and "anvil" not in html.lower()
    assert "neutral theme" in err and "Blue Team Packet" in html


def test_theme_without_logo_uses_wordmark(tmp_path):
    html, _ = build(tmp_path, setup(tmp_path, {"name": "Globex Inc", "short": "Globex", "colors": {"accent": "#0a6cff"}}))
    assert "Globex Inc" in html and "#0a6cff" in html and "<svg" not in html.split("</style>")[1][:3000]


def test_broken_logo_falls_back(tmp_path):
    d = setup(tmp_path, {"name": "Globex Inc", "logo": "missing.svg"})
    html, err = build(tmp_path, d)
    assert "Globex Inc" in html and "wordmark" in err


def test_scripted_logo_is_rejected(tmp_path):
    d = setup(tmp_path, {"name": "Globex Inc", "logo": "logo.svg"}, '<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>')
    html, err = build(tmp_path, d)
    assert "alert(1)" not in html and "wordmark" in err


def test_bad_theme_values_are_ignored(tmp_path):
    html, _ = build(tmp_path, setup(tmp_path, {"name": "Globex", "colors": {"accent": "red;}body{display:none"}, "fonts": {"body": "x;}"}}))
    assert "body{display:none" not in html


def test_acmee_theme_and_logo(tmp_path):
    html, err = build(tmp_path, ROOT / "setups" / "acme")
    assert "ACMEE" in html and "<svg" in html and "wordmark" not in err


def test_builder_has_no_company_strings():
    assert not re.search(r"acmee|anvil|cayote", SCRIPT.read_text(), re.I)


@pytest.mark.parametrize("setup_name", ["neutral", "acme"])
def test_blue_text_rules(tmp_path, setup_name):
    d = setup(tmp_path) if setup_name == "neutral" else ROOT / "setups" / "acme"
    html, _ = build(tmp_path, d)
    text = re.sub(r"<[^>]+>", " ", html.split("</style>")[1]).lower()
    assert "nmap" not in text
    assert not re.search(r"every \d+ ?(min|sec)|attacks? per|\d+ attacks", text)      # no Red cadence or counts
    assert "less often" in text or "more often" in text
    assert "every player on your team uses the jump box" in text      # not one person's entry point
    assert "a jump box login of their own" in text and "your login" in text   # one login per player: no shared login, no password in the packet


def test_mini_team_numbers(tmp_path):
    html, _ = build(tmp_path, setup(tmp_path), team=1)
    assert "Blue Team 1" in html


def test_in_world_text_stays_in_world():
    """The company letter and the company brief never mention scoring: that language belongs to the rules and scoring sections."""
    theme = json.loads((ROOT / "setups" / "acme" / "theme.json").read_text())
    letter = " ".join(theme["intro"]["paragraphs"]).lower()
    brief = (ROOT / "docs" / "acmee-brief.md").read_text().lower()
    for text in (letter, brief):
        assert not re.search(r"scor(e|ed|ing|eboard)|points", text)
    assert "reloads the order page every few minutes" in letter


def test_non_string_theme_values_fall_back_quietly(tmp_path):
    theme = {"name": 7, "short": ["x"], "tagline": {"a": 1}, "footer": 3, "logo": 5,
             "intro": {"title": 9, "from": [1], "role": None, "paragraphs": [1, "A real paragraph.", {"x": 1}]},
             "glossary_extra": [["Term", 5], ["Good", "Fine"], "bad", [1, 2]]}
    html, err = build(tmp_path, setup(tmp_path, theme))
    assert "A real paragraph." in html and "Traceback" not in err
