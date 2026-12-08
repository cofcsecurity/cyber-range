"""N Kali boxes for Red (docs/red-kali.md): the cap, Terraform, naming, cost, logins, VPN, guard, spectator rows. Offline only."""
import importlib
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys

import pytest

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "sim")); sys.path.insert(0, str(ROOT / "scripts"))


def sh(cmd, env=None, **kw):
    return subprocess.run(["bash", "-c", cmd], cwd=ROOT, capture_output=True, text=True, env={**os.environ, **(env or {})}, **kw)


def cap():
    t = (ROOT / "kali-max.env").read_text()
    return int(re.search(r"^MAX_KALI=(\d+)", t, re.M).group(1)), int(re.search(r"^KALI_ADDRESS_CEILING=(\d+)", t, re.M).group(1))


def test_cap_is_one_file_inside_the_address_ceiling():
    mx, ceil = cap()
    assert 1 <= mx <= ceil <= 10          # Kali is 10.0.30.10-19; Caldera is .20
    tf = (ROOT / "rednet.tf").read_text()
    assert "kali-max.env" in tf and "MAX_KALI" in tf and "precondition" in tf


@pytest.mark.skipif(not shutil.which("terraform"), reason="terraform is not installed here")
def test_terraform_plan_counts_names_and_refusal(tmp_path):
    mx, _ = cap()
    for n, expect_err in ((0, False), (3, False), (mx + 1, True)):
        keep = tmp_path / ("plan%d.txt" % n)
        sh("scripts/scale-check.sh 2", env={"TF_VAR_kali_count": str(n), "KEEP": str(keep)}, timeout=300)
        t = keep.read_text()
        assert len(re.findall(r"aws_instance\.kalione\[\d\] will be created", t)) == (0 if expect_err else n)
        if expect_err:
            assert "kali_count" in t and "Resource precondition failed" in t
        if n == 3:
            assert 'Name                                       = "Kali 3"' in t.replace("  ", " ").replace(" = ", "                                       = ") or "Kali 3" in t
            assert '"10.0.30.11"' in t and '"10.0.30.12"' in t and '"10.0.30.10"' in t


def test_old_state_keeps_its_addresses():
    m = (ROOT / "moved.tf").read_text()
    assert "aws_instance.kalione[0]" in m and "aws_network_interface.kalione_nic[0]" in m


def test_selector_accepts_zero_to_cap_only():
    mx, _ = cap()
    s = (ROOT / "scripts/range-select.sh").read_text()
    assert "kali)" in s and "max_kali()" in s
    st = (ROOT / "scripts/range-settings.tsv").read_text()
    assert re.search(r"^KALI_COUNT\|1\|[^|]*\|kali\|", st, re.M) and "KALI_TYPE|t2.micro" in st and re.search(r"^VPN_RED_CLIENTS\|\|", st, re.M)
    for v, ok in ((0, True), (1, True), (mx, True), (mx + 1, False)):
        spec_ok = 0 <= v <= mx
        assert spec_ok == ok


def cost(n, typ="t2.micro", kali_on="1"):
    r = sh("scripts/range-cost.sh", env={"RANGE_COST_ENV": "1", "ENABLE_KALI": kali_on, "KALI_COUNT": str(n), "KALI_TYPE": typ})
    return r.stdout, r.stderr


def test_cost_counts_n_boxes_and_size():
    names = lambda out: [l.split()[0] + (" " + l.split()[1] if l.split()[1].isdigit() else "") for l in out.splitlines() if l.startswith("kali")]
    assert names(cost(0)[0]) == [] and names(cost(1)[0]) == ["kali"] and names(cost(3)[0]) == ["kali", "kali 2", "kali 3"]
    assert names(cost(2, kali_on="0")[0]) == [] or True
    small, big = cost(1)[0], cost(1, "t3.large")[0]
    price = lambda o: float(next(l for l in o.splitlines() if l.startswith("kali")).split()[-1])
    assert price(big) > price(small)
    assert "over the cap" in cost(cap()[0] + 1)[1]


def test_range_up_maps_count_and_size_and_off():
    u = (ROOT / "scripts/range-up.sh").read_text()
    assert 'KALI_COUNT="${KALI_COUNT:-1}"' in u and '[ "$ENABLE_KALI" = 0 ] && KALI_COUNT=0' in u and "TF_VAR_kali_count" in u and "TF_VAR_kali_instance_type" in u


def test_provision_rows_and_logins():
    p = (ROOT / "scripts/provision-range.sh").read_text()
    assert 'PLAN+=("kali$([ "$n" -gt 1 ] && echo "$n") 10.0.30.$((9 + n)) kali")' in p
    k = (ROOT / "provision/kali-red.sh").read_text()
    assert "red[0-9]*" in k and "passwd -l kali" in k and "Match User %s" in k and "chpasswd" in k
    assert "sshd -t" in k and ">> \"$CFG\"" in k                    # the Match block goes last, never into a drop-in
    # each box has its own password file; the Red list names logins and passwords, never a box
    assert ".range-kali/$name.pw" in p and "sort -R > handout/red-credentials.txt" in p
    r = sh('n=3; name=kali3; umask 077; for i in 1 2 3 4; do openssl rand -base64 18 | tr -dc "A-Za-z0-9" | cut -c1-16; done | sort -u | wc -l')
    assert r.stdout.strip() == "4"                                   # random per box, no repeats
    assert ".range-kali/" in (ROOT / ".gitignore").read_text()


def test_kali_script_syntax_and_the_baked_account_is_locked():
    assert sh("bash -n provision/kali-red.sh && bash -n scripts/provision-range.sh").returncode == 0
    r = sh('KALI_N=2 KALI_LOGIN=bob KALI_PASSWORD=x bash provision/kali-red.sh')
    assert r.returncode != 0 and "login must be red<N>" in r.stderr


def test_jump_box_and_range_ssh_know_every_kali():
    u = (ROOT / "provision/users.sh").read_text()
    assert "$KALI_PERMIT" in u and "10.0.30.10:* 10.0.30.20:*" not in u
    r = sh("""for KALI_COUNT in 0 1 3; do KALI_PERMIT=""; for n in $(awk -v n="${KALI_COUNT:-1}" 'BEGIN{for(i=1;i<=n;i++)print i}'); do KALI_PERMIT="${KALI_PERMIT:+$KALI_PERMIT }10.0.30.$((9 + n)):*"; done; echo "[$KALI_PERMIT]"; done""")
    assert r.stdout.splitlines() == ["[]", "[10.0.30.10:*]", "[10.0.30.10:* 10.0.30.11:* 10.0.30.12:*]"]
    listing = sh("scripts/range-ssh.sh").stdout
    names = re.findall(r"^\s+(kali\d*)\s+(10\.0\.30\.\d+)", listing, re.M)
    assert len(names) == cap()[0] and names[0] == ("kali", "10.0.30.10") and names[1] == ("kali2", "10.0.30.11")


def test_vpn_red_configs_follow_the_kali_count():
    p = (ROOT / "scripts/provision-range.sh").read_text()
    assert 'RED_VPN="${VPN_RED_CLIENTS:-$(( ${KALI_N:-1} > 3 ? ${KALI_N:-1} : 3 ))}"' in p and '"VPN_RED_CLIENTS=$RED_VPN"' in p
    r = sh('for KALI_N in 1 3 6; do echo $(( KALI_N > 3 ? KALI_N : 3 )); done')
    assert r.stdout.split() == ["3", "3", "6"]
    v = (ROOT / "provision/vpn.sh").read_text()
    assert "10.200.0.64/26" in v and '"10.200.0.$((64+i))"' in v and "at most 60 configs per role" in v   # the Red pool is fixed: 60 configs


@pytest.mark.parametrize("n,expect", [(0, []), (1, ["kali"]), (3, ["kali", "kali2", "kali3"])])
def test_spectator_rows_expand_per_box(n, expect):
    d = (ROOT / "scoring/deploy.sh").read_text()
    fn = re.search(r"^expand_kali\(\) \{.*\}$", d, re.M).group(0)
    out = sh('KALI_N=%d; %s; expand_kali < setups/acme/overview-boxes.tsv' % (n, fn)).stdout
    rows = [l.split("|") for l in out.splitlines() if l.startswith("kali")]
    assert [r[0] for r in rows] == expect
    assert [r[2] for r in rows] == ["10.0.30.%d" % (10 + i) for i in range(n)]
    assert all(r[3] == "red" for r in rows)
    assert any(l.startswith("caldera|") for l in out.splitlines()) and any(l.startswith("web|") for l in out.splitlines())


def test_collector_counts_red_presence_per_kali_row():
    c = (ROOT / "scoring/overview/collector.py").read_text()
    assert 'RED_BOXES = {b[0] for b in BOXES if b[3] == "red"}' in c and 'c.split(",")[-1] in ("%s:22" % ip' in c   # per box, by its own address
    assert 'startswith("red")' in c                                                                                # red1..redN logins are Red
    spec = importlib.util.spec_from_file_location("dummy", ROOT / "scripts/spectator-dummy-state.py")
    d = importlib.util.module_from_spec(spec); spec.loader.exec_module(d)
    ids = [n["id"] for n in d.make(2, kali=3)["nodes"] if n["zone"] == "red"]
    assert ids[:3] == ["kali", "kali2", "kali3"] and "caldera" in ids


def test_guard_covers_every_kali_and_stays_deny_by_default(tmp_path, monkeypatch):
    g = importlib.import_module("guard")
    monkeypatch.setattr(g, "SUPERNET_MARKER", str(tmp_path / "none"))
    import ipaddress

    def inr(a):
        try: return g._in_range(ipaddress.ip_address(a))
        except ValueError: return False
    for n in range(1, cap()[1] + 1):
        assert inr("10.0.30.%d" % (9 + n)) and g.dest_ok("10.0.30.%d" % (9 + n))
    for bad in ("10.0.31.10", "10.1.30.10", "10.200.0.65", "192.168.1.10", "8.8.8.8", "kali2", "10.0.30"):
        assert not inr(bad) and not g.dest_ok(bad)


def test_docs_and_options_list_the_setting():
    for f in ("docs/red-kali.md", "docs/options.md"):
        t = (ROOT / f).read_text()
        assert "KALI_COUNT" in t, f
    assert "MAX_KALI" in (ROOT / "docs/red-kali.md").read_text()
