"""Fixes from the branch review: shared sessions, log permissions, coach isolation, parallel rows, small leftovers."""
import pathlib, re, subprocess

from conftest import load

ROOT = pathlib.Path(__file__).resolve().parent.parent


def read(p): return (ROOT / p).read_text()


def test_every_login_gets_its_own_session_and_gold_is_never_wrapped():
    s = read("provision/whiteteam-shell.sh")
    assert 'new-session -s "wt-$(id -un)-$$"' in s and "new-session -A" not in s
    assert re.search(r"^Match User .*!gold", s, re.M)
    # the coach helper refuses organizer accounts whatever sessions exist, and matches session names exactly
    assert "gold|ubuntu|admin|ec2-user" in s and 'tm attach-session -t "=$S"' in s


def test_logs_are_not_world_writable_or_readable():
    s = read("provision/whiteteam-shell.sh")
    assert "1733" not in s and "install -d -m 711 -o root" in s and "chmod 600" in s and "umask 077" in s


def test_windows_pictures_are_not_world_modifiable():
    s = read("scoring/overview/whiteteam-win.ps1")
    assert "Users:(OI)(CI)M" not in s and "CREATOR OWNER" in s and "Users:(WD,AD)" in s


def test_websocket_checks_origin():
    s = read("scoring/overview/coach.py")
    assert 'request.headers.get("Origin"' in s and "abort(403)" in s


def test_coach_tunnel_login_is_tunnel_only():
    s = read("scoring/deploy.sh")
    blk = s[s.index("# BEGIN WHITE TEAM coach tunnel (docs"):s.index("# END WHITE TEAM coach tunnel\nCONF")]
    for need in ("Match User coach-tunnel", "AllowTcpForwarding local", "PermitOpen", "PermitTTY no", "ForceCommand /usr/sbin/nologin"):
        assert need in blk, need
    assert "127.0.0.1:%s localhost:%s" in s and "sudo" not in blk
    assert "range-ssh.sh scoring -L 8092" not in read("docs/coach-view.md")


def test_coach_service_cannot_read_the_organizer_files():
    s = read("scoring/deploy.sh")
    assert "usermod -a -G overview,overview-org -c \"Range coach view" not in s
    assert "overview-coachfeed" in s and "coachfeed" in read("scoring/overview/collector.py")


def test_domain_controller_is_not_shadowed():
    g = load("scoring/overview/coach_guac.py", "coach_guac_dc")
    assert g.is_dc("dc") and g.is_dc("dc-t2") and not g.is_dc("ws1") and not g.is_dc("dcx")


def test_rows_on_one_host_do_not_run_together():
    s = read("scripts/provision-range.sh")
    assert "one row per host at a time" in s and 'hosts+=("$hip")' in s


def test_bad_blue_teams_stops_the_plan():
    s = read("blue-teams.tf")
    assert 'resource "terraform_data" "blue_teams_valid"' in s and "precondition" in s and 'check "blue_teams_valid"' not in s
    assert "depends_on" in s


def test_scenario_stop_quotes_the_timer_glob():
    s = read("scripts/scenario-stop.sh")
    assert "stop 'caldera-attack*.timer'" in s and "CCMD=\"sudo" in s
    assert subprocess.run(["bash", "-n", str(ROOT / "scripts/scenario-stop.sh")]).returncode == 0


def test_docs_agree():
    assert "not built yet" not in read("docs/coach-view.md") and "nmap" not in read("docs/architecture.md")
