"""The Blue team cap: one file, a hard Terraform stop, the address-plan ceiling, the selector. Terraform runs offline (plan -target)."""
import os, pathlib, re, shutil, subprocess

import pytest

ROOT = pathlib.Path(__file__).resolve().parent.parent
TF = shutil.which("terraform")
needs_tf = pytest.mark.skipif(not TF or not (ROOT / ".terraform").exists(), reason="terraform not initialised here")
ENV = dict(os.environ, AWS_ACCESS_KEY_ID="x", AWS_SECRET_ACCESS_KEY="x", AWS_EC2_METADATA_DISABLED="true", TF_IN_AUTOMATION="1")


def teams(n):
    return ",".join(["1:mini"] * n)


@pytest.fixture
def tree(tmp_path):
    """A scratch copy of the Terraform tree, so a test can change the cap file."""
    d = tmp_path / "tf"; d.mkdir()
    for f in ROOT.glob("*.tf"): shutil.copy(f, d)
    for n in ("modules", "scoring", "provision", "presets", "setups", "scripts", "handout", ".terraform", ".terraform.lock.hcl", "blue-teams-max.env", "kali-max.env"):
        s = ROOT / n
        if s.is_dir(): os.symlink(s, d / n)
        elif s.exists(): shutil.copy(s, d / n)
    return d


def plan(d, n):
    r = subprocess.run([TF, "plan", "-refresh=false", "-input=false", "-no-color", "-target=terraform_data.blue_teams_valid", "-var", "blue_teams=" + teams(n)],
                       cwd=d, env=ENV, capture_output=True, text=True, timeout=120)
    return r.returncode, re.sub(r"\s*│\s*", " ", r.stdout + r.stderr)


def set_cap(d, cap=None, ceiling=None):
    p = d / "blue-teams-max.env"; s = p.read_text()
    if cap is not None: s = re.sub(r"MAX_BLUE_TEAMS=\d+", "MAX_BLUE_TEAMS=%d" % cap, s)
    if ceiling is not None: s = re.sub(r"CEILING=\d+", "CEILING=%d" % ceiling, s)
    p.unlink(missing_ok=True); p.write_text(s)


@needs_tf
def test_at_the_cap_passes(tree):
    assert plan(tree, 6)[0] == 0


@needs_tf
def test_above_the_cap_is_a_hard_stop_with_the_way_out(tree):
    rc, out = plan(tree, 7)
    assert rc != 0 and "intentional safety net" in out and "blue-teams-max.env" in out and "Raising the cap" in out


@needs_tf
def test_raised_cap_passes(tree):
    set_cap(tree, cap=8)
    assert plan(tree, 7)[0] == 0 and plan(tree, 8)[0] == 0
    assert plan(tree, 9)[0] != 0


@needs_tf
def test_cap_above_the_address_ceiling_is_rejected(tree):
    set_cap(tree, cap=1300)               # the shipped ceiling is 1260 (10 + 5 secondary /16 blocks of 250)
    rc, out = plan(tree, 2)
    assert rc != 0 and "address plan" in out and "1260" in out


def test_one_source_of_truth():
    env = (ROOT / "blue-teams-max.env").read_text()
    assert "MAX_BLUE_TEAMS=6" in env and "BLUE_TEAMS_ADDRESS_CEILING=1260" in env
    tf = (ROOT / "blue-teams.tf").read_text()
    assert "<= 6" not in tf and "blue-teams-max.env" in tf
    assert "Up to 6" not in (ROOT / "scripts" / "range-settings.tsv").read_text()
    assert "up to 6" not in (ROOT / "docs" / "multi-team.md").read_text().lower()
    assert "{0,5}" not in (ROOT / "scripts" / "range-select.sh").read_text()


def test_selector_enforces_the_cap():
    import tempfile
    # drive set_valid directly: extract the two functions and the registry helpers it needs
    src = (ROOT / "scripts" / "range-select.sh").read_text()
    m = re.search(r"^max_blue_teams\(\).*?\n", src, re.M | re.S).group(0)
    body = re.search(r"^set_valid\(\).*?^}\n", src, re.M | re.S).group(0)
    script = 'REPO="%s"\nset_field() { echo teams; }\n%s%s\nset_valid BLUE_TEAMS "$1"; echo $?\n' % (ROOT, m, body)
    def ok(v): return subprocess.run(["bash", "-c", script, "x", v], capture_output=True, text=True).stdout.strip() == "0"
    assert ok("") and ok(teams(1)) and ok(teams(6)) and not ok(teams(7)) and not ok(teams(40)) and not ok("4:huge")
