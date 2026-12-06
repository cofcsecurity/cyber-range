"""The browser pages (spectator view, selector GUI) parse as JavaScript; the spectator page stays self-contained."""
import os
import re
import shutil
import subprocess
from html.parser import HTMLParser

import pytest

from conftest import REPO

def scripts(html):
    """The inline <script> bodies, found by the HTML parser (not a regex)."""
    out = []

    class P(HTMLParser):
        def handle_starttag(self, tag, attrs):
            if tag == "script":
                out.append("")

        def handle_data(self, data):
            if self.lasttag == "script" and out and self.cdata_elem:
                out[-1] += data

    P(convert_charrefs=False).feed(html)
    return out


PAGES = ["scoring/overview/static/index.html", "scripts/range-web.html"]


@pytest.mark.skipif(not shutil.which("node"), reason="node is not installed")
@pytest.mark.parametrize("page", PAGES)
def test_scripts_parse(page, tmp_path):
    html = open(os.path.join(REPO, page)).read()
    blocks = [b for b in scripts(html) if b.strip()]
    assert blocks, "no inline script in %s" % page
    for i, b in enumerate(blocks):
        f = tmp_path / ("block%d.js" % i)
        f.write_text(b)
        r = subprocess.run(["node", "--check", str(f)], capture_output=True, text=True)
        assert r.returncode == 0, "%s script %d: %s" % (page, i, r.stderr)


def test_spectator_page_loads_nothing_from_outside():
    html = open(os.path.join(REPO, "scoring/overview/static/index.html")).read()
    assert not re.search(r"""(src|href)=["']https?://""", html), "the page must work on a range with no internet"
    assert "fetch(\"/api/state\"" in html


def test_spectator_page_names_no_setup():
    html = open(os.path.join(REPO, "scoring/overview/static/index.html")).read().lower()
    assert "acmee" not in html and "acme " not in html
