"""Service pictures (docs/spectator-plan.md, stage 3): the renderer works on a local copy with scripts off and its
network pointed at a closed port, and a box without a picture says why."""
import os

import pytest

from conftest import REPO, load


@pytest.fixture
def pic(monkeypatch):
    return load("scoring/overview/picture.py", "overview_picture")


def test_renderer_cannot_reach_the_network(pic):
    w = pic.command("/usr/bin/wkhtmltoimage", "/tmp/x/page.html", "/tmp/x/page.png")
    assert "--disable-javascript" in w and "--disable-local-file-access" in w and "http://127.0.0.1:9" in w
    c = pic.command("/usr/bin/chromium", "/tmp/x/page.html", "/tmp/x/page.png")
    assert "--proxy-server=127.0.0.1:9" in c
    assert "script-src 'none'" in pic.LOCKED and "default-src 'none'" in pic.LOCKED
    assert c[-1] == "file:///tmp/x/page.html"


def test_no_renderer_is_a_reason_not_a_crash(pic, monkeypatch, tmp_path):
    monkeypatch.setenv("SNAP_RENDERER", str(tmp_path / "missing"))
    assert pic.render("<p>hi</p>", str(tmp_path / "out.png")) == "no picture renderer on the scoring box"
    assert not (tmp_path / "out.png").exists()


def test_render_keeps_only_the_png(pic, monkeypatch, tmp_path):
    fake = tmp_path / "wkhtmltoimage"
    fake.write_text("#!/bin/sh\nfor a; do prev=$last; last=$a; done\ngrep -q \"script-src 'none'\" \"$prev\" && printf '\\211PNG%0200d' 0 > \"$last\"\n")
    fake.chmod(0o755)
    monkeypatch.setenv("SNAP_RENDERER", str(fake))
    out = tmp_path / "snap-web-5.png"
    assert pic.render("<p>hi</p>", str(out)) is None
    assert out.read_bytes().startswith(b"\x89PNG")
    assert sorted(p.name for p in tmp_path.iterdir()) == ["snap-web-5.png", "wkhtmltoimage"]   # no page copy left


def test_collector_records_why_a_box_has_no_picture():
    src = open(os.path.join(REPO, "scoring/overview/collector.py")).read()
    assert '"snap_why": dict(snap_why)' in src and '"snaps": dict(snaps)' in src
    assert "the organizers do not show this page" in src and "the page did not answer" in src


def test_deploy_installs_a_renderer():
    assert "wkhtmltopdf" in open(os.path.join(REPO, "scoring/deploy.sh")).read()
