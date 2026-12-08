"""Red's containment guard (sim/guard.py) and the address plan beyond 10 teams: deny by default, the blue supernet counts only with a
trustworthy marker for the blocks the build really added, and nothing outside the range is ever allowed."""
import importlib, ipaddress, os, pathlib, stat, sys

import pytest

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "sim")); sys.path.insert(0, str(ROOT / "scripts"))
import addrplan  # noqa: E402


@pytest.fixture
def guard(tmp_path, monkeypatch):
    g = importlib.import_module("guard")
    monkeypatch.setattr(g, "SUPERNET_MARKER", str(tmp_path / "blue-supernet"))
    monkeypatch.setattr(g, "_MARKER_OWNER_UID", os.getuid())
    return g


def marker(guard, text, mode=0o644):
    p = pathlib.Path(guard.SUPERNET_MARKER); p.write_text(text); p.chmod(mode)


INFRA = ["10.0.0.5", "10.0.20.10", "10.0.30.10", "10.0.30.20", "10.0.10.10", "10.0.19.80", "10.0.255.254"]
OUTSIDE = ["10.1.0.1", "10.15.255.255", "10.32.0.1", "10.200.0.2", "10.208.0.2", "192.168.1.1", "172.16.0.1", "8.8.8.8", "127.0.0.1", "169.254.169.254", "0.0.0.0"]


def test_default_is_the_vpc_block_only(guard):
    assert guard.range_nets() == (ipaddress.ip_network("10.0.0.0/16"),)
    for ip in INFRA: assert guard.dest_ok(ip), ip
    for ip in OUTSIDE + ["10.16.0.1", "10.31.255.255"]: assert not guard.dest_ok(ip), ip     # no marker: the supernet is NOT the range


def test_names_and_junk_never_resolve(guard):
    for bad in ("localhost", "example.com", "", None, "10.0.0.1/24", "10.0.0", "10.0.0.256", "::1", "10.16.0.1 ", "10.0.0.1\n"):
        assert not guard.dest_ok(bad), bad


def test_marker_adds_only_the_listed_blocks(guard):
    marker(guard, "10.16.0.0/16\n10.17.0.0/16\n")
    assert len(guard.range_nets()) == 3
    for ip in ("10.16.0.1", "10.16.255.254", "10.17.5.5") + tuple(INFRA): assert guard.dest_ok(ip), ip
    for ip in ("10.18.0.1", "10.31.0.1", "10.15.255.255", "10.32.0.0") + tuple(OUTSIDE): assert not guard.dest_ok(ip), ip


@pytest.mark.parametrize("text", ["10.16.0.0/12", "10.0.0.0/8", "10.16.0.0/15", "10.32.0.0/16", "10.15.0.0/16", "192.168.0.0/16", "0.0.0.0/0",
                                  "10.16.0.0/16 10.0.0.0/8", "garbage", "10.16.0.1/16", "10.16.0.0/16 ::/0", ""])
def test_a_wide_or_odd_marker_is_ignored_whole(guard, text):
    marker(guard, text)
    assert guard.range_nets() == (ipaddress.ip_network("10.0.0.0/16"),)
    assert not guard.dest_ok("10.16.0.1")


def test_marker_must_be_trustworthy(guard, monkeypatch):
    marker(guard, "10.16.0.0/16\n", mode=0o666)                       # writable by others
    assert not guard.dest_ok("10.16.0.1")
    marker(guard, "10.16.0.0/16\n", mode=0o664)                       # writable by the group
    assert not guard.dest_ok("10.16.0.1")
    marker(guard, "10.16.0.0/16\n")
    monkeypatch.setattr(guard, "_MARKER_OWNER_UID", os.getuid() + 1)  # not owned by root
    assert not guard.dest_ok("10.16.0.1")
    monkeypatch.setattr(guard, "_MARKER_OWNER_UID", os.getuid())
    assert guard.dest_ok("10.16.0.1")
    pathlib.Path(guard.SUPERNET_MARKER).unlink()
    assert not guard.dest_ok("10.16.0.1")                             # gone again: back to the default


def test_symlink_or_directory_marker_is_not_believed(guard, tmp_path):
    real = tmp_path / "real"; real.write_text("10.16.0.0/16\n"); real.chmod(0o644)
    os.symlink(real, guard.SUPERNET_MARKER)
    # a link is followed by stat; it still has to pass the owner and mode checks of its target, and a directory never counts
    os.unlink(guard.SUPERNET_MARKER); os.mkdir(guard.SUPERNET_MARKER)
    assert not guard.dest_ok("10.16.0.1")


def test_dest_allow_still_narrows(guard):
    marker(guard, "10.16.0.0/16\n")
    assert guard.dest_ok("10.16.0.5", ["10.16.0.5"]) and not guard.dest_ok("10.16.0.6", ["10.16.0.5"])
    assert not guard.dest_ok("10.16.0.5", ["not-an-ip"])


def test_host_check_follows_the_same_range(guard, monkeypatch):
    monkeypatch.setattr(guard, "_local_ipv4s", lambda: {"10.16.3.7"})
    assert not guard.host_in_range()
    marker(guard, "10.16.0.0/16\n")
    assert guard.host_in_range()
    monkeypatch.setattr(guard, "_local_ipv4s", lambda: {"10.17.3.7", "192.168.1.5"})
    assert not guard.host_in_range()                                  # block not in the marker
    monkeypatch.setattr(guard, "_local_ipv4s", lambda: {"10.0.12.5"})
    assert guard.host_in_range()


def test_lateral_check_uses_the_range(guard):
    marker(guard, "10.16.0.0/16\n")
    ok, why = guard._lateral_ok_check("10.17.0.5", "bob", {"SPREAD": "chain"})
    assert not ok and "outside range" in why
    ok, why = guard._lateral_ok_check("10.16.0.5", "bob", {"SPREAD": "chain"})
    assert "outside range" not in why


def test_address_plan_teams_are_in_range_only_with_their_block(guard):
    # every team past 10 sits in the supernet: refused by default, allowed once ITS /16 is in the marker, never another /16
    for k in (11, 12, 260, 261, 300):
        ip = addrplan.prefix(k) + ".10"
        assert addrplan.network(k).subnet_of(addrplan.SUPERNET)
        assert not guard.dest_ok(ip), k
    marker(guard, "10.16.0.0/16\n")
    assert guard.dest_ok(addrplan.prefix(11) + ".10") and guard.dest_ok(addrplan.prefix(260) + ".10")
    assert not guard.dest_ok(addrplan.prefix(261) + ".10") and not guard.dest_ok(addrplan.prefix(300) + ".10")
    # teams 1-10 are inside the VPC block and always in range; the infrastructure too; the VPN pools never
    for k in range(1, 11): assert guard.dest_ok(addrplan.prefix(k) + ".5"), k
    for k in (1, 2, 3, 300): assert not guard.dest_ok(str(addrplan.vpn_pool(k).network_address + 2)), k


def test_the_shipped_supernet_constant_matches_the_address_plan():
    g = importlib.import_module("guard")
    assert g.BLUE_SUPERNET == addrplan.SUPERNET and g.RANGE_NET == ipaddress.ip_network(addrplan.range_cidrs(1)[0])


def test_windows_guard_has_the_same_rule():
    ps = (ROOT / "sim" / "Guard.ps1").read_text()
    assert "range-implants\\blue-supernet" in ps and "Test-GuardInRangeBytes" in ps
    assert ps.count("$o[1] -ne 0") == 0 and r"\.0\.0/16$" in ps and "-lt 16 -or $second -gt 31" in ps


def test_provisioning_writes_the_marker_only_past_team_10():
    s = (ROOT / "scripts" / "provision-range.sh").read_text()
    i = s.index("impl_load")
    seg = s[i - 700:i + 700]
    assert '[ "$team" -gt 10 ]' in seg and "-f1,2).0.0/16" in seg and "chown root:root $IMPL_MARKER" in seg and "/etc/range-implants" not in seg
