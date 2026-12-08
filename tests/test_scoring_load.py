"""Stage 3: scoring workers and round time follow the number of checks (no team limit)."""
import importlib.util
import os
import subprocess
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
spec = importlib.util.spec_from_file_location("scoring_load", os.path.join(REPO, "scoring/scoring_load.py"))
sl = importlib.util.module_from_spec(spec); spec.loader.exec_module(sl)


def test_small_range_one_worker_default_round():
    assert sl.plan(6 * 6) == (1, 60)


def test_workers_grow_with_checks():
    ws = [sl.plan(n * 6)[0] for n in (3, 10, 50, 100, 300)]
    assert ws == sorted(ws) and ws[0] == 1 and ws[-1] > ws[1]


def test_round_stretches_past_the_worker_cap_and_never_drops_checks():
    w, r = sl.plan(1260 * 6)
    assert w == sl.MAX_WORKERS and r > 60 and r % 30 == 0
    # the stretched round really does fit the work
    assert 1260 * 6 * sl.AVG_SEC <= w * sl.THREADS * r * sl.HEADROOM + 1e-6
    assert sl.plan(300 * 6, max_workers=100)[1] == 60 and sl.plan(0) == (1, 60)


def test_counts_checks_per_blue_team_from_a_rendered_file(tmp_path):
    f = tmp_path / "c.yaml"
    f.write_text("teams:\n- name: WhiteTeam\n- name: Blue\n  services:\n  - name: range-dns\n  - name: range-web\n"
                 "- name: Blue2\n  services:\n  - name: range-dns\n  - name: range-web\n  - name: range-db\n")
    assert sl.count_checks(str(f)) == 5
    out = subprocess.run([sys.executable, os.path.join(REPO, "scoring/scoring_load.py"), str(f)], capture_output=True, text=True, check=True).stdout
    assert "CHECKS=5" in out and "WORKER_REPLICAS=1" in out and "ROUND_SEC=60" in out


def test_cli_from_counts_and_deploy_uses_it():
    out = subprocess.run([sys.executable, os.path.join(REPO, "scoring/scoring_load.py"), "--teams", "300"], capture_output=True, text=True, check=True).stdout
    assert "CHECKS=1800" in out
    d = open(os.path.join(REPO, "scoring/deploy.sh")).read()
    assert "scoring_load.py" in d and "--scale worker=" in d
