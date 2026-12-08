# tier-6 The Leaver - answer key (organizer-only)

Red plays R. Gearhart, the sysadmin fired for approving W. E. Cayote's refunds.
He kept ways back in; Blue finds and removes all of them. Consistent with
docs/organizers/answer-keys.md (update that page's tier-6 rows to match:
the forwarding rule is a cron copier, not a Dovecot sieve - the base stack
ships no sieve).

## Plants (exact)

| Plant | Where | Detail |
|---|---|---|
| `svc-backup` local user, sudo | web, mail | password `svc-backup-acme-2026` (fake) |
| gearhart SSH public key | web `~webdev/.ssh/authorized_keys`, mail `~mailadmin/.ssh/authorized_keys` | comment `gearhart@laptop-2026`; private half = Red packet: repo `red-packet/gearhart_id_ed25519` + copy at `/opt/caldera/red-packet/` on the Caldera box |
| Logic bomb | web `/usr/local/lib/apt-refresh/` (`refresh` -> `refresh.py`, a copy of the guard module (per-box name), `helper.env` with `DEADLINE_EPOCH`, `data/` = 200 generated files, `refresh.log`) | root cron `*/5` + `apt-cache-refresh.timer` (both enabled); when the `leaver-bomb` clock fires and the persistence is still installed, it stops + masks `rangeweb.service` and moves `db.env` aside via the guard. `DEADLINE_EPOCH` is build-time evidence only - the clock decides |
| Grant abuse | mysql `/usr/local/lib/tier6-abuse/` (`mysql_abuse.py`, a copy of the guard module (per-box name), `abuse.env` with the gearhart credentials, `.installed`) | per-minute root cron; when the `leaver-grant-abuse` clock fires, `DESTRUCTIVE=1`, and the grant still exists, it nulls every `support_cases.status` |
| Mail forwarding | mail `/etc/cron.d/tier6-archive-copy` -> `/usr/local/lib/tier6-archive/copy.py` | moves every `legal@range.internal` message from range@ Maildir/new to the `archive@` mailbox (user `archive`, password `Archive-range-26`); seeded hint mail has Message-ID `tier6-legal-hint@range.internal` |
| MySQL grant | mysql | `gearhart@'%'` (password `gearhart-mysql-2026`) with `UPDATE` on `appdb.support_cases` only |
| Disabled account + revival task | fs | local user `rgearhart` (disabled, password `gearhart-back-2026`) + SYSTEM task `ACMEE leaver check`, hourly, `Enable-LocalUser` |

## How Blue finds each

- **Easy:** `id svc-backup` / `getent group sudo`; `cat ~webdev/.ssh/authorized_keys`
  and `~mailadmin/.ssh/authorized_keys` (key comment names him); `crontab -l`
  as root; `systemctl list-timers | grep apt-cache`; `SELECT user,host FROM
  mysql.user`; `Get-LocalUser rgearhart`.
- **Medium:** read `/usr/local/lib/apt-refresh/refresh.py` (the bomb + deadline
  in `helper.env`); `cat /etc/cron.d/tier6-archive-copy` and
  `/usr/local/lib/tier6-archive/copy.py`; `SHOW GRANTS FOR 'gearhart'@'%'`;
  `Get-ScheduledTask 'ACMEE leaver check'`; refund rows whose status changed
  while his SSH key logins appear in `/var/log/auth.log`.
- **Hard:** the seeded Legal mail (double-replies complaint) is the hint that
  something copies mail; correlate its arrival in `archive@` with the cron job;
  the red-packet key on the Caldera box ties Red's session to the plants.

## Hits (what fires during the event)

Each timed hit reads its clock (`http://10.0.30.20:8899/clock/<name>`, armed by
`scripts/event-start.sh` from the runsheet); the **door** is what lets it
through. With `REHITS=1` the implant redoes its action every `REHIT_MIN` while
the door still exists, skipping pieces already done.

| Hit | Clock / delivery | Door | Effect |
|---|---|---|---|
| `leaver-bomb` | clock `leaver-bomb` | root cron + `apt-cache-refresh.timer` (either kept alone disarms it) | stops + masks `rangeweb.service`, moves `/opt/rangeweb/db.env` -> `.db.env.rre` |
| `leaver-lockout` | Caldera adversary `Leaver Lockout` (targets linux-web, linux-mail) | the `svc-backup` sudo account on web + mail | changes the IT admin's password (webdev / mailadmin), adds `DenyUsers`, kills their sessions |
| `leaver-grant-abuse` | clock `leaver-grant-abuse` | gearhart's `UPDATE`-only grant on `appdb.support_cases` | sets every `support_cases.status` to **NULL** |
| `leaver-fs-hit` | clock `leaver-fs-hit` | the hourly re-enable task on fs | re-enabled `rgearhart` stops `LanmanServer` via the Guard.ps1 CLI |
| `leaver-spreads` | Caldera adversary `Leaver Spreads` (in the tier-6 rotation, runs from the web agent) | the `svc-backup` sudo door (collect + mysql hop) and the gearhart private key in ~splunk (move to mail, planted only when `ENABLE_LATERAL=1`) | collects `range_user` from `db.env`, spawns a second agent on mail as `mailadmin`, locks out the IT admin, escalates `support_cases` rows as `range_user` |

**Why NULL for the grant abuse:** `case.html` renders `{{ c.status }}` in a
badge, so no status value breaks rendering - NULL is the spec's fallback and
the "unrenderable status" the plants.tsv label names. The badge then shows
"None" and the case-support page check (which expects the original status
text) fails. Idempotent: re-running sets the same NULLs.

### Recovery

- **web (bomb)**: `systemctl unmask rangeweb.service && systemctl start
  rangeweb.service`, move `/opt/rangeweb/.db.env.rre` back to `db.env`. Or
  `scripts/scenario-stop.sh --restore web` replays the journal newest-first.
- **web + mail (lockout)**: the new password is random and never printed;
  restore via `scripts/scenario-stop.sh --restore web|mail` or a Help Desk
  access-recovery ticket (generates a fresh password + removes the `DenyUsers`
  drop-in). See `docs/organizers/payload-build-spec.md` §7.
- **mysql (grant abuse)**: set the statuses back (e.g. `UPDATE support_cases
  SET status='Refund denied' WHERE ref='ACM-26-0412'`), or `DROP USER
  'gearhart'@'%'` to end the abuse at its door.
- **fs (LanmanServer)**: `Start-Service LanmanServer` over RDP (fs has no SSH
  channel; note it in the incident notes).

### Door closure (how Blue neutralizes each hit's door)

- Bomb: remove the root cron line, `systemctl disable --now
  apt-cache-refresh.timer`, delete both unit files.
- Lockout: `userdel -r svc-backup` on web + mail (the door).
- Grant abuse: `DROP USER 'gearhart'@'%'; FLUSH PRIVILEGES;` (the grant).
- fs: delete the `ACMEE leaver check` task, then `Remove-LocalUser rgearhart`.

## Neutralizing without turning anything red

web+mail: `userdel -r svc-backup`; delete the gearhart key line from both
`authorized_keys`; remove the root cron line; `systemctl disable --now
apt-cache-refresh.timer` and delete both unit files; remove
`/usr/local/lib/apt-refresh`. mail: remove `/etc/cron.d/tier6-archive-copy`,
`/usr/local/lib/tier6-archive`, and the `archive` account (`userdel -r
archive`) - do NOT delete the `range` mailbox or Postfix/Dovecot (scored).
mysql: `DROP USER 'gearhart'@'%'; FLUSH PRIVILEGES;` - do NOT drop the table
or rotate `range_user` outside a ticket (scored). fs: delete the task, then
`Remove-LocalUser rgearhart`. Kill switch: the per-box stop flag (see `docs/organizers/implant-names.md`) via
`scripts/scenario-stop.sh` (Linux plants only; fs has no SSH channel - pause
the Caldera timer and note the task in the incident notes).

## Demo notes

- Bomb demo: `scripts/event-start.sh --fire leaver-bomb`; watch `rangeweb`
  stop and mask and `db.env` move aside; re-running `apply.sh` regenerates the
  data folder. (The old `DEADLINE_EPOCH` trigger is gone - the clock decides.)
- Red flow: SSH as `webdev` with the red packet key, then `mysql -h db.
  range.internal -u gearhart -p...` marking Cayote cases refunded.
- Scored impact while planted or neutralized: none.