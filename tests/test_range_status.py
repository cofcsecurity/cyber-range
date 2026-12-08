"""Build progress: scripts/range-status.py reads the build log (phases, percent, errors, the end)."""
import json
import os
import subprocess
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TOOL = os.path.join(REPO, "scripts", "range-status.py")


def _status(tmp_path, text, name="range-up-20260101-120000.log"):
    logs = tmp_path / "logs"
    logs.mkdir(exist_ok=True)
    path = logs / name
    path.write_text(text)
    r = subprocess.run([sys.executable, TOOL, "--json", "--log", str(path)], capture_output=True, text=True,
                       env=dict(os.environ, RANGE_LOG_DIR=str(logs)), timeout=30)
    return json.loads(r.stdout), r


START = '#progress start phases="terraform provision vpn scoring summary" scenarios="tier-1" t=1767268800\n'


def test_reads_terraform_progress(tmp_path):
    s, _ = _status(tmp_path, START + "#progress phase=terraform t=1767268800\nPlan: 4 to add, 0 to change, 0 to destroy.\n"
                   "a.b: Creation complete after 1s [id=1]\nc.d: Creation complete after 1s [id=2]\n")
    assert s["phase"] == "terraform" and s["detail"] == "2 of 4 resources"
    assert 0 < s["percent"] < 100


def test_finished_build_is_100_percent_with_summary(tmp_path):
    s, r = _status(tmp_path, START + "Plan: 1 to add, 0 to change, 0 to destroy.\na.b: Creation complete after 1s [id=1]\n"
                   "=============== Range is up (with VPN) ===============\nJumpbox: 1.2.3.4\n============================================\n"
                   "#progress end=ok warnings=0 t=1767269800\n")
    assert s["state"] == "ok" and s["percent"] == 100 and s["eta"] == 0
    assert any("Jumpbox" in x for x in s["summary"])
    assert r.returncode == 0


def test_failed_build_shows_the_terraform_error(tmp_path):
    s, r = _status(tmp_path, START + "Plan: 3 to add, 0 to change, 0 to destroy.\na.b: Creation complete after 1s [id=1]\n"
                   "│ Error: Provider produced inconsistent final plan\n"
                   '#progress end=failed reason="terraform stopped with an error (exit 1)" t=1767268900\n')
    assert s["state"] == "failed"
    assert "inconsistent final plan" in " ".join(s["errors"])
    assert s["phases"][0]["state"] == "failed"
    assert r.returncode == 0 or r.returncode == 1


def test_a_log_without_marks_is_read_as_well_as_it_can(tmp_path):
    s, _ = _status(tmp_path, "Plan: 2 to add, 0 to change, 0 to destroy.\na: Creation complete after 1s [id=1]\n"
                   "b: Creation complete after 1s [id=2]\n=== Range build finished: now ===\n[provision] dns (10.0.10.5)...\n")
    assert s["phase"] == "provision"
    assert [p["state"] for p in s["phases"]][0] == "done"


def test_a_terraform_error_in_a_build_that_went_on_is_not_hidden(tmp_path):
    s, _ = _status(tmp_path, "Plan: 2 to add, 0 to change, 0 to destroy.\n│ Error: Provider produced inconsistent final plan\n"
                   "=== Range build finished: now ===\n[provision] dns (10.0.10.5)...\n")
    assert s["errors"]


def test_no_build_found(tmp_path):
    logs = tmp_path / "empty"
    logs.mkdir()
    r = subprocess.run([sys.executable, TOOL, "--json"], capture_output=True, text=True,
                       env=dict(os.environ, RANGE_LOG_DIR=str(logs)), timeout=30)
    assert json.loads(r.stdout)["state"] == "none" and r.returncode == 4


def test_range_up_does_not_swallow_a_failed_apply():
    """The old block sat on the left of `|| STATUS=$?`, which turns set -e off, so a failed apply went on."""
    text = open(os.path.join(REPO, "scripts", "range-up.sh")).read()
    assert "} 2>&1 | tee \"$LOG_FILE\" || STATUS=$?" not in text
    assert "Terraform FAILED" in text and "mark end=failed" in text


def test_the_s3_bucket_tags_are_known_at_plan_time():
    text = open(os.path.join(REPO, "s3.tf")).read()
    assert "local.range_id" in text and text.count("local.range_id") == 1   # only the bucket name


def test_a_box_that_timed_out_shows_as_a_warning(tmp_path):
    s, _ = _status(tmp_path, START + "#progress phase=provision t=1767268900\n[provision] mysql (10.0.10.20)...\n"
                   "[provision] mysql: timed out after 20 min and was stopped\n"
                   "[provision] finished with failures: mysql (timed out)\n")
    assert any("mysql: timed out after 20 min" in w for w in s["warns"])
    assert any("finished with failures: mysql (timed out)" in w for w in s["warns"])
    assert s["warnings"] is True


def test_one_dead_box_cannot_hang_the_build():
    src = open(os.path.join(REPO, "scripts", "provision-range.sh")).read()
    assert "ServerAliveInterval=15 -o ServerAliveCountMax=4" in src
    assert src.count("$ALIVE") >= 2                      # the box connection and the bastion jump both
    assert "PROVISION_BOX_TIMEOUT:-1200" in src and "PROVISION_CALDERA_TIMEOUT:-2100" in src
    assert 'kill_tree "$p"' in src and "jobs -rp" not in src   # waits on the box jobs, not the watchdogs


def test_the_mysql_box_has_room_and_swap_from_boot():
    tf = open(os.path.join(REPO, "modules", "blue-team", "main.tf")).read()
    db = tf[tf.index('resource "aws_instance" "blue_CODB"'):]
    db = db[:db.index("\n}\n")]
    assert 'instance_type     = "t3.small"' in db
    assert "fallocate -l 1G /swapfile" in db and "user_data" in db
