# Choosing a setup, scenario and options


**Blue teams** (`BLUE_TEAMS`) sets team count, sizes and networks; see [multi-team.md](multi-team.md).
A range build is three choices:

1. **Setup**: the topology (boxes, networks, services). Today: `acme`.
   A hospital, power plant or city would be another directory under `setups/`.
2. **Scenario(s)**: what is planted on that topology (weak configs, backdoors,
   simulated malware). What each one plants is in the organizer notes, not in
   the selector. **You can stack several** on one build (`--scenarios tier-6
   tier-9 tier-2`, or cmd-click in the dialog): each scenario's `apply.sh`,
   web plugins, Caldera profiles, Windows plants and injects are combined. One
   scenario is just a list of one, so old single-scenario builds are unchanged.
3. **Options**: on/off switches, listed in `scripts/range-options.tsv`.
4. **Settings**: values that aren't on/off, in `scripts/range-settings.tsv`
   (re-hit interval, recovery delay/cost/budget, auto-recovery switch, how far red spreads, when T0 is set,
   which runsheet, red tempo/difficulty).

| Option | Default | Needs |
|---|---|---|
| VPN (WireGuard) | on | |
| Caldera server | on | |
| Beacons (agents) | on | Caldera |
| Scheduled attacks | on | Beacons |
| Security Onion | off | a manager address (filled in from `scripts/range.env` if set); see [security-onion.md](security-onion.md) |
| Destructive red | off | |
| Lockouts | off | Destructive, Access-recovery desk |
| Access-recovery desk | off | |
| Windows lifeline | off | |
| Lateral movement | off | Beacons |
| Re-hits | off | Destructive |

Switching a parent off turns off what needs it. A scenario can list options it
needs (`NEEDS=` in its `scenario.env`) and they are switched on for you. The
red-behaviour switches are all off by default, so a build is "plants only"
until you turn **Destructive red** on; with it off the guard refuses every
disruptive action. When Destructive is on, the selector lists every hit that
can fire and asks you to type `yes`.

Per-plant control: `--plants tier-6:-leaver-bomb,-leaver-fs-hit` turns
individual plants or hits off (see each scenario's `plants.tsv`). The
`competition-day` and `hunt` presets stack the built tiers for you.

## Ways to pick

```bash
scripts/range-up.sh --select          # macOS dialogs (the Shortcut uses this)
scripts/range-up.sh --pick            # numbered toggles in the terminal
scripts/range-up.sh --last            # previous choice, no questions
scripts/range-up.sh --preset event            # tier-5, VPN, Caldera, with a grace period
scripts/range-up.sh --preset quick-practice
scripts/range-up.sh --preset solo-explore    # just you: planted, nothing automatic; then scripts/range-smoke.sh
scripts/range-select.sh --list        # what exists (setups, scenarios, options, settings, presets, runsheets)
scripts/range-select.sh --setup acme --scenario baseline --set vpn=off --yes   # save only
scripts/range-up.sh --preset competition-day          # all built tiers stacked, red takes services down
scripts/range-up.sh --scenarios "tier-6 tier-2" --set destructive=on --value REHIT_MIN=20
```

Flags: `--scenarios "a b c"` (stack), `--set key=on|off` (an option),
`--value KEY=V` (a setting), `--plants scen:-id,-id` (per-plant),
`--preset NAME`. `--preset` loads first, then flags override.

## The menus

Both menus show what the build would do **before** you start it, so a bad
combination (grace period longer than the practice, for instance) is flagged
while you are still choosing, not after the menu closes.

Both follow the same five steps: **Start** (pick a preset, or begin from the
scenarios), **Scenarios** (tiers 1 to 10, or the baseline; stack several),
**How it runs** (practice length, grace period, red and gold behaviour),
**What gets built** (the optional pieces) and **Review** (what the build will
do, save it as a preset, build). A meter on every step shows how hard, how long
and how costly the build is right now, so each choice shows its effect.

Tiers are named by number, 1 to 10, and the numbers run from easiest to
hardest (ties broken by length). Each card shows a rating (Easy to Hard), a
focus, a length and a short description that does not give away what is
planted. The GUI can also sort cards by tier number or by difficulty.

**Terminal** (`scripts/range-up.sh --pick`, or `scripts/range-select.sh`):

| Key | Does |
|---|---|
| up/down, j/k | move between rows |
| space / enter | change the row, or open its menu |
| left/right | cycle red and gold behaviour |
| n or Tab, b or Shift-Tab | next, previous step |
| 1 to 5 | jump to a step |
| `?` | help |
| `q` | quit, nothing saved |

The preset menu lists yours first, then the shipped groups; `d` deletes one of
your own.

The checks panel shows errors (build is blocked), warnings, and the number of
hits that can fire when destructive red is on. Turning an option on or off
reports what else moved ("also switched on: Caldera server"), and an option a
scenario needs says so instead of silently switching back. Colour is never the
only signal (each state has a glyph or a word); `NO_COLOR=1` and non-UTF-8
terminals get plain output. Practice length accepts `60`, `1h`, `2h`, `day`.

**Browser** (`--gui`, and `range-up.sh --select`; works on macOS, Linux, Windows
and WSL): one formatted page on a local server, dark by default (a button
switches to light). Preset cards grouped by purpose (each with difficulty dots,
length and cost), scenario cards (rating, focus, length, needs), segmented timing
controls, and an Advanced section for settings, individual plants and web
extras. The meter and live checks (the same `diagnose` the terminal uses, via `range-select.sh --check`).
A destructive build lists the hits and needs you to type `yes`. Needs Python
3.6+ and no packages. The server listens on 127.0.0.1 only, behind a random
token; closing the tab cancels and saves nothing. If no browser opens, paste the
printed address into one (`RANGE_WEB_NOOPEN=1` skips the launch).

**Who plays what** (both menus, after timing): each side has three modes
(`RED_MODE`, `GOLD_MODE`). In **Mixed**, people play that side and you tick
which workloads the automation still does.

| Side | Mode | What the automation does |
|---|---|---|
| Red | Automated | Caldera server, footholds at build (`ENABLE_BEACONS`), attacks on a timer (`ENABLE_ATTACKS`), runsheet hits at their times (`RED_TIMED_HITS`). People can join in. |
| Red | Mixed | the Caldera server, plus whichever of footholds, scheduled attacks and timed hits you tick |
| Red | People only | nothing: no footholds, no timers. Red sets off each hit with `scripts/event-start.sh --fire <id>`. Keep a Caldera server for the team, or leave it out (`ENABLE_CALDERA=0`: red brings its own tools) |
| Gold | Automated | every ticket type: access recovery (`HD_AUTO_RECOVERY`), scoring password updates (`HD_AUTO_APPLY`), standard replies (`HD_AUTO_REPLY`) |
| Gold | Mixed | whichever of those three you tick; the rest wait in the queue |
| Gold | People only | nothing; every ticket waits for a person on Gold |

Under Gold, in any mode: **Access-recovery desk** (`ENABLE_RECOVERY`, lockouts
need it) and **Windows lifeline** (`ENABLE_WIN_LIFELINE`, recovery of Windows
boxes over SSM). With the lifeline off the portal tells players Windows boxes
cannot be recovered through tickets; Gold can still do it by hand with
`scripts/gold-revive.sh`, which works for Linux boxes too.

Some scenarios only work with Caldera's footholds or timer (`NEEDS` in their
`scenario.env`, e.g. tier-2). With one of them selected, People only is not
offered for red, and the menu says which scenario is the reason. An older
selection or preset without a mode gets one worked out from its switches.

**How far red spreads** (`SPREAD`):

| Value | Meaning |
|---|---|
| `hop` | one machine per attack, then stop |
| `chain` | keep going, machine to machine, as long as a way in exists |
| `hop-then-chain` | one machine at a time at first; after the first 3 hours red may chain |

Every non-on/off setting carries a one-line explanation of each value
(`scripts/range-settings.tsv`, 5th column); both menus show the one for the value
you are on.

**macOS dialogs** (`--dialogs`, macOS only): the older step-by-step dialogs, kept
as a fallback. Every step has **Back**; the last screen is a review.

## Competition mode

A stacked, destructive build is a **competition day**. Extra steps at handover
and teardown (full design in `docs/organizers/competition-mode-plan.md`, local):

```bash
scripts/event-verify.sh        # after build, before players: verifies + stack checks
scripts/event-start.sh         # at handover: sets T0, arms the trigger clock, re-bases injects
scripts/event-start.sh --show  # the clock as wall-clock times (re-run event-start.sh to re-time everything; pruned rows are written disarmed)
scripts/event-start.sh --fire leaver-bomb    # set off one trigger now (testing / an organizer call)
scripts/scenario-stop.sh                     # kill switch (STOP flag + pause Caldera)
scripts/scenario-stop.sh --restore web       # reverse a box's destructive actions from its undo journal
```

The choice is saved to `.range-selection.env` (untracked).

## Presets

Shipped presets are in `presets/*.env`, in groups: Learn, Cheap, Practice,
Single tier (one per tier), Event and Hard. Each records `PRESET_GROUP`,
`PRESET_LEVEL` (difficulty 1 to 5) and `PRESET_COST` (dollars per run); the
selector tests fail if those drift from the scenarios, and
`scripts/range-select.sh --preset-table --write` refreshes them.

Save your own from the Review step of either menu, or from the command line:

```bash
scripts/range-select.sh --scenarios "tier-3 tier-9" --set vpn=on --save-preset my-night --preset-desc "Two tiers, VPN"
scripts/range-select.sh --delete-preset my-night
scripts/range-select.sh --preset-table     # name, group, level, minutes, cost
```

Yours go in `presets/local/` (untracked) and appear first in both menus. A
shipped preset's name cannot be reused. `--scenarios` also accepts bare tier
numbers (`--scenarios "2 5"`).

## Shortcuts

`range-up-pick.sh` (the browser page), `range-up-tui.sh` (opens Terminal and runs the
terminal menu), `range-up-last.sh` (repeat), `range-up-ssh.sh`
and `range-up-vpn.sh` each go in their own "Run Shell Script" Shortcut with
shell `/bin/zsh`, as in the README.

## Adding a setup

```
setups/<name>/setup.env                      SETUP_NAME, SETUP_DESC, TF_DIR, PLAN
setups/<name>/scenarios/<scenario>/scenario.env   SCENARIO_NAME, SCENARIO_DESC, NEEDS
setups/<name>/scenarios/<scenario>/apply.sh       optional, runs after provisioning
```

`apply.sh` is executable and runs from the repo root with the selection in its
environment (`RANGE_SETUP`, `RANGE_SCENARIO`, `ENABLE_*`). It must follow the
sandbox rules in [organizers/scenarios.md](organizers/scenarios.md).

Status: the selection layer is in place and the `acme` setup uses the
Terraform in the repo root. Building a second topology also needs its own
Terraform directory and the scripts that read `terraform output` from the root
(`range-up.sh`, `provision-range.sh`, `scoring/deploy.sh`) switched to `TF_DIR`;
that is not done yet.

### How Caldera is timed

Everything is measured from **T0** (`event-start.sh`), not from the build:

- With a **runsheet** (competition-day, hunt), the build holds the attack timer.
  `event-start.sh` turns each `caldera` row into a one-shot operation at
  T0 + offset (`range-op-*` timers on the Caldera box; an operation waits up to
  25 minutes if the previous one is still running) and stops the rotation.
  An adversary with no `caldera` row does not run; `event-start.sh` warns.
- Without a runsheet, the rotation timer starts at the build. Running
  `event-start.sh` restarts it so the grace period counts from T0.
- The rotation interval defaults to the `range.env` value. With a
  practice length it is worked out instead, so each adversary runs about once
  after the grace period (figures: `docs/organizers/red-cadence.md`).
- **Difficulty** scales the interval. Each scenario carries `DIFFICULTY` 1 (easy)
  to 5 (hard), from the organizer difficulty table; the selector turns the
  average of the selection into a tempo (1 = 150% of the interval, 2 = 125%,
  3 = 100%, 4 = 80%, 5 = 65%), shown as "Red tempo". `--value DIFFICULTY=4`
  overrides it. Harder means attacks come more often.
- **Practice length.** A stack's designed length is its longest scenario's
  `TIME_LIMIT_MIN`. When the practice is shorter, `SCHEDULE_FIT` decides:
  - `fit` (default, shown as **Condense**): the **condensed version**. Every
    runsheet offset and inject time is scaled so the last one lands at 90% of
    the practice (tier-10, written for 5 h 15 min, runs about 5.8x faster in an
    hour), and red runs one difficulty level easier (unless `DIFFICULTY` is set)
    so Blue can keep up with the closer events. The menus show a *Condensed* note.
  - `cut` (**Cut short**): rows past the practice are dropped and written
    disarmed.
  `competition-day` and `hunt` set 435 min, so they are never condensed.
- **Grace period.** *Suggested* (the default) follows the scenarios'
  `GRACE_REC_MIN`, scaled down with a condensed schedule and capped at a
  quarter of the practice, never under 5 min. A grace you type is kept, and
  refused if it is not shorter than the practice. The GUI only offers values
  under half the practice.
- Windows plants (tier-8 ws1, tier-7 fs) read the same clock.

Delays and the coach view: see [coach-view.md](coach-view.md).
