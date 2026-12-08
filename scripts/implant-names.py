#!/usr/bin/env python3
"""ORGANIZER ONLY: print the deployed names of the guard and its files for this build (never ship the output to a box or to Blue).

  scripts/implant-names.py                      every team in .teams (or team 1), every scenario in RANGE_SCENARIOS (or all below)
  scripts/implant-names.py --team 2 --scenario tier-2 --box web
Reads the seed in .range-implant-seed (the same one scripts/stage-implant.py uses), so the names are the ones the build put on the boxes.
"""
import argparse, os, sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(REPO, "scripts")); sys.path.insert(0, os.path.join(REPO, "sim"))
import implant_names, importlib.util  # noqa: E402
spec = importlib.util.spec_from_file_location("stage_implant", os.path.join(REPO, "scripts", "stage-implant.py"))
st = importlib.util.module_from_spec(spec); spec.loader.exec_module(st)

BOXES = {  # which boxes each scenario plants a guard copy on (the same lists the scenarios' apply.sh use)
    "tier-2": ("web", "mongo"),
    "tier-4": ("mysql",), "tier-6": ("web", "mail", "mysql"), "tier-7": ("samba",), "tier-8": ("mail",), "tier-9": ("mongo", "dns", "web"), "tier-10": ("caldera",),   # tier-4 calls 10.0.10.20 its "mail" box; names follow the real box (mysql)
}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--team", action="append"); ap.add_argument("--scenario", action="append"); ap.add_argument("--box", action="append")
    a = ap.parse_args()
    teams = a.team or [str(t) for t in range(1, int(os.environ.get("BLUE_TEAM_COUNT", "1")) + 1)]
    scs = a.scenario or os.environ.get("RANGE_SCENARIOS", "").split() or sorted(BOXES)
    seed = st.seed()
    for t in teams:
        for sc in scs:
            for box in a.box or BOXES.get(sc, ()):
                n = implant_names.names(seed, t, box, sc)
                print("team %s  %s  %s" % (t, sc, box))
                for k in implant_names.KEYS:
                    if k != "api": print("    %-14s %s" % (k, n[k]))
                print("    %-14s %s" % ("api", ", ".join("%s=%s" % kv for kv in n["api"].items())))


if __name__ == "__main__":
    main()
