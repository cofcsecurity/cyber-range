"""De-fingerprinted guard: per-box names, the staged (deployed) copies, and what still works. Offline."""
import hashlib, importlib.util, os, pathlib, re, subprocess, sys

import pytest

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "sim")); sys.path.insert(0, str(ROOT / "scripts"))
import implant_names as IN  # noqa: E402

spec = importlib.util.spec_from_file_location("stage_implant", ROOT / "scripts" / "stage-implant.py")
ST = importlib.util.module_from_spec(spec); spec.loader.exec_module(ST)
SEED = "test-seed-1"
GUARD_SRC = (ROOT / "sim" / "guard.py").read_text()
BOX_KEYS = ("etc", "var", "group", "flag", "env", "manifest_dir", "journal", "marker", "shared_dir", "shared_guard", "sudoers")
BOXES = ("web", "mongo", "mail", "mysql", "dns", "samba")


def all_names(teams=6, sc="tier-2"):
    return {(t, b): IN.names(SEED, str(t), b, sc) for t in range(1, teams + 1) for b in BOXES}


def test_deterministic_and_seed_dependent():
    assert IN.names(SEED, "1", "web", "tier-2") == IN.names(SEED, "1", "web", "tier-2")
    assert IN.names("other", "1", "web", "tier-2")["shared_guard"] != IN.names(SEED, "1", "web", "tier-2")["shared_guard"]


@pytest.mark.parametrize("key", BOX_KEYS)
def test_nothing_is_common_across_boxes_or_teams(key):
    vals = [n[key] for n in all_names().values()]
    assert len(set(vals)) == len(vals), key


def test_per_scenario_copies_differ_on_one_box():
    mods = {IN.names(SEED, "1", "web", sc)["lib_mod"] for sc in ("tier-2", "tier-4", "tier-6", "tier-7", "tier-8", "tier-9", "tier-10")}
    assert len(mods) == 7
    a, b = IN.names(SEED, "1", "web", "tier-2"), IN.names(SEED, "1", "web", "tier-6")
    assert a["shared_guard"] == b["shared_guard"] and a["flag"] == b["flag"]       # box-wide pieces are shared by the scenarios on a box
    assert a["api"] != b["api"] and a["sudoers"] != b["sudoers"]


def test_names_hold_no_giveaway_and_api_is_complete():
    for n in all_names(2).values():
        text = " ".join(str(v) for k, v in n.items() if k != "api") + " ".join(n["api"].values())
        for g in ("implant", "guard", "range", "stop", "STOP", "sample"):
            assert g not in text, (g, text)
        assert set(n["api"]) == set(IN.API) and len(set(n["api"].values())) == len(IN.API)


def staged_guard(team="1", box="web", sc="tier-2"):
    return ST.stage(GUARD_SRC, IN.names(SEED, team, box, sc), "guard")


def test_staged_guard_has_no_giveaway_docstring_or_comment_and_parses():
    out = staged_guard()
    for g in ST.GIVEAWAYS + ("Containment", "kill switch", "fail-closed (", "organizer"):
        assert g not in out, g
    assert not re.search(r"^\s*#", out, re.M) and '"""' not in out
    compile(out, "staged", "exec")


def test_no_two_boxes_share_a_deployed_guard_hash():
    hashes = {hashlib.sha256(staged_guard(str(t), b).encode()).hexdigest() for t in range(1, 4) for b in ("web", "mongo", "mail")}
    assert len(hashes) == 9
    assert hashlib.sha256(staged_guard().encode()).hexdigest() != hashlib.sha256(GUARD_SRC.encode()).hexdigest()


def load_staged(tmp_path, team="1", box="web", sc="tier-2"):
    n = IN.names(SEED, team, box, sc); p = tmp_path / ("%s.py" % n["lib_mod"]); p.write_text(ST.stage(GUARD_SRC, n, "guard"))
    s = importlib.util.spec_from_file_location(n["lib_mod"], p); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
    return m, n


def test_staged_guard_still_refuses_and_stops(tmp_path, monkeypatch):
    m, n = load_staged(tmp_path)
    api = n["api"]
    assert m.dest_ok("10.0.10.5") and not m.dest_ok("8.8.8.8") and not m.dest_ok("localhost") and not m.dest_ok("10.1.0.1")
    assert m.dest_ok("10.0.30.11") and not m.dest_ok("10.0.10.5", ["10.0.10.6"])
    flag = tmp_path / "flag"
    monkeypatch.setattr(m, "host_in_range", lambda: True)
    getattr(m, api["check"])(**{api["stop_flag"]: str(flag)})                 # no flag: runs
    flag.write_text("")
    with pytest.raises(SystemExit) as e:
        getattr(m, api["check"])(**{api["stop_flag"]: str(flag)})
    assert e.value.code == 2
    monkeypatch.setattr(m, "host_in_range", lambda: False)
    flag.unlink()
    with pytest.raises(SystemExit) as e:                                        # a host outside the range: refuses even with no flag
        getattr(m, api["check"])(**{api["stop_flag"]: str(flag)})
    assert e.value.code == 2
    assert getattr(m, api["STOP_FLAG"]) == n["flag"] and m.SHARED_GUARD == n["shared_guard"] and m.JOURNAL_PATH == n["journal"]


def test_staged_guard_marker_rules_kept(tmp_path, monkeypatch):
    m, n = load_staged(tmp_path)
    marker = tmp_path / "m"; marker.write_text("10.16.0.0/16\n"); marker.chmod(0o644)
    monkeypatch.setattr(m, "SUPERNET_MARKER", str(marker)); monkeypatch.setattr(m, "_MARKER_OWNER_UID", os.getuid())
    assert m.dest_ok("10.16.3.4") and not m.dest_ok("10.17.0.1")
    marker.chmod(0o666)
    assert not m.dest_ok("10.16.3.4")


def test_a_deleted_guard_fails_closed(tmp_path):
    n = IN.names(SEED, "1", "web", "tier-2")
    sample = ST.stage((ROOT / "setups/acme/scenarios/tier-2/sim/kworker_helper.py").read_text(), n, "sample")
    (tmp_path / "kworker_helper.py").write_text(sample)                         # the guard copy next to it is missing
    r = subprocess.run([sys.executable, str(tmp_path / "kworker_helper.py")], capture_output=True, text=True, cwd=tmp_path)
    assert r.returncode != 0 and "ModuleNotFoundError" in r.stderr


def test_staged_sample_is_clean_and_uses_the_boxes_names():
    n = IN.names(SEED, "1", "web", "tier-2")
    out = ST.stage((ROOT / "setups/acme/scenarios/tier-2/sim/kworker_helper.py").read_text(), n, "sample")
    assert re.search(r"^import %s$" % n["lib_mod"], out, re.M) and "import guard" not in out and "guard." not in out
    for g in ST.GIVEAWAYS + ("stop_flag", "STOP_FLAG", "GUARD_ENV_PATH"):
        assert g not in out, g
    assert n["shared_guard"] in out and n["manifest_dir"] + "/" + n["manifest_file"] in out
    assert n["api"]["check"] in out and n["api"]["STOP_FLAG"] in out
    compile(out, "s", "exec")


def test_stage_refuses_a_copy_that_still_names_the_set():
    with pytest.raises(SystemExit):
        ST.stage("X = '/etc/range-implants/other'\n", IN.names(SEED, "1", "web", "tier-2"), "sample")


# ---- tier-2 end to end (offline): apply, ability, verify, stop all use this box's names ----------------------------------------------

def sh(cmd, env=None):
    return subprocess.run(["bash", "-c", cmd], cwd=ROOT, capture_output=True, text=True, env={**os.environ, **(env or {})})


@pytest.fixture
def seedenv(tmp_path):
    return {"IMPLANT_SEED_FILE": str(tmp_path / "seed"), "TEAM_ID": "1"}


def test_lib_names_match_the_python_names(seedenv):
    r = sh('. scripts/implant-lib.sh; impl_load web tier-2; echo "$IMPL_SHARED_GUARD|$IMPL_FLAG|$IMPL_SUDOERS|$IMPL_LIB_MOD"', seedenv)
    seed = open(seedenv["IMPLANT_SEED_FILE"]).read().strip()
    n = IN.names(seed, "1", "web", "tier-2")
    assert r.stdout.strip() == "|".join((n["shared_guard"], n["flag"], n["sudoers"], n["lib_mod"]))


def test_tier2_sudoers_lines_resolve_to_the_shared_guard(seedenv, tmp_path):
    a = (ROOT / "setups/acme/scenarios/tier-2/apply.sh").read_text()
    blk = a[a.index('    G="/usr/bin/python3'):a.index('    } > "$STAGE/sudoers-drop"')]
    r = sh('. scripts/implant-lib.sh; impl_load web tier-2; HAS_SPLUNK=1; UNIT=rangeweb.service; name=web; %s\n}' % blk, seedenv)
    n = IN.names(open(seedenv["IMPLANT_SEED_FILE"]).read().strip(), "1", "web", "tier-2")
    lines = r.stdout.strip().splitlines()
    assert len(lines) == 9 and all(("/usr/bin/python3 " + n["shared_guard"] + " disrupt ") in l or "systemctl start" in l for l in lines)
    assert not any("range-implants" in l or "guard.py" in l for l in lines)


def test_tier2_ability_verify_apply_stop_use_no_fixed_guard_paths(seedenv):
    for f in ("apply.sh", "verify.sh", "caldera/abilities/start-miner.yml", "sim/kworker_helper.py"):
        t = (ROOT / "setups/acme/scenarios/tier-2" / f).read_text()
        if f != "sim/kworker_helper.py": assert "range-implants" not in t and "guard.py" not in t, f
    ab = (ROOT / "setups/acme/scenarios/tier-2/caldera/abilities/start-miner.yml").read_text()
    assert "sed -n 1p /usr/local/lib/kworker-helper/.installed" in ab and 'sudo /usr/bin/python3 "$G" disrupt' in ab
    stop = (ROOT / "scripts/scenario-stop.sh").read_text()
    assert "/etc/range-implants" not in stop and "var/lib/range-implants" not in stop and "box_flag_cmd" in stop


def test_stop_flag_path_equals_what_the_staged_guard_watches(seedenv):
    r = sh('. scripts/implant-lib.sh; impl_load mongo stop; echo $IMPL_FLAG', seedenv)
    seed = open(seedenv["IMPLANT_SEED_FILE"]).read().strip()
    flag = r.stdout.strip()
    assert flag == IN.names(seed, "1", "mongo", "tier-2")["flag"]               # the stop script's path is the guard's, whatever the scenario
    assert repr(flag) in ST.stage(GUARD_SRC, IN.names(seed, "1", "mongo", "tier-2"), "guard")


def test_organizer_key_lists_the_names_for_the_seed(seedenv):
    r = sh("python3 scripts/implant-names.py --box web --scenario tier-2", seedenv)
    n = IN.names(open(seedenv["IMPLANT_SEED_FILE"]).read().strip(), "1", "web", "tier-2")
    assert r.returncode == 0 and n["shared_guard"] in r.stdout and n["flag"] in r.stdout and n["sudoers"] in r.stdout
    assert ".range-implant-seed" in (ROOT / ".gitignore").read_text()


CONVERTED = ["tier-2", "tier-4", "tier-6", "tier-7", "tier-8", "tier-9", "tier-10"]   # scenarios whose files no longer carry the fixed guard paths (extended as each tier is converted)


@pytest.mark.parametrize("sc", CONVERTED)
def test_converted_scenarios_have_no_fixed_guard_paths(sc):
    d = ROOT / "setups/acme/scenarios" / sc
    for f in d.rglob("*"):
        if f.is_file() and f.suffix in (".sh", ".yml", ".md", ".ps1", ".conf", ".py") and "sim" not in f.parts[len(d.parts):] and "windows" not in f.parts[len(d.parts):]:
            t = re.sub(r"ProgramData\\+range-implants", "", f.read_text())   # the Windows side is converted in its own commit
            assert "range-implants" not in t and "range-scenario" not in t, f


@pytest.mark.parametrize("sc", CONVERTED)
def test_converted_scenario_scripts_use_the_lib(sc):
    t = (ROOT / "setups/acme/scenarios" / sc / "apply.sh").read_text()
    assert "implant-lib.sh" in t and "impl_load" in t and "sim/guard.py" not in t


@pytest.mark.parametrize("sc", CONVERTED)
def test_every_staged_sample_is_clean_and_compiles(sc):
    for f in sorted((ROOT / "setups/acme/scenarios" / sc / "sim").glob("*.py")):
        if "guard" not in f.read_text():
            continue
        out = ST.stage(f.read_text(), IN.names("seed-x", 1, "web", sc), "sample")
        compile(out, str(f), "exec")
        for g in ST.GIVEAWAYS:
            assert g not in out, (f, g)


# ---- Windows ----
import shutil, tempfile
PWSH = shutil.which("pwsh")
WIN_FILES = [("guard-ps1", ROOT / "sim/Guard.ps1", "tier-7"), ("ps", ROOT / "setups/acme/scenarios/tier-7/windows/fs.ps1", "tier-7")]


def _stage_win(kind, path, team, box, sc):
    return ST.stage_ps(path.read_text(), IN.names("seed-x", team, box, sc), kind)


def test_windows_names_are_not_shared_between_boxes_or_teams():
    seen = {}
    for t in range(1, 7):
        for box in ("fs", "ws1", "ws2", "dc"):
            for k, v in ST.win_names(IN.names("seed-x", str(t), box, "tier-7")).items():
                if k in ("dir", "marker", "flag", "env", "manifest_dir", "journal", "guard", "alias"):
                    assert (k, v) not in seen, (k, v, seen.get((k, v)))
                    seen[(k, v)] = (t, box)


@pytest.mark.parametrize("kind,path,sc", WIN_FILES)
def test_staged_powershell_has_no_giveaways_comments_or_old_paths(kind, path, sc):
    out = _stage_win(kind, path, "2", "fs", sc)
    for g in ST.GIVEAWAYS + ("Guard", "organizer", "range-implants"):
        assert g not in out, g
    assert not re.search(r"(^|\s)#", out.replace("'#", "").replace('"#', "")) or kind == "ps" and "#" not in out
    assert "<#" not in out


def test_the_stop_flag_in_the_staged_scenario_script_is_this_boxs_flag():
    n = IN.names("seed-x", "3", "fs", "tier-7")
    out = ST.stage_ps((ROOT / "setups/acme/scenarios/tier-7/windows/fs.ps1").read_text(), n, "ps")
    assert out.count("Test-Path '%s'" % ST.win_names(n)["flag"]) == 2


@pytest.mark.skipif(not PWSH, reason="no pwsh")
@pytest.mark.parametrize("kind,path,sc", WIN_FILES)
def test_staged_powershell_parses(kind, path, sc, tmp_path):
    f = tmp_path / "s.ps1"; f.write_text(_stage_win(kind, path, "2", "fs", sc))
    r = subprocess.run([PWSH, "-NoProfile", "-c", '$t=$null;[void][System.Management.Automation.Language.Parser]::ParseFile("%s",[ref]$null,[ref]$t); $t.Count' % f], capture_output=True, text=True)
    assert r.stdout.strip() == "0", r.stdout + r.stderr


@pytest.mark.skipif(not PWSH, reason="no pwsh")
def test_stripping_never_changes_the_tokens_of_guard_ps1(tmp_path):
    src = (ROOT / "sim/Guard.ps1").read_text()
    a, b = tmp_path / "a.ps1", tmp_path / "b.ps1"; a.write_text(src); b.write_text(ST.ps_strip(src))
    cmd = '$t=$null;$e=$null;[void][System.Management.Automation.Language.Parser]::ParseFile("%s",[ref]$t,[ref]$e); ($t | Where-Object {$_.Kind -ne "Comment" -and $_.Kind -ne "NewLine"} | ForEach-Object {$_.Text}) -join "|"'
    ra, rb = (subprocess.run([PWSH, "-NoProfile", "-c", cmd % f], capture_output=True, text=True).stdout for f in (a, b))
    assert ra and ra == rb


@pytest.mark.skipif(not PWSH, reason="no pwsh")
def test_staged_windows_guard_fails_closed_like_the_repo_one(tmp_path):
    f = tmp_path / "g.ps1"; f.write_text(_stage_win("guard-ps1", ROOT / "sim/Guard.ps1", "2", "fs", "tier-7"))
    mine = subprocess.run([PWSH, "-NoProfile", "-File", str(f), "disrupt", "passwd", "bob"], capture_output=True, text=True)
    orig = subprocess.run([PWSH, "-NoProfile", "-File", str(ROOT / "sim/Guard.ps1"), "disrupt", "passwd", "bob"], capture_output=True, text=True)
    assert mine.returncode == orig.returncode == 2          # no settings file on this machine: refused, nothing done
    assert "fail-closed" in mine.stderr + mine.stdout
    n = IN.names("seed-x", "2", "fs", "tier-7")
    assert "range-implants" not in mine.stdout + mine.stderr
    gone = subprocess.run([PWSH, "-NoProfile", "-File", str(tmp_path / "missing.ps1"), "disrupt", "passwd", "bob"], capture_output=True, text=True)
    assert gone.returncode != 0                              # a deleted guard cannot be run at all


def test_windows_guard_keeps_the_range_rule_and_deny_by_default_text():
    out = _stage_win("guard-ps1", ROOT / "sim/Guard.ps1", "2", "fs", "tier-7")
    assert "-lt 16 -or $second -gt 31" in out and "fail-closed" in out and "$script:" in out
    assert out.count("exit 2") >= (ROOT / "sim/Guard.ps1").read_text().count("exit 2")


def test_win_all_stages_per_team_files_and_the_terraform_reads_them(tmp_path, monkeypatch):
    monkeypatch.setattr(ST, "REPO", str(tmp_path)); (tmp_path / "setups/acme/scenarios/tier-7").mkdir(parents=True)
    shutil.copytree(ROOT / "setups/acme/scenarios/tier-7/windows", tmp_path / "setups/acme/scenarios/tier-7/windows")
    sf = tmp_path / "seed"; sf.write_text("seed-x\n")
    ST.win_all(["1", "2"], ["tier-7"], str(sf))
    a = (tmp_path / ".range-staged/team-1/tier-7/fs.ps1").read_text(); b = (tmp_path / ".range-staged/team-2/tier-7/fs.ps1").read_text()
    assert a != b and "range-implants" not in a + b
    tf = (ROOT / "windows-accounts.tf").read_text()
    assert ".range-staged/team-${id}/${s}/${box}.ps1" in tf and 'regexall("range-implants"' in tf
    assert "stage-implant.py win-all" in (ROOT / "scripts/range-up.sh").read_text()


def test_every_scenario_ability_file_parses_and_is_not_bloated():
    import glob, yaml
    for f in glob.glob(str(ROOT / "setups/acme/scenarios/*/caldera/**/*.yml"), recursive=True):
        txt = open(f).read()
        assert len(txt.splitlines()) < 400, f          # a bad replace once repeated one ability body 22,000 times
        assert yaml.safe_load(txt), f


def test_seed_file_is_never_tracked():
    """The seed derives every per-box implant name; it must stay git-ignored, never committed (the repo is public)."""
    import subprocess
    tracked = subprocess.run(["git", "ls-files", ".range-implant-seed"], cwd=ROOT, capture_output=True, text=True).stdout.strip()
    assert tracked == "", "the implant seed is tracked in git: git rm --cached it and delete it, the old seed is burned"
    ignored = subprocess.run(["git", "check-ignore", "-q", ".range-implant-seed"], cwd=ROOT).returncode
    assert ignored == 0
