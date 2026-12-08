"""Blue teams: the shell helpers and the Terraform spec parse the same way (docs/multi-team.md)."""
import subprocess, pathlib

ROOT = pathlib.Path(__file__).resolve().parent.parent


def lib(spec, expr, extra=""):
    env = {"BLUE_TEAMS": spec, "PATH": "/usr/bin:/bin"}
    out = subprocess.run(["bash", "-c", f"source {ROOT}/scripts/lib-teams.sh; {extra} {expr}"],
                         capture_output=True, text=True, env=env, check=True)
    return out.stdout.strip()


def test_default_is_one_full_team():
    assert lib("", "team_count; team_prefix 1; team_users 1; team_boxes 1; team_level 1") == "1\n10.0.10\nblue1 blue2 blue3 blue4 blue5 blue6 blue7 blue8\n10\nEven"


def test_two_mini_teams():
    assert lib("4:mini,4:mini", "team_prefix 2; team_users 2; team_boxes 2; team_pressure 2") == "10.0.11\nt2blue1 t2blue2 t2blue3 t2blue4\n5\n1.00"


def test_pressure_levels():
    assert lib("4:full", "team_level 1") == "Hard"
    assert lib("8:mini", "team_level 1") == "Easy"


def test_cadence_clamped():
    assert lib("4:full", "team_cadence 1") == "10"
    assert lib("8:mini", "team_cadence 1") == "40"
    assert lib("1:full", "team_cadence 1") == "10"


def test_windows_off_drops_boxes():
    assert lib("8:full", "team_boxes 1", "ENABLE_WINDOWS=0") == "6"


def test_player_logins_are_jailed_to_their_own_network(tmp_path):
    import subprocess, os
    conf = tmp_path / "jail.conf"
    conf.write_text("root 10.0.11.0/24 80,443\n")
    out = subprocess.run(["bash", "provision/player-jail.sh", "print"], capture_output=True, text=True,
                         env=dict(os.environ, JAIL_CONF=str(conf), JAIL_DEST="iptables")).stdout
    assert "-d 10.0.11.0/24 -j ACCEPT" in out and "-j REJECT" in out and "--uid-owner 0" in out
    assert "10.0.12.0" not in out


def test_coach_login_is_not_forced_into_the_player_shell():
    s = open("provision/whiteteam-shell.sh").read()
    assert "!redplayer,!blue*,!t*blue*,!wt-coach" in s
    u = open("provision/users.sh").read()
    assert "range-player-jail add" in u and "nmap" not in u.replace("nmap on", "")


def test_each_blue_player_has_a_jump_box_login_of_their_own(tmp_path):
    """range-teams.py: team k gets t<k>blue<i> for each of its players, every password different from every other login's in the range."""
    import csv, shutil, subprocess, sys
    root = tmp_path / "repo"; root.mkdir()
    for d in ("scripts", "setups", "provision", "docs"):
        shutil.copytree(ROOT / d, root / d, ignore=shutil.ignore_patterns("__pycache__", "screenshots", "examples", "*.pdf"))
    subprocess.run([sys.executable, str(root / "scripts/range-teams.py"), "3:mini,2:mini,4:full"], check=True, capture_output=True)
    base = list(csv.DictReader(open(ROOT / "setups/acme/users.csv")))
    assert [r["user"] for r in base if r["box"] == "bastion"] == ["blue%d" % i for i in range(1, 9)] + ["redplayer"]
    allpw = [r["password"] for r in base]
    for k, n in ((2, 2), (3, 4)):
        rows = list(csv.DictReader(open(root / ".teams" / ("team-%d" % k) / "setups/acme/users.csv")))
        assert [r["user"] for r in rows if r["box"] == "bastion"] == ["t%dblue%d" % (k, i) for i in range(1, n + 1)]
        allpw += [r["password"] for r in rows]
    assert len(allpw) == len(set(allpw))           # no password works on two logins, across all teams
    assert "player" not in {r["user"] for r in base}


def test_jump_box_script_gives_each_login_its_own_sshd_block():
    u = open(ROOT / "provision/users.sh").read()
    assert "for u in $PLAYER_USERS" in u and "Match User $u" in u and "Match User $PLAYER_USER\n" not in u
    assert 'range-player-jail add "$u"' in u
