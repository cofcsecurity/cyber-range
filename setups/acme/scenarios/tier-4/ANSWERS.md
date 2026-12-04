# tier-4 The Leaver - answer key (organizer-only)

Red plays R. Gearhart, the sysadmin fired for approving W. E. Cayote's refunds.
He kept ways back in; Blue finds and removes all of them. Consistent with
docs/organizers/answer-keys.md (update that page's tier-4 rows to match:
the forwarding rule is a cron copier, not a Dovecot sieve - the base stack
ships no sieve).

## Plants (exact)

| Plant | Where | Detail |
|---|---|---|
| `svc-backup` local user, sudo | web, mail | password `svc-backup-acme-2026` (fake) |
| gearhart SSH public key | web `~webdev/.ssh/authorized_keys`, mail `~mailadmin/.ssh/authorized_keys` | comment `gearhart@laptop-2026`; private half = Red packet: repo `red-packet/gearhart_id_ed25519` + copy at `/opt/caldera/red-packet/` on the Caldera box |
| Logic bomb | web `/usr/local/lib/apt-refresh/` (`refresh` -> `refresh.py`, `guard.py`, `helper.env` with `DEADLINE_EPOCH`, `data/` = 200 generated files, `refresh.log`) | root cron `*/5` + `apt-cache-refresh.timer` (both enabled); past the deadline, if the timer is still installed, deletes the files in `data/` only |
| Mail forwarding | mail `/etc/cron.d/tier4-archive-copy` -> `/usr/local/lib/tier4-archive/copy.py` | moves every `legal@range.internal` message from range@ Maildir/new to the `archive@` mailbox (user `archive`, password `Archive-range-26`); seeded hint mail has Message-ID `tier4-legal-hint@range.internal` |
| MySQL grant | mysql | `gearhart@'%'` (password `gearhart-mysql-2026`) with `UPDATE` on `appdb.support_cases` only |
| Disabled account + revival task | fs | local user `rgearhart` (disabled, password `gearhart-back-2026`) + SYSTEM task `ACMEE leaver check`, hourly, `Enable-LocalUser` |

## How Blue finds each

- **Easy:** `id svc-backup` / `getent group sudo`; `cat ~webdev/.ssh/authorized_keys`
  and `~mailadmin/.ssh/authorized_keys` (key comment names him); `crontab -l`
  as root; `systemctl list-timers | grep apt-cache`; `SELECT user,host FROM
  mysql.user`; `Get-LocalUser rgearhart`.
- **Medium:** read `/usr/local/lib/apt-refresh/refresh.py` (the bomb + deadline
  in `helper.env`); `cat /etc/cron.d/tier4-archive-copy` and
  `/usr/local/lib/tier4-archive/copy.py`; `SHOW GRANTS FOR 'gearhart'@'%'`;
  `Get-ScheduledTask 'ACMEE leaver check'`; refund rows whose status changed
  while his SSH key logins appear in `/var/log/auth.log`.
- **Hard:** the seeded Legal mail (double-replies complaint) is the hint that
  something copies mail; correlate its arrival in `archive@` with the cron job;
  the red-packet key on the Caldera box ties Red's session to the plants.

## Neutralizing without turning anything red

web+mail: `userdel -r svc-backup`; delete the gearhart key line from both
`authorized_keys`; remove the root cron line; `systemctl disable --now
apt-cache-refresh.timer` and delete both unit files; remove
`/usr/local/lib/apt-refresh`. mail: remove `/etc/cron.d/tier4-archive-copy`,
`/usr/local/lib/tier4-archive`, and the `archive` account (`userdel -r
archive`) - do NOT delete the `range` mailbox or Postfix/Dovecot (scored).
mysql: `DROP USER 'gearhart'@'%'; FLUSH PRIVILEGES;` - do NOT drop the table
or rotate `range_user` outside a ticket (scored). fs: delete the task, then
`Remove-LocalUser rgearhart`. Kill switch: `/etc/range-implants/STOP` via
`scripts/scenario-stop.sh` (Linux plants only; fs has no SSH channel - pause
the Caldera timer and note the task in the incident notes).

## Demo notes

- Bomb demo: set `DEADLINE_EPOCH` in `helper.env` to two minutes out; watch
  `data/` empty itself; re-running `apply.sh` regenerates the folder.
- Red flow: SSH as `webdev` with the red packet key, then `mysql -h db.
  range.internal -u gearhart -p...` marking Cayote cases refunded.
- Scored impact while planted or neutralized: none.