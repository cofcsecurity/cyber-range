"""scripts/range-watchdog.sh in dry-run mode: no AWS, nothing destroyed (docs/scale-plan.md, live testing)."""
import os, pathlib, shutil, subprocess, time
ROOT = pathlib.Path(__file__).resolve().parent.parent


def tree(tmp):
    (tmp / "scripts").mkdir(); (tmp / "docs").mkdir()
    shutil.copy(ROOT / "scripts/range-watchdog.sh", tmp / "scripts/range-watchdog.sh")
    (tmp / "docs/scale-plan.md").write_text("# plan\n"); (tmp / ".range-selection.env").write_text("X=1\n")
    return tmp


def run(tmp, env=None, minutes=0, bg=False):
    e = dict(os.environ, RW_POLL="1", **(env or {}))
    cmd = ["bash", str(tmp / "scripts/range-watchdog.sh"), "--dry-run", "--minutes", str(minutes)]
    return subprocess.Popen(cmd, cwd=tmp, env=e) if bg else subprocess.run(cmd, cwd=tmp, env=e, capture_output=True, text=True, timeout=30)


def test_deadline_fires_and_writes_the_note(tmp_path):
    t = tree(tmp_path); (t / ".range-live-progress.md").write_text("- check 1 verified\n")
    assert run(t).returncode == 0
    log = (t / ".range-watchdog.log").read_text()
    assert "armed" in log and "FIRING (deadline)" in log and "would run scripts/range-down.sh" in log and "check-leaks.sh --expect-down" in log
    note = (t / "INCOMPLETE-LIVE-TEST.md").read_text()
    assert "LIVE TEST DID NOT FINISH" in note and "check 1 verified" in note and "destroyed by the watchdog" in note
    assert "LIVE TEST DID NOT FINISH" in (t / "docs/scale-plan.md").read_text()
    assert (t / ".range-selection.env").exists()          # a dry run deletes nothing


def test_done_sentinel_exits_quietly(tmp_path):
    t = tree(tmp_path); p = run(t, minutes=60, bg=True); time.sleep(2)
    assert (t / ".range-watchdog.pid").read_text().strip() == str(p.pid) or p.poll() is None
    (t / ".range-watchdog.done").write_text("")
    assert p.wait(timeout=20) == 0
    assert not (t / "INCOMPLETE-LIVE-TEST.md").exists() and "exiting quietly" in (t / ".range-watchdog.log").read_text()
    assert not (t / ".range-watchdog.lock").exists()


def test_fire_file_fires_early(tmp_path):
    t = tree(tmp_path); p = run(t, minutes=60, bg=True); time.sleep(2)
    (t / ".range-watchdog.fire").write_text("")
    assert p.wait(timeout=20) == 0 and "FIRING (fire file)" in (t / ".range-watchdog.log").read_text()


def test_extending_the_deadline_file_delays_the_fire(tmp_path):
    t = tree(tmp_path); p = run(t, minutes=60, bg=True); time.sleep(2)
    (t / ".range-watchdog.deadline").write_text(str(int(time.time()) + 3))
    assert p.wait(timeout=20) == 0 and "FIRING (deadline)" in (t / ".range-watchdog.log").read_text()


def test_wrong_account_refuses(tmp_path):
    t = tree(tmp_path)
    run(t, {"RW_ACCOUNT": "111111111111"})
    assert "REFUSED" in (t / "INCOMPLETE-LIVE-TEST.md").read_text()
    assert "would run" not in (t / ".range-watchdog.log").read_text()


def test_second_instance_is_refused_by_the_lock(tmp_path):
    t = tree(tmp_path); p = run(t, minutes=60, bg=True); time.sleep(2)
    r = run(t)
    assert r.returncode == 3 and "already running" in r.stderr
    (t / ".range-watchdog.fire").write_text(""); p.wait(timeout=20)
