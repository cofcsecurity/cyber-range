"""Box brokenness: the setting, the snag pool vs the organizer answer key, and what a snag may never touch."""
import re, subprocess, pathlib

ROOT = pathlib.Path(__file__).resolve().parent.parent
SCRIPT = (ROOT / "provision" / "box-brokenness.sh").read_text()


def test_setting_defaults_off_with_levels():
    row = [l for l in (ROOT / "scripts" / "range-settings.tsv").read_text().splitlines() if l.startswith("BOX_BROKENNESS|")][0].split("|")
    assert row[1] == "off" and row[3] == "off,light,medium,heavy"


def test_script_parses_and_off_does_nothing():
    assert subprocess.run(["bash", "-n", str(ROOT / "provision" / "box-brokenness.sh")]).returncode == 0
    r = subprocess.run(["bash", str(ROOT / "provision" / "box-brokenness.sh")], env={"BOX_BROKENNESS": "off", "PATH": "/usr/bin:/bin"}, capture_output=True, text=True)
    assert r.returncode == 0 and r.stdout == ""


def test_every_snag_is_in_the_answer_key():
    pool = re.search(r'POOL="([^"]+)"', SCRIPT).group(1).split()
    key = (ROOT / "docs" / "organizers" / "answer-keys.md").read_text().split("## Box brokenness")[1]
    assert len(pool) == 11
    for name in pool:
        assert "`%s`" % name in key, name
        assert re.search(r"^s_%s\(\)" % name, SCRIPT, re.M), name


def test_never_touches_protected_things():
    code = "\n".join(l for l in SCRIPT.splitlines() if not l.lstrip().startswith("#"))
    for bad in ("ssm", "sshd", "sudoers", "/opt/whiteteam", "overview-coach", "caldera", "useradd", "passwd", "iptables", "wg"):
        assert bad not in code, bad
    # nothing is pre-fixed or hinted: no marker file, no hint text, no fixer left on the box
    for bad in ("hint", "fix-", "README"):
        assert bad not in code, bad


def test_plan_rows_only_when_enabled_and_after_scenarios():
    s = (ROOT / "scripts" / "provision-range.sh").read_text()
    assert 'BOX_BROKENNESS:-off}" != off' in s and "brk-*) echo 7" in s
    assert s.index("run_stage 7") > s.index("RANGE_SCENARIOS")


def test_public_doc_does_not_list_the_snags():
    doc = (ROOT / "docs" / "box-brokenness.md").read_text().lower()
    for word in ("pip", "proxy", "locale", "timezone", "time zone", "hold", "dpkg", "mirror"):
        assert word not in doc, word
