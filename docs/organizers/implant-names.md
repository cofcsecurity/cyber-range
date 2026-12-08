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

Converted: the Linux side of tiers 2, 4, 6, 7, 8, 9 and 10 (every tier that deploys the guard), and the Blue-supernet marker that provisioning writes.
Not converted (no deployed Linux guard to rename): the Windows side. `sim/Guard.ps1` is not deployed by any apply script today, and the Windows
plants (tier-7 `windows/fs.ps1`, the tier-8 ws1 script) ship in Terraform user data with no per-box seed, so their `C:\ProgramData\range-implants`
directory and `STOP` flag are still the fixed, greppable names. A Windows stager would be the PowerShell equivalent of `scripts/stage-implant.py`
and an apply-time delivery path that does not exist yet; until then, treat the Windows plants as findable by one search.

Which boxes: tier-4 calls 10.0.10.20 its "mail" box; names follow the real box (mysql, by the last octet of the address), so the stop script, the
scenario and the lister agree. The caldera box (10.0.30.20) has its own name for the tier-10 settings file. Where an ability needs the guard path
(tiers 2, 6, 8) it reads it from a small note file the apply script writes next to the sample (`.installed`; tier-6 `/var/lib/svc-backup/.installed`,
tier-8 `/var/lib/mailq-stats/.installed`): line 1 is the root-owned shared guard, line 2 the box's manifest. The sudoers drop-ins name the root-owned
shared guard, never a file in the sample's own directory.

The live checks this adds are in docs/scale-plan.md (check 8).
