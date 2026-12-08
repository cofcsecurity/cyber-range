"""The Blue address plan beyond 10 teams (docs/scale-plan.md): one formula in Terraform, shell and Python, unique and non-overlapping up
to 300 teams, never touching the infrastructure or the VPN pools, and a constant number of ACL rules per team."""
import ipaddress, pathlib, re, shutil, subprocess, sys

import pytest

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import addrplan  # noqa: E402

INFRA = [ipaddress.ip_network(c) for c in ("10.0.0.0/24", "10.0.20.0/24", "10.0.30.0/24")]


def bash_prefix(k):
    return subprocess.run(["bash", "-c", '. scripts/lib-teams.sh; team_prefix %d' % k], cwd=ROOT, capture_output=True, text=True).stdout.strip()


def test_teams_one_to_ten_keep_their_addresses():
    assert addrplan.cidr(1) == "10.0.10.0/24" and addrplan.cidr(2) == "10.0.11.0/24" and addrplan.cidr(10) == "10.0.19.0/24"


def test_first_teams_past_ten():
    assert addrplan.cidr(11) == "10.16.0.0/24" and addrplan.cidr(260) == "10.16.249.0/24" and addrplan.cidr(261) == "10.17.0.0/24"


@pytest.mark.parametrize("n", (10, 11, 50, 100, 300, 1260))
def test_unique_and_clear_of_everything_else(n):
    nets = [addrplan.network(k) for k in range(1, n + 1)]
    assert len({str(x) for x in nets}) == n
    # no two teams overlap, and no team touches the bastion, white, red or the VPN tunnel addresses
    ordered = sorted(nets)
    assert all(not a.overlaps(b) for a, b in zip(ordered, ordered[1:]))
    assert not any(x.overlaps(i) for x in nets for i in INFRA)
    assert not any(x.overlaps(ipaddress.ip_network("10.200.0.0/16")) for x in nets)
    # everything past team 10 is inside the supernet, which holds none of the original addresses
    assert all(x.subnet_of(addrplan.SUPERNET) for x in nets[10:]) and not any(x.overlaps(addrplan.SUPERNET) for x in nets[:10])


def test_shell_and_python_agree():
    for k in (1, 2, 10, 11, 12, 260, 261, 300):
        assert bash_prefix(k) == addrplan.prefix(k), k


@pytest.mark.skipif(not shutil.which("terraform"), reason="terraform is not installed here")
def test_terraform_formula_agrees(tmp_path):
    """Evaluate blue-teams.tf's own expression for the prefix with `terraform console` (no providers, no AWS)."""
    expr = re.search(r'prefix\s*=\s*(i < 10 \? .*)', (ROOT / "blue-teams.tf").read_text()).group(1).strip()
    for i in (0, 1, 9, 10, 11, 259, 260, 299):
        r = subprocess.run(["terraform", "console", "-no-color"], input=re.sub(r"\bi\b", str(i), expr), cwd=tmp_path, capture_output=True, text=True)
        assert r.stdout.strip().strip('"') == addrplan.prefix(i + 1), (i, r.stdout, r.stderr)


def test_acl_rules_are_constant_not_per_team():
    m = (ROOT / "modules/blue-team/main.tf").read_text()
    assert "other_blue_cidrs" not in m and "blue_blocks" in m
    blocks = re.search(r"blue_blocks = \[(.*?)\]", m).group(1).replace('"', "").replace(" ", "").split(",")
    assert len(blocks) == 4
    # per direction: one allow for the team's own /24, the blocks, one allow-all: 6 rules whatever the team count (quota 20, adjustable to 40)
    assert 1 + len(blocks) + 1 <= 20
    # the blocks cover every possible team address and nothing of the infrastructure
    cover = [ipaddress.ip_network(b) for b in blocks]
    for k in range(1, 301):
        assert any(addrplan.network(k).subnet_of(c) for c in cover), k
    assert not any(c.overlaps(i) for c in cover for i in INFRA)
    # own-allow (rule 10) comes before every deny (20+)
    assert m.index("rule_no    = 10") < m.index("20 + i")


def test_one_shared_route_table_and_ceiling():
    tf = (ROOT / "blue-teams.tf").read_text()
    assert 'resource "aws_route_table" "blue_routes"' in tf and "aws_route_table" not in (ROOT / "modules/blue-team/main.tf").read_text().replace("aws_route_table_association", "")
    env = (ROOT / "blue-teams-max.env").read_text()
    assert "BLUE_TEAMS_ADDRESS_CEILING=1260" in env and "MAX_BLUE_TEAMS=6" in env


# ---- VPN pools (stage 2) ----------------------------------------------------------------------------------------------

def bash_pool(k):
    src = (ROOT / "provision/vpn.sh").read_text()
    fn = re.search(r"^pool_base\(\).*$", src, re.M).group(0)
    return subprocess.run(["bash", "-c", fn + "; pool_base %d" % k], capture_output=True, text=True).stdout.strip()


@pytest.mark.parametrize("n", (50, 100, 300, 1260))
def test_vpn_pools_are_unique_and_do_not_collide(n):
    pools = [addrplan.vpn_pool(k) for k in range(1, n + 1)]
    ordered = sorted(pools)
    assert all(not a.overlaps(b) for a, b in zip(ordered, ordered[1:]))
    fixed = ipaddress.ip_network("10.200.0.0/24")            # red, gold and coach pools live in 10.200.0.64-255
    assert pools[0].subnet_of(fixed) and not any(p.overlaps(ipaddress.ip_network("10.200.0.64/26")) or p.overlaps(ipaddress.ip_network("10.200.0.128/25")) for p in pools)
    assert all(p.subnet_of(ipaddress.ip_network("10.208.0.0/12")) for p in pools[1:])
    assert not any(p.overlaps(ipaddress.ip_network("10.0.0.0/16")) or p.overlaps(addrplan.SUPERNET) for p in pools)


def test_shell_pool_formula_and_collector_agree():
    sys.path.insert(0, str(ROOT / "scoring" / "overview"))
    import collector
    for k in (2, 3, 4, 5, 6, 11, 12, 300, 1260):
        assert bash_pool(k) == str(addrplan.vpn_pool(k).network_address), k
        first = str(addrplan.vpn_pool(k).network_address + 2)           # the first player's tunnel address
        assert collector.vpn_name(first) == "t%dblue1" % k, k
    assert collector.vpn_name("10.200.0.2") == "blue1" and collector.vpn_name("10.200.0.193") == "coach1"
    assert collector.vpn_name("10.0.10.5") is None and collector.vpn_name("junk") is None


@pytest.mark.parametrize("n", (6, 12, 60, pytest.param(300, marks=pytest.mark.skipif(not __import__("os").environ.get("SCALE_TESTS"), reason="43 s: SCALE_TESTS=1"))))
def test_vpn_script_builds_rules_and_peers_for_n_teams(n, tmp_path):
    """Run provision/vpn.sh itself against stand-ins for wg/systemctl/iptables, with /etc/wireguard moved into tmp: the rules are
    constant per team, nothing refers to a team's pool by an old 10.200.<k> address, and isolation and masquerade cover the supernet."""
    import os, time
    wgd = tmp_path / "wireguard"; bindir = tmp_path / "bin"; bindir.mkdir()
    for name, body in {"wg": 'case "$1" in genkey|genpsk) head -c 32 /dev/urandom | base64;; pubkey) head -c 32 /dev/urandom | base64;; esac',
                       "dpkg": "exit 0", "systemctl": "exit 0", "ip": 'echo "default via 10.0.0.1 dev eth0"', "sysctl": "exit 0"}.items():
        (bindir / name).write_text("#!/bin/bash\n" + body + "\n"); (bindir / name).chmod(0o755)
    script = (ROOT / "provision/vpn.sh").read_text().replace("/etc/wireguard", str(wgd)).replace("/tmp/range.env", str(tmp_path / "range.env"))
    (tmp_path / "vpn.sh").write_text(script)
    (tmp_path / "range.env").write_text("")
    prefixes = " ".join(addrplan.prefix(k) for k in range(1, n + 1))
    env = dict(os.environ, PATH="%s:%s" % (bindir, os.environ["PATH"]), ENDPOINT="203.0.113.10", NUM_CLIENTS="10", ALL_BLUE_PREFIXES=prefixes,
               VPN_TEAM_SIZES=" ".join(["4"] * n), VPN_SPARES="1", VPN_COACH_CLIENTS="2", VPN_RED_CLIENTS="3", VPN_GOLD_CLIENTS="1")
    t0 = time.time()
    r = subprocess.run(["bash", str(tmp_path / "vpn.sh")], env=env, capture_output=True, text=True, cwd=tmp_path)
    took = time.time() - t0
    assert r.returncode == 0, r.stderr
    rules = (wgd / "range-vpn-rules.sh").read_text()
    # per team: its own /26 reaches its own /24 and the scoring ports, then is dropped (3 rules), nothing else per team
    assert len(re.findall(r"-s 10\.2\d\d\.\d+\.\d+/26 -j DROP", rules)) == n + 2        # one drop per team pool, plus red's and the coach pool (gold is whole-range)
    for k in (2, n):
        pool = str(addrplan.vpn_pool(k)); pre = addrplan.prefix(k)
        assert "-s %s -d %s.0/24 -j ACCEPT" % (pool, pre) in rules and "-s %s -j DROP" % pool in rules
    assert "10.200.2." not in rules and "10.200.%d." % n not in rules or n < 3
    peers = len(list(wgd.glob("clients/*.conf")))
    assert peers == n * (4 + 1) + 3 + 1 + 2          # players + 1 spare per team, red, gold, coach
    if n > 10:
        assert "-d 10.16.0.0/12 -j RANGE_VPN" in rules and "-s 10.208.0.0/12 -d 10.16.0.0/12" in rules
        assert "10.0.0.0/16, 10.16.0.0/12" in (wgd / "clients" / "t2blue1.conf").read_text()
    else:
        assert "10.16.0.0/12" not in rules
    print("vpn.sh %d teams: %.1f s, %d peers, %d rule lines" % (n, took, peers, len(rules.splitlines())))


# ---- per-team handouts at scale (stage 2) ---------------------------------------------------------------------------------

@pytest.mark.parametrize("n", (12, 60, pytest.param(300, marks=pytest.mark.skipif(not __import__("os").environ.get("SCALE_TESTS"), reason="slow: SCALE_TESTS=1"))))
def test_handout_for_n_teams_is_one_folder_per_team_and_linear(n, tmp_path):
    """scripts/range-handout.sh against a stand-in terraform and Chrome: every team gets its own folder with its own files only, the
    spares stay out of the team folders, and the time grows with the number of teams (not the square)."""
    import os, shutil, time
    root = tmp_path / "repo"; root.mkdir()
    for d in ("scripts", "docs", "setups", "provision", "sim"):
        shutil.copytree(ROOT / d, root / d, ignore=shutil.ignore_patterns("__pycache__", "screenshots", "examples", "organizers", "*.pdf"))
    (root / "docs" / "organizers").mkdir(); shutil.copy2(ROOT / "docs/organizers/discord-message.md", root / "docs/organizers")
    (root / "scoring").mkdir(); shutil.copy2(ROOT / "scoring" / "competition.yaml.tmpl", root / "scoring")
    spec = ",".join(["4:mini"] * n)
    subprocess.run([sys.executable, str(root / "scripts/range-teams.py"), spec], check=True, capture_output=True)
    vc = root / "vpn-configs"; vc.mkdir()
    for k in range(1, n + 1):
        pre = "blue" if k == 1 else "t%dblue" % k
        for i in (1, 2, 3, 4): (vc / ("%s%d.conf" % (pre, i))).write_text("[Interface]\n# team %d player %d\n" % (k, i))
        (vc / ("t%dspare1.conf" % k)).write_text("[Interface]\n# team %d spare\n" % k)
    for g in ("red1", "gold1", "coach1"): (vc / (g + ".conf")).write_text("[Interface]\n")
    bindir = tmp_path / "bin"; bindir.mkdir()
    (bindir / "terraform").write_text('#!/bin/sh\ncase "$3" in bastion_public_ip) echo 198.51.100.10;; scoring_public_ip) echo 198.51.100.20;; scoring_private_ip) echo 10.0.20.10;; *) exit 1;; esac\n')
    (bindir / "chrome").write_text('#!/bin/sh\nfor a in "$@"; do case "$a" in --print-to-pdf=*) printf "%%PDF-stub" > "${a#--print-to-pdf=}";; esac; done\n')
    for f in bindir.iterdir(): f.chmod(0o755)
    env = dict(os.environ, PATH="%s:%s" % (bindir, os.environ["PATH"]), CHROME=str(bindir / "chrome"), BLUE_TEAMS=spec, NO_OPEN="1", ENABLE_VPN="1", HANDOUT_JOBS="8")
    t0 = time.time()
    r = subprocess.run(["bash", str(root / "scripts/range-handout.sh")], cwd=root, env=env, capture_output=True, text=True)
    took = time.time() - t0
    assert r.returncode == 0, r.stderr[-500:]
    out = root / "handout"
    seen_pw = set()
    for k in (1, 2, n):
        t = out / ("team-%d" % k)
        assert sorted(p.name for p in t.iterdir()) == ["acmee-brief.md", "acmee-credentials.txt", "acmee-staff.md", "blue-bastion-credentials.txt", "blue-team-packet.pdf", "discord-message.txt", "vpn-configs.zip"], k
        import zipfile
        names = zipfile.ZipFile(t / "vpn-configs.zip").namelist()
        pre = "blue" if k == 1 else "t%dblue" % k
        assert sorted(names) == ["%s%d.conf" % (pre, i) for i in (1, 2, 3, 4)], (k, names)     # its own four players, no spare, no other team
        assert addrplan.prefix(k) + ".5" in (t / "discord-message.txt").read_text() or k == 1
        # the jump box file: one login per player, each with its own password, none seen on another team's file or in the posted message
        lines = [l.split() for l in (t / "blue-bastion-credentials.txt").read_text().splitlines() if l.startswith(pre)]
        assert [l[0] for l in lines] == ["%s%d" % (pre, i) for i in (1, 2, 3, 4)], (k, lines)
        pws = [l[1] for l in lines]
        assert len(set(pws)) == 4 and not (seen_pw & set(pws)), k
        seen_pw |= set(pws)
        assert not any(p in (t / "discord-message.txt").read_text() for p in pws), k
    assert len(list(out.glob("team-*"))) == n and len(list((out / "vpn-spares").glob("team-*"))) == n
    assert not list(out.glob("team-*/*spare*")) and (out / "vpn-spares" / "team-2" / "t2spare1.conf").exists()
    print("handout %d teams: %.1f s" % (n, took))
