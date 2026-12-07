"""The spectator page stays usable for everyone: a visible motion toggle that follows reduced motion and is
remembered, a quiet live region, keyboard access, and text contrast of 4.5:1 or better."""
import os
import re

import pytest

from conftest import REPO

HTML = open(os.path.join(REPO, "scoring/overview/static/index.html")).read()


def theme(name):
    block = re.search(r'\[data-theme="%s"\][^{]*\{([^}]*)\}' % name, HTML).group(1)
    return dict(re.findall(r"--([\w-]+):(#[0-9a-fA-F]{3,6})", block))


def lum(h):
    h = h.lstrip("#")
    if len(h) == 3:
        h = "".join(c * 2 for c in h)
    c = [int(h[i:i + 2], 16) / 255 for i in (0, 2, 4)]
    c = [x / 12.92 if x <= .03928 else ((x + .055) / 1.055) ** 2.4 for x in c]
    return .2126 * c[0] + .7152 * c[1] + .0722 * c[2]


def ratio(a, b):
    x, y = sorted((lum(a), lum(b)), reverse=True)
    return (x + .05) / (y + .05)


@pytest.mark.parametrize("name", ["light", "dark"])
@pytest.mark.parametrize("fg,bg", [("ink", "panel"), ("mute", "panel"), ("mute", "page"), ("ink", "card"), ("mute", "card"),
                                   ("blue", "panel"), ("red", "panel"), ("gold", "panel"), ("ok", "panel"), ("warn", "panel")])
def test_text_contrast(name, fg, bg):
    t = theme(name)
    assert ratio(t[fg], t[bg]) >= 4.5, "%s: --%s on --%s is %.2f" % (name, fg, bg, ratio(t[fg], t[bg]))


def test_motion_toggle_follows_reduced_motion_and_is_remembered():
    head = HTML.split("</script>")[0]
    assert "prefers-reduced-motion: reduce" in head and 'localStorage.getItem("overview-motion")' in head
    assert 'id="motion"' in HTML and 'role="switch" aria-checked="true"' in HTML and 'id="calm"' not in HTML
    # everything that moves is switched off by the one setting, not by the media query alone
    assert '[data-motion="off"] .flow' in HTML and '[data-motion="off"] #track' in HTML
    assert HTML.count("prefers-reduced-motion") == 1


def test_motion_off_hides_the_tape_and_slows_updates():
    assert '[data-motion="off"] #tape, [data-motion="off"] #tapebtn { display:none; }' in HTML
    assert "still() ? 30000 : 4000" in HTML and 'state.motion_default === "off"' in HTML


def test_live_region_is_quiet():
    assert HTML.count("aria-live=\"polite\"") == 1 and 'id="say"' in HTML
    assert '<div id="latest">' in HTML and "30000" in HTML.split("function announce")[1].split("}")[0]
    assert 'id="tape" aria-hidden="true"' in HTML


def test_keyboard_reaches_everything_clickable():
    assert 'tabindex:0, role:"button"' in HTML                       # map cards
    assert 'tabindex="0" role="button"' in HTML                      # people on the board
    assert 'class="skip" href="#panel"' in HTML
    assert '<h2 class="box" tabindex="-1">' in HTML


def test_traffic_lines_differ_by_more_than_colour():
    assert re.search(r"\.flow\.red \{[^}]*stroke-dasharray", HTML)


def test_blue_is_only_for_blue_players_and_grey_for_the_rest():
    team = HTML.split("function team(a, b) {")[1].split("\n}\n")[0]
    assert 'return "gray"' in team and 'return "blue"' in team and 'q.role === "blue"' in team
    assert 'class:"flow " + team(e.a, e.b)' in HTML and ".flow.gray {" in HTML
    assert "Boxes talking to each other: grey dots" in HTML


def test_the_tape_has_three_styles_and_flip_is_the_default():
    # flip board and pages hold a set still; only the scroll style moves without stopping
    assert "infinite" not in HTML.split("  #track {")[1].split("}")[0]
    assert '[data-tape="scroll"] #track { will-change:transform; animation:tape' in HTML
    assert ': "flip"); })();' in HTML                    # the default, before the page draws
    assert 'id="tapebtn" class="tg"' in HTML and "overview-tape" in HTML
    assert "function tapePages(html)" in HTML and "TAPE_HOLD = 7000" in HTML
    assert "function flipIn(t)" in HTML and "function tiles(html)" in HTML
    assert 't.matches(":hover")' in HTML                   # held while someone points at it
    assert 'classList.contains("paused")' in HTML
    assert '[data-motion="off"] #tape, [data-motion="off"] #tapebtn { display:none; }' in HTML
    assert 'if (tapeStyle() === "flip" && !still()) flipIn(t);' in HTML


def test_small_labels_have_room_inside():
    assert ".badge { display:inline-block; font-size:12px; font-weight:700; padding:4px 10px;" in HTML
    assert "padding:4px 11px; border-radius:10px" in HTML
    assert "background:#ffd666; padding:5px 9px;" in HTML
