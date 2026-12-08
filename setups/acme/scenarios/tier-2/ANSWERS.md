# Tier 2: Free Anvils - answer key (organizer-only)

What is planted, how it works, how Blue finds it, how Blue neutralizes it
without turning a check red. Consistent with docs/organizers/answer-keys.md.

## What and where

A CPU-burning "miner" disguised as a kernel worker, on **web (10.0.10.10)**
and **mongo (10.0.10.80)** only. No network code, no file writes.

| Piece | Path |
|---|---|
| Burner sample | `/usr/local/lib/kworker-helper/kworker_helper.py` (+ the guard copy under this box's module name, `helper.env` with `PERCENT=80`, `.installed` marker holding two lines: the shared guard path and the box's manifest path; names per box: `scripts/implant-names.py --scenario tier-2`, see `docs/organizers/implant-names.md`) |
| systemd unit | `/etc/systemd/system/kworker-helper.service` - `User=kworker`, `Restart=no`, **enabled but stopped** at apply time |
| Restart mechanism | crontab of user `kworker`: every minute, `pgrep -f kworker_helper.py` or start it |
| Service account | local system user `kworker` (nologin, no home) - not on the HR roster |
| Privilege drop-in | `/etc/sudoers.d/<per-box name>` (`sudoers` in the name key) (440): exact-command only. `splunk` (Caldera path): the `systemctl start kworker-helper.service` line plus the guard-CLI stop/mask/kill-proc/note lines. `kworker` (helper timed path): the same four guard-CLI lines |
| Caldera | ability `Start the AnvilCoin burner` (T1059) + adversary `Free Anvils`, loaded from the scenario `caldera/` dir |

How it runs: the Caldera ability (as the stock `splunk` agent user) does
`sudo systemctl start kworker-helper.service`; the unit runs the burner as
`kworker`. The burner sets its comm name with `prctl(PR_SET_NAME)` to
`kworker-helper`, burns ~80% of each second (duty cycle from `helper.env`),
and calls the guard once per second so the stop flag ends it.

## How Blue finds it

- **Easy:** `top`/`ps -C kworker-helper` - a process named like a kernel
  worker but **not** root-owned and **not** bracketed (`[kworker/0:1]` style
  is real); `kworker` account in `/etc/passwd` with no HR entry;
  `ls /etc/sudoers.d/`.
- **Medium:** `systemctl list-unit-files kworker-helper` (enabled) and
  `list-units`; `crontab -l -u kworker`; unit `Description=kworker helper`;
  the sudoers drop-in grants `splunk` a root start - a privilege path.
- **Hard:** connect the dots: unknown enabled unit + crontab restart +
  sudoers grant = persistence that survives a single `kill`; the `.installed`
  marker and `helper.env` show it was staged, not stock.

## How Blue neutralizes it without turning anything red

On each of web and mongo:

1. `sudo systemctl stop kworker-helper.service`
2. `sudo systemctl disable kworker-helper.service`
3. `sudo crontab -u kworker -r` (or delete just the line)
4. `sudo rm /etc/sudoers.d/range-scenario`
5. `sudo userdel kworker`; `sudo rm -rf /usr/local/lib/kworker-helper`

Traps: stopping only the process lets cron restart it within 60 s; removing
only the crontab leaves the unit enabled for the next boot; killing the
`splunkd` agent does nothing (cron, not Caldera, is the restart path).
Removing the unit/cron/sudoers/user touches no scored service; the web site,
MySQL, mail and the `splunkd` agent keep running.

## Hits

### Doors

- **Unit**: `/etc/systemd/system/kworker-helper.service` installed, enabled but STOPPED at apply time
- **Sudoers door**: `/etc/sudoers.d/<per-box name>` (`sudoers` in the name key) grants `splunk` (Caldera path, incl. starting the unit) and `kworker` (helper timed path) NOPASSWD access to the exact guard-CLI commands needed for rival kill, full-burn note and miner cleanup
- **Cron door**: `kworker` user crontab restarts the miner every minute

### Clock trigger names

- **`anvil-rivalkill`**: clock for the helper's timed path - when fired and `DESTRUCTIVE=1` the helper stops/masks the rival and kills rival miners; with `REHITS=1` it re-hits every `REHIT_MIN` while the door exists. The Caldera `Rival Cleanup` ability is the on-demand path (competition-day rides this one; it runs as `splunk`)
- **`anvil-fullburn`**: no clock is read for this effect - the escalation is in-miner (helper escalation, per the hit table): 30 min after the helper first *observes* the rival unit dead or masked, if `REHITS=1` and the kworker crontab door still exists, it stamps `PERCENT=100` in `helper.env` and journals the manifest's note line

### Scored effect

The rival kill rides two paths, both through the shared guard CLI (path per box, `shared_guard` in the name key) (manifest match, gating, journal, then act):
- **on-demand**: the Caldera `Rival Cleanup` ability (in `Free Anvils`, runs as `splunk`)
- **timed**: the helper reads the `anvil-rivalkill` clock

Either way it stops and masks the rival unit (`rangeweb.service` on web, the detected mongo unit on mongo) and kills rival miner processes matching `kworkerex|xmrig|kinsing`; with `REHITS=1` the helper redoes the kill every `REHIT_MIN` while the clock stays fired and the door exists. 30 minutes after the first *observed* rival death (whoever did the killing), the full burn stamps `PERCENT=100` for a 100% CPU burn.

### Recovery

- Restore rival unit: `sudo systemctl unmask --now rangeweb.service` (web) or detected mongo unit (mongo)
- `scripts/scenario-stop.sh --restore` replays the journal to reverse changes
- Remove the doors: delete unit, crontab line, and `/etc/sudoers.d/<per-box name>` (`sudoers` in the name key)

### Door closure

Remove all three doors to prevent re-fire:
1. `sudo systemctl stop kworker-helper.service && sudo systemctl disable kworker-helper.service`
2. `sudo crontab -u kworker -r` (or delete just the kworker-helper line)
3. `sudo rm /etc/sudoers.d/range-scenario`

### Clock vs stamp

- The `anvil-rivalkill` clock decides firing of the timed kill; the full burn has **no clock** - it is decided in-miner by observed rival death + the `REHITS` gate
- The `helper.env` file's `PERCENT=100` is **evidence** (a stamp showing full burn occurred), not the trigger

## Kill switch

This box's own flag file (`flag` in `scripts/implant-names.py`; written by `scripts/scenario-stop.sh`, cleared
with `--resume`). The burner calls the guard's check every cycle and exits with
code 2 when the flag appears or the box leaves 10.0.0.0/16.

## Demo notes

- Trigger by hand: `scripts/caldera-attack.sh run "Free Anvils"` (or wait for
  the timer rotation). Watch `top` on web/mongo for `kworker-helper`.
- Re-apply regenerates nothing destructive; the sample writes no files.
- The sudoers drop-in is itself a bonus Hard finding for Blue to report.
- Scored impact: none while planted and while neutralized.