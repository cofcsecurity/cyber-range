"""What players are handed: the credential list (no password works twice) and the Discord message."""
import csv
import os
import shutil
import stat
import subprocess

import pytest

from conftest import REPO


def test_no_password_is_shared_between_accounts():
    rows = list(csv.reader(open(os.path.join(REPO, "setups/acme/users.csv"))))
    head, rows = rows[0], rows[1:]
    pw = head.index("password")
    seen = {}
    for r in rows:
        if r and r[pw]:
            assert r[pw] not in seen, "%s/%s and %s share a password" % (r[0], r[1], seen[r[pw]])
            seen[r[pw]] = "%s/%s" % (r[0], r[1])


def test_credential_list_builds(tmp_path):
    out = tmp_path / "creds.txt"
    r = subprocess.run([os.path.join(REPO, "scripts/range-creds.sh"), str(out)], capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    lines = out.read_text().splitlines()[2:]
    assert len(lines) > 10 and all(len(l.split()) == 2 for l in lines)


@pytest.fixture
def fake_terraform(tmp_path):
    """A terraform that answers `output -raw NAME` with made-up build values."""
    tf = tmp_path / "bin" / "terraform"
    tf.parent.mkdir()
    tf.write_text('#!/bin/sh\ncase "$3" in bastion_public_ip) echo 198.51.100.10;; scoring_public_ip) echo 198.51.100.20;;'
                  ' scoring_private_ip) echo 10.0.20.10;; spectator_url) echo https://198.51.100.20:8090;; *) exit 1;; esac\n')
    tf.chmod(tf.stat().st_mode | stat.S_IEXEC)
    return tf.parent


def message(path, **env):
    """Run the script in a copy of the files it reads, so a local .range-selection.env does not leak in."""
    root = path.parent / "repo"
    for f in ("scripts/range-discord.sh", "scripts/range-creds.sh", "docs/organizers/discord-message.md",
              "setups/acme/users.csv", "provision/range.env"):
        (root / f).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(os.path.join(REPO, f), root / f)
    e = {**os.environ, "PATH": "%s:%s" % (path, os.environ["PATH"]), **env}
    r = subprocess.run([str(root / "scripts/range-discord.sh")], capture_output=True, text=True, env=e, cwd=root)
    assert r.returncode == 0, r.stderr
    return r.stdout


def test_discord_message_with_vpn_and_spectator(fake_terraform):
    m = message(fake_terraform, ENABLE_VPN="1")
    assert "{{" not in m and "<!--" not in m
    assert "198.51.100.10" in m and "https://198.51.100.20" in m and "https://198.51.100.20:8090" in m
    assert "WireGuard" in m


def test_discord_message_drops_what_the_build_lacks(fake_terraform):
    m = message(fake_terraform, ENABLE_VPN="0", ENABLE_SPECTATOR="0")
    assert "{{" not in m and "<!--" not in m
    assert ":8090" not in m and "WireGuard" not in m
