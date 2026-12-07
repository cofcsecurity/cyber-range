"""Blue teams: the shell helpers and the Terraform spec parse the same way (docs/multi-team.md)."""
import subprocess, pathlib

ROOT = pathlib.Path(__file__).resolve().parent.parent


def lib(spec, expr, extra=""):
    env = {"BLUE_TEAMS": spec, "PATH": "/usr/bin:/bin"}
    out = subprocess.run(["bash", "-c", f"source {ROOT}/scripts/lib-teams.sh; {extra} {expr}"],
                         capture_output=True, text=True, env=env, check=True)
    return out.stdout.strip()


def test_default_is_one_full_team():
    assert lib("", "team_count; team_prefix 1; team_user 1; team_boxes 1; team_level 1") == "1\n10.0.10\nplayer\n10\nEven"


def test_two_mini_teams():
    assert lib("4:mini,4:mini", "team_prefix 2; team_user 2; team_boxes 2; team_pressure 2") == "10.0.11\nplayer2\n5\n1.00"


def test_pressure_levels():
    assert lib("4:full", "team_level 1") == "Hard"
    assert lib("8:mini", "team_level 1") == "Easy"


def test_cadence_clamped():
    assert lib("4:full", "team_cadence 1") == "10"
    assert lib("8:mini", "team_cadence 1") == "40"
    assert lib("1:full", "team_cadence 1") == "10"


def test_windows_off_drops_boxes():
    assert lib("8:full", "team_boxes 1", "ENABLE_WINDOWS=0") == "6"
