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
    # the umask is set only inside the pipe-pane command, never before the exec that starts the player's shell
    assert not re.search(r"^umask 077", s, re.M) and "umask 077; cat" in s
    # accounts created after provisioning get their own log on demand through a no-argument root helper
    assert "/opt/whiteteam/mklog" in s and "SUDO_UID" in s and "-L \"$f\"" in s
    assert "whiteteam" in read("provision/users.sh")


def test_windows_pictures_are_not_world_modifiable():
    s = read("scoring/overview/whiteteam-win.ps1")
    # no shared folder a player could pre-create another's picture in: each picture lives in the player's own profile
    assert "Users:(OI)(CI)M" not in s and "Users:(WD,AD)" not in s and "LOCALAPPDATA" in s
    assert "AppData\\Local\\whiteteam\\snap.jpg" in read("scoring/overview/coach_capture.py")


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


def test_coach_vpn_role_reaches_only_ssh_on_the_scoring_box():
    s = read("provision/vpn.sh")
    # a coach pool of its own, accepted only for tcp 22 to the scoring box, then dropped; one config per coach
    assert "-s 10.200.0.192/26 -d 10.0.20.10 -p tcp --dport 22 -j ACCEPT" in s
    assert "-s 10.200.0.192/26 -j DROP" in s
    assert 'mkclient "coach$i"' in s and "10.0.20.10/32" in s
    # it sits before the final catch-all drop and the coach never gets gold's whole-range rule
    assert s.index("10.200.0.192/26 -j DROP") < s.index("T -A RANGE_VPN -j DROP")
    assert "-s 10.200.0.192/26 -d 10.0.0.0/16" not in s
    assert "VPN_COACH_CLIENTS" in read("scripts/provision-range.sh")
    for f in ("docs/coach-view.md", "scripts/coach-tunnel.sh", "scoring/deploy.sh"):
        assert "over the gold VPN" not in read(f)


def test_coach_tunnel_refuses_unix_socket_forwarding():
    assert "AllowStreamLocalForwarding no" in read("scoring/deploy.sh")


def test_cost_script_reads_the_cap_file_and_selector_bounds_match_the_vpn():
    import subprocess, os
    r = subprocess.run(["bash", str(ROOT / "scripts/range-cost.sh")], capture_output=True, text=True,
                       env={**os.environ, "BLUE_TEAMS": ",".join(["4:mini"] * 7), "RANGE_COST_ENV": "1"})
    assert "over the cap of 6" in r.stdout + r.stderr
    # players per team: 1 to 60, the most a team's VPN pool holds (provision/vpn.sh)
    sel = read("scripts/range-select.sh")
    assert "([1-9]|[1-5][0-9]|60)" in sel and "[1-9][0-9]*:" not in sel
    assert "at most 60 configs per team" in read("provision/vpn.sh")


def test_provision_timeout_stops_the_remote_script_too():
    s = read("scripts/provision-range.sh")
    # the remote half runs under timeout (its own backstop) with a tag; the watchdog names that tag to the box before it kills ssh
    assert "sudo timeout -k 15" in s and "PROV_TAG=" in s and "pkill -TERM -f 'PROV_TAG=$tag'" in s
    assert s.count('"$(remote_bash)"') == 3 and '"sudo bash -s"' not in s
    assert re.search(r"stop_remote \"\$r\" \"\$n\"; kill_tree \"\$p\"", s)   # the box is told first, so the host is clean before the next row
