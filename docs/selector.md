# Choosing a setup, scenario and options

A range build is three choices:

1. **Setup**: the topology (boxes, networks, services). Today: `acme`.
   A hospital, power plant or city would be another directory under `setups/`.
2. **Scenario(s)**: what is planted on that topology (weak configs, backdoors,
   simulated malware). What each one plants is in the organizer notes, not in
   the selector. **You can stack several** on one build (`--scenarios tier-4
   tier-5 tier-9`, or cmd-click in the dialog): each scenario's `apply.sh`,
   web plugins, Caldera profiles, Windows plants and injects are combined. One
   scenario is just a list of one, so old single-scenario builds are unchanged.
3. **Options**: on/off switches, listed in `scripts/range-options.tsv`.
4. **Settings**: values that aren't on/off, in `scripts/range-settings.tsv`
   (re-hit interval, recovery delay/cost/budget, auto-recovery switch, how far red spreads, when T0 is set,
   which runsheet).

| Option | Default | Needs |
|---|---|---|
| VPN (WireGuard) | on | |
| Caldera server | on | |
| Beacons (agents) | on | Caldera |
| Scheduled attacks | on | Beacons |
| Security Onion clients | off | `SO_MANAGER_IP` in `scripts/range.env` |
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

Per-plant control: `--plants tier-4:-leaver-bomb,-leaver-fs-hit` turns
individual plants or hits off (see each scenario's `plants.tsv`). The
`competition-day` and `hunt` presets stack the built tiers for you.

## Ways to pick

```bash
scripts/range-up.sh --select          # macOS dialogs (the Shortcut uses this)
scripts/range-up.sh --pick            # numbered toggles in the terminal
scripts/range-up.sh --last            # previous choice, no questions
scripts/range-up.sh --preset event            # tier-3, VPN, Caldera, 15 min grace
scripts/range-up.sh --preset quick-practice
scripts/range-select.sh --list        # what exists (setups, scenarios, options, settings, presets, runsheets)
scripts/range-select.sh --setup acme --scenario baseline --set vpn=off --yes   # save only
scripts/range-up.sh --preset competition-day          # all built tiers stacked, red takes services down
scripts/range-up.sh --scenarios "tier-4 tier-9" --set destructive=on --value REHIT_MIN=20
```

Flags: `--scenarios "a b c"` (stack), `--set key=on|off` (an option),
`--value KEY=V` (a setting), `--plants scen:-id,-id` (per-plant),
`--preset NAME`. `--preset` loads first, then flags override.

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

The choice is saved to `.range-selection.env` (untracked). Presets live in
`presets/*.env`; copy one to make your own.

## Shortcuts

`range-up-pick.sh` (dialogs), `range-up-last.sh` (repeat), `range-up-ssh.sh`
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

Options also include a **grace period** (`--grace N`, minutes after the build before
scheduled attacks start; default 10).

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
- The rotation interval defaults to the `range.env` value (20 min). With a
  practice length it is worked out instead, so each adversary runs about once
  after the grace period (never under 5 min, no upper limit).
- Practice length: rows past it are pruned, and pruned hits are written
  disarmed. `competition-day` and `hunt` set 435 min. A grace longer than the
  practice length is refused; a stack's time limit is its longest scenario's.
- Windows plants (tier-8 ws1, tier-6 fs) read the same clock.
