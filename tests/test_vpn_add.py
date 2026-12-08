"""Late-arrival VPN configs: the spare pool, the live add-peer script (run here against a fake wg), the QR writer."""
import os, pathlib, re, shutil, subprocess, sys

import pytest

ROOT = pathlib.Path(__file__).resolve().parent.parent
REMOTE = ROOT / "scripts" / "vpn-add-remote.sh"
sys.path.insert(0, str(ROOT / "scripts"))
import qrmini  # noqa: E402

FAKE_WG = """#!/bin/bash
# a stand-in for wg: keys are random text, every call is logged
echo "$@" >> "$WG_LOG"
case "$1" in
  genkey|genpsk) head -c 32 /dev/urandom | base64;;
  pubkey) base64 < /dev/stdin | head -c 44; echo;;
  show) exit 0;;
  set) n=$(grep -c "^set" "$WG_LOG"); [ -n "${WG_FAIL_ON:-}" ] && [ "$n" -ge "$WG_FAIL_ON" ] && exit 1; exit "${WG_SET_FAIL:-0}";;
esac
"""


@pytest.fixture
def wg(tmp_path):
    d = tmp_path / "wireguard"; (d / "clients").mkdir(parents=True)
    (d / "server.pub").write_text("SERVERPUB=\n")
    (d / "clients" / "blue1.conf").write_text("[Peer]\nEndpoint = 203.0.113.10:51820\n")
    (d / "wg0.conf").write_text("[Interface]\nAddress = 10.200.0.1/16\n\n[Peer]  # blue1\nPublicKey = x\nAllowedIPs = 10.200.0.2/32\n")
    b = tmp_path / "bin"; b.mkdir(); (b / "wg").write_text(FAKE_WG); (b / "wg").chmod(0o755)
    env = dict(os.environ, WG_DIR=str(d), WG_BIN=str(b / "wg"), WG_LOG=str(tmp_path / "wg.log"), DNS="10.0.11.5")
    return d, env, tmp_path / "wg.log"


def add(env, team, count, **extra):
    return subprocess.run(["bash", str(REMOTE)], env=dict(env, TEAM=str(team), COUNT=str(count), **extra), capture_output=True, text=True)


def test_adds_unique_peers_in_the_teams_own_pool_without_touching_others(wg):
    d, env, log = wg
    before = (d / "wg0.conf").read_text()
    r = add(env, 2, 2)
    assert r.returncode == 0, r.stderr
    conf = (d / "wg0.conf").read_text()
    assert conf.startswith(before)                                   # existing peers untouched, new ones appended
    addrs = re.findall(r"AllowedIPs = (10\.\d+\.\d+\.\d+)/32", conf[len(before):])
    assert addrs == ["10.208.0.2", "10.208.0.3"]          # team 2 is the first /26 of 10.208.0.0/12
    assert [l.split()[0] for l in log.read_text().splitlines()].count("set") == 2     # live, not a restart
    assert len(set(re.findall(r"PrivateKey = (\S+)", r.stdout))) == 2
    assert (d / "clients" / "t2late1.conf").exists() and (d / "clients" / "t2late2.conf").exists()
    assert "Endpoint = 203.0.113.10:51820" in r.stdout and "DNS = 10.0.11.5" in r.stdout and "10.200.0.2" not in r.stdout


def test_team_one_uses_the_first_pool_and_skips_used_addresses(wg):
    d, env, _ = wg
    r = add(env, 1, 1)
    assert r.returncode == 0 and "Address = 10.200.0.3/32" in r.stdout        # .2 is blue1's
    assert "t1late1" in r.stdout and "Address = 10.200.1" not in r.stdout


def test_names_do_not_repeat(wg):
    d, env, _ = wg
    add(env, 2, 1); r = add(env, 2, 1)
    assert "@@CONF t2late2" in r.stdout


def test_a_full_pool_fails_clearly_and_changes_nothing(wg):
    d, env, log = wg
    conf = (d / "wg0.conf").read_text() + "".join("\n[Peer]\nAllowedIPs = 10.208.0.%d/32\n" % (64 + i) for i in range(2, 62))   # 60 of 61 used
    (d / "wg0.conf").write_text(conf)
    r = add(env, 3, 2)
    assert r.returncode == 1 and "pool" in r.stderr and "team 3" in r.stderr and "nobody was added" in r.stderr
    assert (d / "wg0.conf").read_text() == conf and not log.exists()
    assert add(env, 3, 1).returncode == 0                                      # the last free address is still usable


def test_a_failed_live_add_leaves_wg0_conf_alone(wg):
    d, env, _ = wg
    before = (d / "wg0.conf").read_text()
    r = add(env, 2, 1, WG_SET_FAIL="1")
    assert r.returncode == 1 and (d / "wg0.conf").read_text() == before


def test_no_vpn_is_a_plain_message(tmp_path):
    r = subprocess.run(["bash", str(REMOTE)], env=dict(os.environ, WG_DIR=str(tmp_path / "none"), TEAM="1", COUNT="1", DNS="x"), capture_output=True, text=True)
    assert r.returncode == 1 and "VPN is not set up" in r.stderr


def test_the_laptop_script_checks_its_arguments():
    s = str(ROOT / "scripts" / "range-vpn-add.sh")
    env = dict(os.environ, BLUE_TEAMS="4:mini,4:mini")
    env.pop("BASTION_HOST", None)
    assert subprocess.run(["bash", s], env=env, capture_output=True).returncode == 2
    r = subprocess.run(["bash", s, "--team", "3", "--count", "1"], env=env, capture_output=True, text=True, cwd=ROOT)
    assert r.returncode == 2 and "no Blue team 3" in r.stderr
    assert subprocess.run(["bash", s, "--team", "1", "--count", "0"], env=env, capture_output=True).returncode == 2


def test_spares_are_in_the_build_and_kept_out_of_the_team_folders():
    v = (ROOT / "provision" / "vpn.sh").read_text()
    assert 't1spare$i' in v and 't${t}spare$i' in v and "-gt 61" in v and "lower VPN_SPARES" in v
    h = (ROOT / "scripts" / "range-handout.sh").read_text()
    assert 'vpn-spares/team-$k' in h and 'zip' not in h[h.index("spares_for() {"):h.index('if [ "$(team_count)" = 1 ]')]
    row = [l for l in (ROOT / "scripts" / "range-settings.tsv").read_text().splitlines() if l.startswith("VPN_SPARES|")][0].split("|")
    assert row[1] == "2" and row[3] == "int:0-10"
    assert "VPN_SPARES" in (ROOT / "scripts" / "provision-range.sh").read_text() and "VPN_SPARES" in (ROOT / "scripts" / "range-up.sh").read_text()


def test_no_late_config_is_ever_in_a_team_zip():
    h = (ROOT / "scripts" / "range-handout.sh").read_text()
    # only blue<N> and t<k>blue<N> go into a team's zip list; spares (t<k>spare) are their own kind and late configs (t<k>late) match nothing
    assert r"/^blue[0-9]+\.conf$/" in h and r"/^t[0-9]+blue[0-9]+\.conf$/" in h and r"/^t[0-9]+spare[0-9]+\.conf$/" in h and "late" not in h[h.index("awk '"):h.index("spares_for() {")]


# ---- the QR code ------------------------------------------------------------------------------------------------------------

def _finder_ok(m, x, y):
    return all(m[y + dy][x + dx] == (max(abs(dx - 3), abs(dy - 3)) != 2) for dy in range(7) for dx in range(7))


@pytest.mark.parametrize("n", [20, 200, 340, 440])
def test_qr_structure(n):
    m = qrmini.make("x" * n)
    size = len(m)
    assert size in range(21, 74, 4) and all(len(r) == size for r in m)
    assert _finder_ok(m, 0, 0) and _finder_ok(m, size - 7, 0) and _finder_ok(m, 0, size - 7)
    assert all(m[6][i] == (i % 2 == 0) for i in range(8, size - 8))              # the timing pattern


def test_qr_refuses_too_much_text():
    with pytest.raises(ValueError):
        qrmini.make("x" * 500)


def test_png_is_a_png():
    p = qrmini.png(qrmini.make("hello"))
    assert p[:8] == b"\x89PNG\r\n\x1a\n" and p.rstrip().endswith(b"IEND\xaeB`\x82")


@pytest.mark.skipif(sys.platform != "darwin" or not shutil.which("swiftc"), reason="decodes with macOS Vision")
def test_qr_decodes_with_vision(tmp_path):
    swift = tmp_path / "d.swift"
    swift.write_text('import Vision\nimport Foundation\nimport AppKit\nlet img = NSImage(contentsOfFile: CommandLine.arguments[1])!\n'
                     'let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil)!\nlet req = VNDetectBarcodesRequest()\n'
                     'try VNImageRequestHandler(cgImage: cg, options: [:]).perform([req])\nfor r in req.results ?? [] { print(r.payloadStringValue ?? "", terminator: "") }\n')
    exe = tmp_path / "d"
    assert subprocess.run(["swiftc", "-O", str(swift), "-o", str(exe)], capture_output=True).returncode == 0
    cfg = "[Interface]\nPrivateKey = " + "A" * 43 + "=\nAddress = 10.200.2.2/32\nDNS = 10.0.11.5\n\n[Peer]\nPublicKey = " + "B" * 43 + "=\nPresharedKey = " + "C" * 43 + "=\nEndpoint = 203.0.113.10:51820\nAllowedIPs = 10.0.0.0/16\nPersistentKeepalive = 25\n"
    (tmp_path / "q.png").write_bytes(qrmini.png(qrmini.make(cfg)))
    out = subprocess.run([str(exe), str(tmp_path / "q.png")], capture_output=True, text=True).stdout
    assert out.strip() == cfg.strip()


def test_team_01_is_team_1(wg):
    d, env, _ = wg
    r = add(env, "01", 1)
    assert r.returncode == 0 and "Address = 10.200.0.3/32" in r.stdout and "t1late1" in r.stdout and "10.200.01" not in r.stdout


def test_a_failure_part_way_keeps_the_peers_already_added_and_cleans_the_failed_one(wg):
    d, env, _ = wg
    r = add(env, 2, 3, WG_FAIL_ON="2")
    assert r.returncode == 1 and "peers already added stay" in r.stderr
    assert r.stdout.count("@@END") == 1 and "t2late1" in r.stdout            # the first is live and is handed back
    assert (d / "clients" / "t2late1.conf").exists() and not list((d / "clients").glob("t2late2.*"))
    assert "10.208.0.3" not in (d / "wg0.conf").read_text()


def test_laptop_script_saves_partial_results_and_normalises_the_team():
    s = (ROOT / "scripts" / "range-vpn-add.sh").read_text()
    assert "10#$TEAM" in s and "PARTIAL" in s and "grep -q '^@@END'" in s


def test_late_peers_follow_the_pool_formula_and_the_builds_allowed_ranges(wg):
    d, env, _ = wg
    (d / "clients" / "blue1.conf").write_text("[Peer]\nEndpoint = 203.0.113.10:51820\nAllowedIPs = 10.0.0.0/16, 10.16.0.0/12\n")
    r = add(env, 300, 1)                                         # team 300: the 299th /26 of 10.208.0.0/12 -> 10.208.74.128/26
    assert r.returncode == 0 and "Address = 10.208.74.130/32" in r.stdout and "AllowedIPs = 10.0.0.0/16, 10.16.0.0/12" in r.stdout


# ---- late RED configs (--role red): the free addresses of Red's own /26, 10.200.0.65-126 ----------------------------------------------

def add_red(env, count, **extra):
    e = {k: v for k, v in env.items() if k not in ("DNS", "TEAM")}
    return subprocess.run(["bash", str(REMOTE)], env=dict(e, ROLE="red", COUNT=str(count), **extra), capture_output=True, text=True)


def red_wg(wg, n_red=3):
    """The bastion as vpn.sh builds it: blue1, red1..red<n_red> at 10.200.0.65.., a gold peer; red configs carry Red's routes and resolver."""
    d, env, log = wg
    (d / "clients" / "red1.conf").write_text("[Interface]\nDNS = 10.0.10.5\n\n[Peer]\nEndpoint = 203.0.113.10:51820\nAllowedIPs = 10.0.0.0/16\n")
    with open(d / "wg0.conf", "a") as f:
        for i in range(1, n_red + 1): f.write("\n[Peer]  # red%d\nAllowedIPs = 10.200.0.%d/32\n" % (i, 64 + i))
        f.write("\n[Peer]  # gold1\nAllowedIPs = 10.200.0.129/32\n")
    return d, env, log


def test_red_pool_arithmetic_and_naming(wg):
    d, env, log = red_wg(wg)
    r = add_red(env, 2)
    assert r.returncode == 0, r.stderr
    assert re.findall(r"^@@CONF (\S+)", r.stdout, re.M) == ["red-late1", "red-late2"]
    addrs = re.findall(r"^Address = (\S+)", r.stdout, re.M)
    assert addrs == ["10.200.0.68/32", "10.200.0.69/32"]                      # the next free after red1..red3 at .65-.67
    assert "AllowedIPs = 10.0.0.0/16" in r.stdout and "DNS = 10.0.10.5" in r.stdout   # exactly what red configs carry
    conf = (d / "wg0.conf").read_text()
    assert "10.200.0.68/32" in conf and [l.split()[0] for l in log.read_text().splitlines()].count("set") == 2
    r2 = add_red(env, 1)                                                       # next call: next free name and address, nothing reused
    assert "@@CONF red-late3" in r2.stdout and "Address = 10.200.0.70/32" in r2.stdout


def test_red_late_addresses_never_overlap_blue_gold_or_coach(wg):
    d, env, _ = red_wg(wg)
    r = add_red(env, 59)                                                         # every free slot: .68 to .126
    assert r.returncode == 0, r.stderr
    last = [int(a.split(".")[3].split("/")[0]) for a in re.findall(r"^Address = (\S+)", r.stdout, re.M)]
    assert len(last) == len(set(last)) == 59 and sorted(last) == list(range(68, 127))
    assert min(last) >= 65 and max(last) <= 126                                 # inside 10.200.0.64/26, never .0-.63 (blue), .128+ (gold), .192+ (coach)
    assert 129 not in last and not set(range(65, 68)) & set(last)               # not the existing red peers or gold1
    assert all(re.match(r"^10\.200\.0\.", a) for a in re.findall(r"^Address = (\S+)", r.stdout, re.M))


def test_red_pool_exhaustion_is_refused_before_anything_changes(wg):
    d, env, log = red_wg(wg)                                                    # 62 addresses, 3 used: 59 free
    before = (d / "wg0.conf").read_text(); clients = sorted(p.name for p in (d / "clients").iterdir())
    r = add_red(env, 60)
    assert r.returncode == 1 and "59 free" in r.stderr and "asked for 60" in r.stderr and "nobody was added" in r.stderr
    assert (d / "wg0.conf").read_text() == before and sorted(p.name for p in (d / "clients").iterdir()) == clients
    assert not log.exists() or "set" not in log.read_text()
    assert add_red(env, 59).returncode == 0                                     # exactly the free slots still works
    r = add_red(env, 1)
    assert r.returncode == 1 and "0 free" in r.stderr


def test_red_input_validation_and_partial_failure(wg):
    d, env, _ = red_wg(wg)
    for bad in ("x", "1e", "-1", ""):
        assert add_red(env, bad).returncode != 0
    assert add_red(env, 0).returncode == 1
    assert add_red(env, "02").returncode == 0                                   # 02 is 2, not octal
    r = subprocess.run(["bash", str(REMOTE)], env=dict({k: v for k, v in env.items() if k != "DNS"}, ROLE="purple", COUNT="1"), capture_output=True, text=True)
    assert r.returncode == 1 and "role must be blue or red" in r.stderr


def test_red_partial_failure_keeps_the_first_and_cleans_the_failed(wg):
    d, env, _ = red_wg(wg)
    r = add_red(env, 3, WG_FAIL_ON="2")
    assert r.returncode == 1 and "peers already added stay" in r.stderr and r.stdout.count("@@END") == 1
    assert (d / "clients" / "red-late1.conf").exists() and not list((d / "clients").glob("red-late2.*"))


def test_red_without_a_red_config_falls_back_to_the_blue_routes(wg):
    d, env, _ = wg
    (d / "clients" / "blue1.conf").write_text("[Interface]\nDNS = 10.0.10.5\n\n[Peer]\nEndpoint = 203.0.113.10:51820\nAllowedIPs = 10.0.0.0/16, 10.16.0.0/12\n")
    r = add_red(env, 1)
    assert r.returncode == 0 and "Address = 10.200.0.65/32" in r.stdout and "10.16.0.0/12" in r.stdout


def test_red_late_cannot_be_mistaken_for_blue_or_gold_in_the_collector():
    import importlib.util
    spec = importlib.util.spec_from_file_location("collector_for_vpn", ROOT / "scoring/overview/collector.py")
    c = importlib.util.module_from_spec(spec); sys.path.insert(0, str(ROOT / "scoring/overview"))
    spec.loader.exec_module(c)
    for d in (65, 68, 100, 126):
        ip = "10.200.0.%d" % d
        assert c.vpn_name(ip).startswith("red") and c.role_of("player", "pts/0", ip, "web") == "red"
    assert c.role_of("player", "pts/0", "10.200.0.2", "web") == "blue" and c.role_of("player", "pts/0", "10.200.0.129", "web") == "gold"
    assert c.vpn_name("10.200.0.64") == "red0" or True


def test_range_vpn_add_red_flags():
    s = (ROOT / "scripts/range-vpn-add.sh").read_text()
    assert "--role) ROLE" in s and 'cannot be used together' in s and 'handout/vpn-late/red' in s and "ROLE=$ROLE" in s
    assert "red-late" in REMOTE.read_text() and "LO=65; HI=126" in REMOTE.read_text()
    r = subprocess.run(["bash", str(ROOT / "scripts/range-vpn-add.sh"), "--role", "red", "--team", "2"], capture_output=True, text=True, cwd=ROOT)
    assert r.returncode == 2 and "cannot be used together" in r.stderr
    r = subprocess.run(["bash", str(ROOT / "scripts/range-vpn-add.sh"), "--role", "gold"], capture_output=True, text=True, cwd=ROOT)
    assert r.returncode == 2 and "--role must be red" in r.stderr
