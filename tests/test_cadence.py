"""Stage 3: Caldera cadence is a global cap that scales with the team count (no hard-coded team limit)."""
import re
import subprocess
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent


def sh(expr):
    return subprocess.run(["bash", "-c", f". {REPO}/scripts/range-timing.sh; {expr}"],
                          capture_output=True, text=True, check=True).stdout.strip()


def iv(base, p, n, op=2, par=4):
    return int(sh(f"team_interval {base} {p} {n} {op} {par}"))


def test_small_ranges_unchanged():
    # cap = n*2/4 minutes: under the 5 minute floor up to 10 teams
    assert iv(20, 1, 1) == 20 and iv(20, 2, 6) == 10 and iv(4, 1, 6) == 5


def test_pressure_still_applies():
    assert iv(20, 0.5, 3) == 40 and iv(20, 2, 3) == 10 and iv(20, 9, 3) == 10


def test_cap_grows_with_teams():
    assert iv(20, 1, 100) == 50 and iv(20, 1, 300) == 150 and iv(20, 1, 1260) == 630
    vals = [iv(20, 2, n) for n in (10, 50, 100, 300, 1000)]
    assert vals == sorted(vals)


def test_more_workers_lower_the_cap():
    assert iv(20, 1, 300, 2, 30) == 20 and iv(20, 1, 300, 2, 0) == 600  # workers floor at 1


def test_offsets_spread_teams_over_one_interval():
    offs = [int(sh(f"team_offset 60 6 {i}")) for i in range(6)]
    assert offs == [0, 10, 20, 30, 40, 50]
    assert int(sh("team_offset 60 0 0")) == 0


def test_three_copies_agree():
    # provision/caldera.sh and event-start.sh must use the same cap as range-timing.sh
    cal = (REPO / "provision/caldera.sh").read_text()
    m = re.search(r"^iv_for\(\) \{(.*)\}$", cal, re.M)
    assert m and "CALDERA_OP_MIN" in cal and "CALDERA_PARALLEL_OPS" in cal
    ev = (REPO / "scripts/event-start.sh").read_text()
    assert "team_interval" in ev and "team_offset" in ev and "awk -v iv=\"$base_iv\"" not in ev
    for n, p in ((3, 1.5), (100, 1), (300, 2)):
        script = f'BASE_IV=20; TP=({" ".join(["x"] * n)}); CALDERA_OP_MIN=2; CALDERA_PARALLEL_OPS=4; iv_for() {{{m.group(1)}}}; iv_for {p}'
        got = subprocess.run(["bash", "-c", script], capture_output=True, text=True, check=True).stdout.strip()
        assert int(got) == iv(20, p, n)
