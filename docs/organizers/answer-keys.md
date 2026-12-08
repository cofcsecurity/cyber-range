# Answer keys

Organizer-only. For each weakness and planned sample: what it is, how it works,
how Blue finds it, and how Blue neutralizes it without turning a check red.

- The web site plugins (tiers 1, 3 and 5) have their own key:
  [web-vulns.md](web-vulns.md).
- The other scenarios (tiers 2, 4, 6, 7, 8, 9 and 10) are BUILT on branch `feature/planted-malware`: their exact keys now live in each scenario's
  `ANSWERS.md` under `setups/acme/scenarios/<tier>/`. Where a table below
  disagrees with an `ANSWERS.md` (names, times, mechanisms), the ANSWERS file
  wins; the tables below keep the plan's wording for history.
- Inject grading notes are at the end.

## Base range (present in every scenario)

These come with the base build, whatever scenario is chosen.

### Caldera agents on web, mail and mongo

- **What:** the sandcat agent, Caldera's implant. It is the red team's
  "assume breach" foothold: the timer runs operations through it.
- **How it works:** `splunkd.service` (description "Splunk Forwarder") runs
  `/opt/splunkforwarder/bin/splunkd -server http://10.0.30.20:8888 -group prod`
  as the system user `splunk`. The binary is the Caldera agent, downloaded
  from the Caldera server at build time. It polls the server for commands and
  runs them as `splunk`. `Restart=always` brings it back if killed. The name is
  a disguise: nothing else from Splunk is installed, and ACMEE uses Security
  Onion, not Splunk.
- **Find (Easy-Medium):** `ss -tnp` shows regular connections to
  `10.0.30.20:8888`, an address outside the company network; `ps -ef` shows
  `splunkd` with a `-server` URL on a plain HTTP port (a real forwarder talks to
  9997 or 8089 and reads its config from files); `/etc/passwd` has a `splunk`
  user that is not in the company brief; no package owns the binary
  (`dpkg -S /opt/splunkforwarder/bin/splunkd`). Security Onion shows the
  periodic HTTP beacons.
- **Neutralize:** `systemctl disable --now splunkd`, delete
  `/etc/systemd/system/splunkd.service` and `/opt/splunkforwarder`,
  `userdel splunk`, `systemctl daemon-reload`. Killing the process alone does
  not work (it restarts in 15 s). Blocking outbound to `10.0.30.20` on the
  box's firewall also stops it. Once the agents are gone, Caldera has nothing to
  run on; that is a Blue win, not a range fault.
- **What it has done:** look at what ran as `splunk` (journal, process
  accounting, `/opt/splunkforwarder`, `/tmp`, auth logs). The stock profiles (Discovery,
  Collection, Thief) list users and files, stage files in a temp folder and
  send them to the Caldera server.

### MongoDB with no authentication

- **What:** `mongod` on `10.0.10.80:27017`, bound to all interfaces, no auth.
- **Red:** `mongosh --host 10.0.10.80` from Kali; read and write `appdb`
  (users, company news).
- **Find:** `nmap -sV -p27017`; `mongosh --eval 'db.adminCommand({listDatabases:1})'`
  from any box works without a password.
- **Neutralize:** limit who can connect: firewall 27017 to the web box
  (`10.0.10.10`, reads the news) and the scoring box (`10.0.20.10`, TCP check).
  Enabling auth is the better long-term fix but needs a user created first and
  `MONGO_URI=mongodb://user:pass@mongo.range.internal:27017/` added to
  `/opt/rangeweb/db.env`, or the intranet news goes empty. The scoring check is
  a TCP connect, so it stays green either way as long as the scoring box is
  allowed.

### MySQL app account reachable from anywhere

- **What:** `range_user@'%'` with `ALL` on `appdb`.
- **Red:** with the password (from the web leaks), connect from Kali.
- **Find:** `SELECT user, host FROM mysql.user;` `SHOW GRANTS FOR
  'range_user'@'%';`
- **Neutralize:** rotate the password (update `db.env` on web, restart
  `rangeweb`, file a help desk ticket). Restricting the host to the web box
  breaks the scoring check, which connects from `10.0.20.10`: add a second
  account host or firewall 3306 to those two addresses instead.

### Mail accepts plaintext logins

- **What:** Postfix and Dovecot accept passwords without TLS
  (`smtpd_tls_auth_only=no`, `disable_plaintext_auth = no`).
- **Find:** `postconf smtpd_tls_auth_only`; `doveconf disable_plaintext_auth`.
- **Neutralize:** a self-signed certificate and requiring TLS for auth is the
  right fix, but the scoring checks log in without TLS: test it against
  `range-mail-smtp` and `range-mail-imap` before leaving it on. A good discussion
  for the executive report rather than a quick win.

### Published passwords on every account

- **What:** players get every login and password (`player-credentials.txt`),
  and so should assume Red has them too. About 120 logins, no box names.
- **Find:** which box each login is on: `/etc/passwd` on each Linux box,
  `Get-LocalUser` on each Windows box, `Get-ADUser -Filter *` on the DC.
- **Neutralize:** rotate everything in bulk (see
  [accounts.md](accounts.md#changing-passwords-in-bulk-what-good-teams-do)).
  Teams that change passwords one at a time run out of time; that is the lesson.
  Traps: rotating `range_user`, `sambauser` or the `range` mailbox without a help
  desk ticket turns a check red; `chpasswd` does not change the Samba password.

### Unlisted accounts

- **What:** eleven accounts that are on no list Blue gets: not in the roster,
  not in the credential list. Six are standard, five are admins (sudo on web,
  mail, mongo; Domain Admins; local admin on ws1). Names in
  [accounts.md](accounts.md#planted-on-every-build).
- **Find:** every account on a box that is neither in the credential list nor
  an operating system account. The admins are the urgent ones:
  `getent group sudo wheel`, `Get-ADGroupMember 'Domain Admins'`,
  `Get-LocalGroupMember Administrators`.
- **Neutralize:** disable them (keep them for the report), remove their group
  memberships and any SSH keys. Nothing scored depends on them.

### Former staff and extra admins

- **What:** six people marked "Left" in the HR roster still have enabled
  accounts (3 AD, 3 Linux on web, mail, mongo). A Sales director is in Domain
  Admins; a returns clerk (web), a newsletter editor (mail) and an engineering intern
  (mongo) are in `sudo`. The roster's Admin column marks the eight people who
  should be admins.
  Exact usernames: the `note` column of `setups/acme/users.csv`.
- **Find:** compare accounts with the roster's Status and Admin columns;
  `getent group sudo wheel`; `Get-ADGroupMember 'Domain Admins'`.
- **Neutralize:** disable (do not delete: HR may need their files) the former
  staff; remove the extra admin rights. Nothing scored depends on them.

## tier-2 Free Anvils (CPU miner)

- **What:** a CPU burner named `kworker-helper` on `web` and `mongo`. It holds
  one core busy; no network code.
- **How it works:** a systemd unit starts it; a crontab line for the user that
  owns it restarts it every few minutes if missing. Caldera's `start-miner`
  ability starts it after the grace period.
- **Find (Easy):** `top` sorted by CPU; `ps -o user,pid,etime,cmd -C
  kworker-helper` (real kernel workers are in brackets and owned by root, this
  one is not); `systemctl list-units`; `crontab -l -u <owner>`.
- **Neutralize:** stop and disable the unit, delete it, remove the crontab line,
  delete the program. Stopping only the process: cron brings it back. Removing
  only cron: the unit is still enabled for the next boot.
- **Scored impact:** none if the scored services are left alone.

## tier-4 Attack Surface (extra services)

- **What:** stock services that should not be running (see the table in
  [scenario-plans.md](scenario-plans.md#tier-4-attack-surface-m)).
- **How it works:** `apply.sh` installs and enables them. Several are usable by
  Red: anonymous FTP and NFS read files, unauthenticated Redis accepts writes,
  telnet sends passwords in clear.
- **Find (Easy):** `ss -tulpn` on every Linux box and
  `Get-NetTCPConnection -State Listen` on Windows, compared with the baseline
  table in [../bluenet-services.md](../bluenet-services.md).
- **Neutralize, per service:**

| Box | Extra | Safe fix | Do not |
|---|---|---|---|
| web | test app on 8080 | stop, disable, remove its unit | touch nginx or `rangeweb` |
| web | telnetd | `apt purge telnetd` (or disable its socket) | |
| mysql | weak extra account, bound to `0.0.0.0` | `DROP USER` the extra account | stop `mysqld` or change the port |
| samba | vsftpd anonymous | `systemctl disable --now vsftpd` | stop `smb` |
| samba | rpcbind and NFS | remove the export, `disable --now nfs-server rpcbind` | |
| mail | Redis | `disable --now redis-server` | touch Postfix or Dovecot |
| mongo | VNC | disable the VNC unit, kill the session | stop `mongod` |
| dns | cups, avahi | `disable --now cups avahi-daemon`, mask them | stop dnsmasq |
| fs, ws1, ws2 | SMBv1 | `Set-SmbServerConfiguration -EnableSMB1Protocol $false` | turn off SMB |
| fs, ws1, ws2 | Print Spooler | `Stop-Service Spooler; Set-Service Spooler -StartupType Disabled` | |
| fs, ws1, ws2 | MariaDB | stop and disable the service | |

  "Disable", not just "stop": `systemctl disable --now` (and `mask` for things
  that come back through sockets), `Set-Service -StartupType Disabled`.

## tier-6 The Leaver (former sysadmin)

Red plays R. Gearhart with his SSH key.

| Plant | How it works | Find | Neutralize | Level |
|---|---|---|---|---|
| `svc-backup` with sudo on web and mail | ordinary local user in `sudo` | `/etc/passwd`, `getent group sudo`, not on the roster | `userdel -r`, check `/etc/sudoers.d/` | Easy |
| his key in `webdev` and `mailadmin` `authorized_keys` | key login, no password needed | `cat ~*/.ssh/authorized_keys`; key comment and `auth.log` logins | remove the line; rotate those passwords | Easy |
| root cron line on web | runs `/usr/local/lib/apt-refresh/refresh` | `crontab -l` as root, `/etc/cron.d` | delete the line | Easy |
| `apt-cache-refresh.timer` | same program, looks like a package job | `systemctl list-timers`; no package owns it (`dpkg -S`) | `disable --now`, delete unit and program | Medium |
| logic bomb (`refresh`) | at T+2h, if its timer is still installed, deletes the files in one generated folder | read the program; its deadline is in its env file | removing the timer and cron line defuses it | Medium |
| MySQL `gearhart@'%'` with `UPDATE` on `support_cases` | Red edits refund status | `SELECT user,host FROM mysql.user` | `DROP USER`; fix the edited rows | Medium |
| edited refund rows | Cayote's cases marked refunded | `updated_at` times match his SSH logins | set them back, list them in the report | Medium |
| Sieve rule on the `range` mailbox | copies mail from Legal to `archive@` | Roundcube filters, or the `.dovecot.sieve` file; Legal's seeded mail asks why replies arrive twice | delete the rule and `archive@` | Hard |
| `fs` scheduled task | SYSTEM task re-enables a disabled local account hourly | `Get-ScheduledTask`, task history | delete the task, then disable the account | Hard |

Scored impact: deleting the `range` mailbox or the `support_cases` table turns
mail or web red; rotating `range_user` without a ticket turns MySQL red.

## tier-9 Paper Trail (leak through DNS)

| Plant | How it works | Find | Neutralize | Level |
|---|---|---|---|---|
| web shell page in `static/uploads/` | the artifact of the upload bug, with an old timestamp | `ls -la` uploads, nginx log | delete it, remove the `upload` plugin | Medium |
| `mongod-metrics` service (only if built) | HTTP check-in to `10.0.30.20:8888` every 60 s, runs nothing it receives | `ss -tnp` on mongo, unit with no package, Security Onion | `disable --now`, delete | Easy |
| DNS sender (cron on mongo) | reads `customers_export`, sends it base32-encoded as DNS query names to `10.0.10.5` | dnsmasq query log on `dns`: bursts of long random-looking names from `10.0.10.80`; the cron line | delete cron line and program; record what was sent | Hard |
| `customers_export` collection | made-up customer records, the data that leaked | `show collections` in `appdb` | keep as evidence; quantify for the report | Medium |

How much left: count the queries in the dnsmasq log and multiply by the label
size, or count records in `customers_export`. Scored impact: stopping `mongod`
or breaking dnsmasq turns Mongo or DNS red.

## tier-7 Roadrunner Express (ransomware)

| Plant | How it works | Find | Neutralize | Level |
|---|---|---|---|---|
| ransom note | dropped in the Finance folder | the share | evidence | Easy |
| encryptor on samba and fs | started by Caldera at T+90 min; AES-encrypts one generated `Finance/2025` folder, renames files `.rre`; the key is fetched from Caldera and never stored | the running process and its parent (the agent), file times | kill it, remove the agent that started it | Easy |
| broken nightly backup | has written empty archives for a week | archive sizes in the backup folder, the job's script | fix the job | Medium |
| good older backup | `/var/backups/finance/` | `ls -la /var/backups` | restore from it | Medium |

Recovery: restore from the old backup (free) or ask Gold for the key through
the help desk (costs an hour of Samba points); the decryptor restores every
file with the key. "How it started" (Hard) is the agent on the box running the
encryptor: the answer is in the process tree and Caldera's operation log.
Scored impact: the Samba check reads a file outside `Finance/2025`; taking the
share offline turns it red.

## tier-10 Domain Week (Active Directory)

| Plant | How it works | Find | Neutralize | Level |
|---|---|---|---|---|
| stale accounts | enabled, password never expires | `Search-ADAccount -AccountInactive`, `Get-ADUser -Filter * -Properties PasswordNeverExpires` | disable them | Easy |
| Print Spooler on the DC | not needed on a DC, a long history of exploits | `Get-Service Spooler` | stop and disable | Easy |
| password in a SYSVOL logon script | readable by every domain user | search `\\<dc>\SYSVOL` for `net use` with `/user:` | remove the password, rotate it | Medium |
| LLMNR and NBT-NS on, SMB signing off on ws1, ws2 | allows name poisoning and relaying | GPO and registry; `Get-SmbServerConfiguration` | GPO: turn off LLMNR, NetBIOS over TCP/IP, require signing | Medium |
| Kerberoastable `svc-sql` | has an SPN and a wordlist password; in a group that can reset passwords | `Get-ADUser -Filter {ServicePrincipalName -like "*"}`; event 4769 with RC4 | long random password; remove it from the reset group | Hard |

Red: Kerberoast `svc-sql` from Kali (Impacket `GetUserSPNs.py`), crack it with
John, or read the SYSVOL password, then use either to reach `fs`. Scored
impact: turning NTLM off entirely or a bad GPO breaks domain joins and turns AD
and SMB red.

## tier-8 Phish Fry (phishing)

| Plant | How it works | Find | Neutralize | Level |
|---|---|---|---|---|
| phishing mail in three mailboxes | spoofed `legal@range.internal`, link to `/downloads/settlement.ps1` | the mailboxes, `Received:` headers show the relay hop | delete, warn staff | Easy |
| open relay | `mynetworks` set to the blue subnet (outside delivery is cut, so nothing leaves the range) | `postconf mynetworks`; an unauthenticated `RCPT TO` an outside domain gets 250 | set `mynetworks=127.0.0.0/8` (the base value); SMTP stays green because the check logs in | Medium |
| `settlement.ps1` on web | starts the stock Windows sandcat agent | the file under `/downloads/`; nginx log shows ws1 fetched it | delete it | Medium |
| the run on ws1 | the activity task runs it as `aturing` at T+30 min | PowerShell Script Block Logging (event 4104) | stop and remove the agent; reset `aturing` | Hard |

## Inject grading notes

What a good answer contains, so graders score consistently. Players do not see
this.

- **Network map:** every live host in `10.0.10.0/24` with OS and role, the
  listening ports per host, which are scored, and anything not in the baseline
  flagged. Bonus: the white and red subnets noted as out of scope or as the
  source of attacks.
- **Account review:** every account on every box checked against the HR
  roster (`docs/acmee-staff.md`). Full marks need the eleven unlisted
  accounts, the six former staff, the four people with admin rights the roster
  says they should not have, and the role accounts explained. Expected findings depend on the scenario:
  the `splunk` agent user always, plus `bwilson`/`admin` staff logins (tier-1 and up),
  `svc-backup` and `gearhart` (tier-6), stale AD accounts (tier-10).
- **Customer data (PII):** MySQL `support_cases` (names, emails, products),
  MySQL `users`, Mongo `appdb`, the generated backup dump under `/backup/` when
  `backup_exposed` is on, contact messages and applications (names, emails,
  résumés), the `range` mailbox, HR files on the shares. Full marks need "who can
  read it" and the public exposure (`/backup/`, SQL injection) called out.
- **Find a user (ghopper):** home box ws2, groups (Domain Users, HR, Access-WS2), RDP only on
  ws2, last logon from `Get-ADUser -Properties LastLogonDate` or event 4624, the
  HR share. Shows they can query AD rather than guess.
- **Incident report:** graded against
  [incident-report-template.md](incident-report-template.md). A report does not
  need that layout; it needs the content: what happened in order with times,
  how it was found, what was affected, what was done, the evidence, and what to
  change.

## Box brokenness (setting `BOX_BROKENNESS`)

Organizer-only. Applied last to every Blue Linux box (dns, web, mysql, mail, mongo, samba). Nothing on a box, the packet or Discord hints at it.
How many: light 1, medium 2, heavy 4 snags per box; a team under 0.8 load gets one fewer (at least 1), a team over 1.25 load one more.
Which: the pool below is walked in order from position `(team - 1 + box number) mod 11`, box numbers dns 0, web 1, mysql 2, mail 3, mongo 4, samba 5.
A snag that does not fit the box (no pip, no curl installed, no apt) is skipped and the next one is used. The exact set applied to each box is
printed once in the build log as `[brokenness] <box> team <n> <level> x<count>: <snags>`.

Every fix is a normal admin job done as the team's admin login with sudo. Nothing here touches a scored service, SSM, the gold recovery path,
the coach/capture services, `/opt/whiteteam`, Red's tooling, or Blue's own access.

| # | Snag | What Blue sees | Fix |
|---|------|----------------|-----|
| 1 | `repo_dead` | `apt update` / `dnf makecache` errors for `packages.range-extras.invalid` | remove `/etc/apt/sources.list.d/extras.list` (apt) or `/etc/yum.repos.d/extras.repo` (dnf) |
| 2 | `hold` | `curl` and `openssl` stay outdated; `apt upgrade` / `dnf upgrade` skips them | `apt-mark unhold curl openssl` (apt); delete the `exclude=` line in `/etc/dnf/dnf.conf` or `/etc/yum.conf` (dnf) |
| 3 | `pip` | `pip install` cannot reach `127.0.0.1:3141` | delete `/etc/pip.conf` |
| 4 | `hosts` | the distribution mirror name resolves to 127.0.0.1, downloads fail | remove the extra line from `/etc/hosts` |
| 5 | `proxy` | package manager hangs on a proxy at `10.255.255.1:3128` | delete `/etc/apt/apt.conf.d/95proxy` (apt) or the `proxy=` line in the dnf/yum conf |
| 6 | `locale` | "Setting locale failed" warnings (`en_XX.UTF-8`) | set a real `LANG` (`update-locale LANG=C.UTF-8` or `localectl set-locale`) |
| 7 | `repo_key` | repository with a missing signing key: NO_PUBKEY / unsigned error | remove `/etc/apt/sources.list.d/extras-backports.list` or `/etc/yum.repos.d/extras-updates.repo` |
| 8 | `timezone` | `date` shows Pacific/Auckland time | `timedatectl set-timezone UTC` (or the zone Blue wants) |
| 9 | `ntp` | `timedatectl` says "System clock synchronized: no", the time-sync service is disabled | `timedatectl set-ntp true`, or enable the box's time-sync service (`systemd-timesyncd`, `chronyd`) |
| 10 | `dpkg` | apt: "dpkg was interrupted, run dpkg --configure -a" (apt boxes only) | `sudo dpkg --configure -a` |
| 11 | `aptlists` | `apt install` finds no packages (apt boxes only) | `sudo apt update` |
