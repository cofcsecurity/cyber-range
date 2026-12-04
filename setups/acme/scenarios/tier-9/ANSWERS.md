# Tier 9: Free Anvils - answer key (organizer-only)

What is planted, how it works, how Blue finds it, how Blue neutralizes it
without turning a check red. Consistent with docs/organizers/answer-keys.md.

## What and where

A CPU-burning "miner" disguised as a kernel worker, on **web (10.0.10.10)**
and **mongo (10.0.10.80)** only. No network code, no file writes.

| Piece | Path |
|---|---|
| Burner sample | `/usr/local/lib/kworker-helper/kworker_helper.py` (+ `guard.py`, `helper.env` with `PERCENT=80`, `.installed` marker) |
| systemd unit | `/etc/systemd/system/kworker-helper.service` - `User=kworker`, `Restart=no`, **enabled but stopped** at apply time |
| Restart mechanism | crontab of user `kworker`: every minute, `pgrep -x kworker-helper` or start it |
| Service account | local system user `kworker` (nologin, no home) - not on the HR roster |
| Privilege drop-in | `/etc/sudoers.d/range-scenario` (440): `splunk ALL=(root) NOPASSWD: /usr/bin/systemctl start kworker-helper.service` - exact command only |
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

## Kill switch

`/etc/range-implants/STOP` (written by `scripts/scenario-stop.sh`, cleared
with `--resume`). The burner calls `guard.check()` every cycle and exits with
code 2 when the flag appears or the box leaves 10.0.0.0/16.

## Demo notes

- Trigger by hand: `scripts/caldera-attack.sh run "Free Anvils"` (or wait for
  the timer rotation). Watch `top` on web/mongo for `kworker-helper`.
- Re-apply regenerates nothing destructive; the sample writes no files.
- The sudoers drop-in is itself a bonus Hard finding for Blue to report.
- Scored impact: none while planted and while neutralized.