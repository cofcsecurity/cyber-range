# Choosing a setup, scenario and options

A range build is three choices:

1. **Setup**: the topology (boxes, networks, services). Today: `acme`.
   A hospital, power plant or city would be another directory under `setups/`.
2. **Scenario**: what is planted on that topology (weak configs, backdoors,
   simulated malware). Today: `baseline` and `tier-1` to `tier-3`. What each one plants is in the organizer notes, not in the selector.
3. **Options**: on/off switches, listed in `scripts/range-options.tsv`.

| Option | Default | Needs |
|---|---|---|
| VPN (WireGuard) | on | |
| Caldera server | on | |
| Beacons (agents) | on | Caldera |
| Scheduled attacks | on | Beacons |
| Security Onion clients | off | `SO_MANAGER_IP` in `scripts/range.env` |

Switching a parent off turns off what needs it. A scenario can list options it
needs (`NEEDS=` in its `scenario.env`) and they are switched on for you.

## Ways to pick

```bash
scripts/range-up.sh --select          # macOS dialogs (the Shortcut uses this)
scripts/range-up.sh --pick            # numbered toggles in the terminal
scripts/range-up.sh --last            # previous choice, no questions
scripts/range-up.sh --preset event            # tier-3, VPN, Caldera, 15 min grace
scripts/range-up.sh --preset quick-practice
scripts/range-select.sh --list        # what exists
scripts/range-select.sh --setup acme --scenario baseline --set vpn=off --yes   # save only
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
