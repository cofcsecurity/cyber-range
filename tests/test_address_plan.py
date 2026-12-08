"""The Blue address plan beyond 10 teams (docs/scale-plan.md): one formula in Terraform, shell and Python, unique and non-overlapping up
to 300 teams, never touching the infrastructure or the VPN pools, and a constant number of ACL rules per team."""
import ipaddress, pathlib, re, subprocess, sys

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
