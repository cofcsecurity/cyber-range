"""Nothing on the spectator page runs into anything else: the service chips under a card stay within the
card, and the header title keeps its delay badge and picture time readable at laptop widths."""
import os
import re

from conftest import REPO

HTML = open(os.path.join(REPO, "scoring/overview/static/index.html")).read()


def card_fn():
    i = HTML.index("function card(n)")
    return HTML[i:HTML.index("\nfunction ", i)]


def test_chips_are_measured_and_kept_within_the_card():
    f = card_fn()
    assert "length * 6.8" not in f                                  # widths are measured, not guessed
    assert "getComputedTextLength() + 27" in f
    assert "while (k > 1 && rowW(k) > CW) k--" in f                 # the row never grows past the card
    assert '"+" + (chips.length - k)' in f                          # what does not fit is counted, not dropped
    assert "sort((a, b) => svcUp(n, a) - svcUp(n, b))" in f         # failing services are the ones kept
    assert "slice(0, 3)" not in f                                   # a fourth service no longer vanishes
    assert re.search(r"\.chip-bg\.more \{[^}]*fill:var\(--card\)", HTML)


def test_header_title_gets_its_own_row_when_narrow():
    m = re.search(r"@media \(min-width: 901px\) and \(max-width: 1439px\) \{(.*?)\n  \}", HTML, re.S)
    assert m, "laptop-width header rule"
    rule = m.group(1)
    assert "header { flex-wrap:wrap" in rule
    assert ".title { flex:1 0 100%" in rule
    assert ".title h1 { white-space:nowrap; }" in HTML
