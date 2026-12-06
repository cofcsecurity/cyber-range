"""The selector, presets, scenarios and option registries: every preset builds a valid selection and every
scenario file reads cleanly."""
import glob
import os
import subprocess

import pytest

from conftest import REPO

PRESETS = sorted(os.path.basename(p)[:-4] for p in glob.glob(os.path.join(REPO, "presets/*.env")))
SCENARIOS = sorted(glob.glob(os.path.join(REPO, "setups/*/scenarios/*/scenario.env")))
OPTIONS = {l.split("|")[0] for l in open(os.path.join(REPO, "scripts/range-options.tsv")) if l.strip() and not l.startswith("#")}
SETTINGS = {l.split("|")[0] for l in open(os.path.join(REPO, "scripts/range-settings.tsv")) if l.strip() and not l.startswith("#")}


@pytest.mark.parametrize("preset", PRESETS)
def test_preset_passes_the_selector_checks(preset):
    r = subprocess.run([os.path.join(REPO, "scripts/range-select.sh"), "--check", "--preset", preset],
                       capture_output=True, text=True, timeout=120)
    assert r.returncode == 0, r.stderr
    errs = [l for l in r.stdout.splitlines() if l.startswith("ERR\t")]
    assert not errs, errs


@pytest.mark.parametrize("preset", PRESETS)
def test_preset_sets_only_known_keys(preset):
    known = OPTIONS | SETTINGS | {"PRESET_DESC", "RANGE_SETUP", "RANGE_SCENARIO", "RANGE_SCENARIOS", "RUNSHEET",
                                 "PLANTS_OFF", "WEB_VULNS", "GRACE_MIN", "PRACTICE_MIN", "CLOCK_START", "SPREAD",
                                 "PRESET_GROUP", "PRESET_LEVEL", "PRESET_COST"}
    out = subprocess.run(["bash", "-c", 'set -a; . "$1"; set +a; compgen -v', "_", os.path.join(REPO, "presets", preset + ".env")],
                         capture_output=True, text=True, check=True).stdout.split()
    base = subprocess.run(["bash", "-c", "compgen -v"], capture_output=True, text=True).stdout.split()
    unknown = sorted(v for v in set(out) - set(base) - known - {"_"} if not v.startswith(("BASH", "PIPESTATUS")))
    assert not unknown, "%s sets keys the selector does not know: %s" % (preset, unknown)


@pytest.mark.parametrize("env", SCENARIOS, ids=lambda p: p.split("setups/")[1])
def test_scenario_env_sources_cleanly(env):
    r = subprocess.run(["bash", "-euc", '. "$1"; echo "$SCENARIO_NAME"', "_", env], capture_output=True, text=True)
    assert r.returncode == 0 and r.stdout.strip(), r.stderr
    assert not r.stderr, "sourcing %s printed: %s" % (env, r.stderr)


@pytest.mark.parametrize("env", SCENARIOS, ids=lambda p: p.split("setups/")[1])
def test_scenario_needs_are_real_options(env):
    r = subprocess.run(["bash", "-c", '. "$1"; echo "${NEEDS:-}"', "_", env], capture_output=True, text=True, check=True)
    for n in r.stdout.split():
        assert n in OPTIONS, "%s needs unknown option %s" % (env, n)


@pytest.mark.parametrize("plants", sorted(glob.glob(os.path.join(REPO, "setups/*/scenarios/*/plants.tsv"))),
                         ids=lambda p: p.split("setups/")[1])
def test_plants_table(plants):
    ids = set()
    for n, line in enumerate(open(plants), 1):
        if not line.strip() or line.startswith("#"):
            continue
        f = line.rstrip("\n").split("|")
        assert len(f) == 6, "%s:%d needs id|kind|label|default|boxes|needs" % (plants, n)
        pid, kind, label, default, boxes, needs = f
        assert pid and pid not in ids, "%s:%d duplicate or empty id" % (plants, n)
        ids.add(pid)
        assert kind in ("plant", "hit", "trigger") and default in ("0", "1") and label
        for k in needs.split():
            assert k in OPTIONS, "%s:%d needs unknown option %s" % (plants, n, k)


def test_option_dependencies_are_real_options():
    for l in open(os.path.join(REPO, "scripts/range-options.tsv")):
        if l.strip() and not l.startswith("#"):
            f = l.rstrip("\n").split("|")
            for k in (f[4] if len(f) > 4 else "").split():
                assert k in OPTIONS, "%s needs unknown %s" % (f[0], k)


def test_options_doc_is_current():
    r = subprocess.run(["python3", os.path.join(REPO, "scripts/gen-options-doc.py"), "--check"], capture_output=True, text=True)
    assert r.returncode == 0, "docs/options.md is out of date: run python3 scripts/gen-options-doc.py\n" + r.stdout + r.stderr


def _select(*args):
    return subprocess.run([os.path.join(REPO, "scripts/range-select.sh"), *args], capture_output=True, text=True, timeout=120)


@pytest.mark.parametrize("preset", PRESETS)
def test_preset_has_a_group_and_a_description(preset):
    txt = open(os.path.join(REPO, "presets", preset + ".env")).read()
    assert "PRESET_DESC=" in txt and "PRESET_GROUP=" in txt, preset


def test_preset_difficulty_and_cost_are_current():
    """PRESET_LEVEL and PRESET_COST are what the menus show; they must match what the selector works out."""
    r = _select("--preset-table")
    assert r.returncode == 0, r.stderr
    for line in r.stdout.splitlines():
        name, group, level, minutes, cost, yours, desc = line.split("|", 6)
        if yours == "1":
            continue
        env = open(os.path.join(REPO, "presets", name + ".env")).read()
        assert "PRESET_LEVEL=%s\n" % level in env, "%s: run scripts/range-select.sh --preset-table --write" % name
        assert "PRESET_COST=%s\n" % cost.lstrip("$").replace(",", "") in env, "%s: run scripts/range-select.sh --preset-table --write" % name


def test_scenarios_can_be_given_as_numbers():
    r = _select("--check", "--scenarios", "4,6", "--yes")
    assert r.returncode == 0, r.stderr
    assert "SCENARIOS\ttier-4 tier-6" in r.stdout


def test_save_and_delete_own_preset():
    name = "pytest-own-preset"
    path = os.path.join(REPO, "presets", "local", name + ".env")
    try:
        r = _select("--scenarios", "2,3", "--practice", "90", "--save-preset", name, "--yes")
        assert r.returncode == 0, r.stderr
        env = open(path).read()
        assert 'RANGE_SCENARIOS="tier-2 tier-3"' in env and "PRACTICE_MIN=90" in env and "PRESET_GROUP=yours" in env
        r = _select("--check", "--preset", name)
        assert "SCENARIOS\ttier-2 tier-3" in r.stdout and "PRACTICE_MIN\t90" in r.stdout
    finally:
        _select("--delete-preset", name)
    assert not os.path.exists(path)


def test_cannot_overwrite_a_shipped_preset_or_use_a_bad_name():
    assert _select("--scenarios", "1", "--save-preset", "hunt", "--yes").returncode == 2
    assert _select("--scenarios", "1", "--save-preset", "bad name!", "--yes").returncode == 2
    assert _select("--delete-preset", "hunt").returncode == 2


def test_every_scenario_has_a_plain_description_and_focus():
    for env in SCENARIOS:
        r = subprocess.run(["bash", "-c", '. "$1"; echo "$SCENARIO_ABOUT|$SCENARIO_FOCUS"', "_", env], capture_output=True, text=True)
        about, focus = r.stdout.strip().split("|", 1)
        assert about and focus, env
