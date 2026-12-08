# Where the deployed guard lives (per build, per box)

Organizer only: never copy this page, or the output of the script below, to a box or into Blue material.

Blue must not be able to find every planted sample with one search. So the deployed guard has no fixed name or place: every box gets its
own paths, its own file names and its own names for the identifiers the samples call, derived from a seed that stays on the build
laptop (`.range-implant-seed`, git-ignored, made on first use) plus team, box and scenario. The repo's `sim/guard.py` and the scenario
sources stay readable and tested; `scripts/stage-implant.py` writes the deployed copy from them with no docstrings or comments and
none of the strings that name the set (it refuses to write a copy that still has one).

**Find the names for a build** (same seed, same laptop):

```bash
scripts/implant-names.py --scenario tier-2 --box web         # one box
TEAM_ID=2 scripts/implant-names.py --team 2 --scenario tier-2
```

Per box it prints: the settings dir (`etc`), the journal dir (`var`) and group, the stop `flag`, the settings file (`env`), the manifest dir and
this scenario's manifest file, the red-supernet `marker`, the root-owned shared guard (`shared_dir`, `shared_guard`), this scenario's
`sudoers` drop-in name, the sample dir's guard copy (`lib_mod`), and the identifier map (`api`). A sample's `.installed` marker holds the
shared guard path and the manifest path on its first two lines; Caldera abilities read that, so they follow whatever the box uses.

`scripts/scenario-stop.sh` works out each box's flag and journal the same way, so it must run on the laptop that built the range (or one
with the same `.range-implant-seed`). Delete the seed between builds to get new names; keep it while a range is up.

Converted so far: tier-2. The others are converted one scenario at a time; until a scenario is converted its apply script still uses the old
fixed names (see docs/scale-plan.md for the live checks this adds).
