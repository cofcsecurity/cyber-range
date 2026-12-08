# Services on the blue network

Blue subnet `10.0.10.0/24`, domain `range.internal`. The Help Desk, scoring
engine and injects portal are not here: they are competition infrastructure on
the white subnet (`10.0.20.0/24`).

## Service baseline: what should be running

This table is the canonical answer to "what is supposed to be on this network".
Each box runs its scored service, plus the minimum it needs to be administered.
**Nothing else should be listening.** Anything beyond this list is attack surface
Blue should remove (see the next section).

| Box | IP | Must run (scored) | Port | Scored check | Also allowed | Notes |
|---|---|---|---|---|---|---|
| dns | .5 | dnsmasq | 53 | `range-dns` | sshd 22 | A records for every box, MX for the domain |
| web | .10 | nginx + the ACMEE site (gunicorn, Flask) | 80, 443 | `range-web` | sshd 22 | reads MySQL and Mongo |
| mysql | .20 | MySQL | 3306 | `range-mysql` | sshd 22 | database `appdb`, user `range_user` |
| samba | .30 | Samba share `shared_folder` | 445 | `range-samba` | sshd 22 | |
| mail | .40 | Postfix, Dovecot | 25, 587, 143, 993 | `range-mail-smtp`, `range-mail-imap` | sshd 22 | mailbox `range@range.internal` |
| mail | .40 | Roundcube webmail | 80 | `range-webmail` | | `/roundcube/` |
| mongo | .80 | MongoDB | 27017 | `range-mongo` | sshd 22 | company news, users |
| ad | .60 | AD domain controller `CyberSecurity.Club` | 389, 445, 3389 | `range-ad` (TCP 389) | DNS 53, Kerberos 88, LDAP/GC | domain services the members need |
| fs | .50 | File server `ACMEE-FS1` | 445, 3389 | `range-fileserver` (TCP 445) | | shares Public, Finance, HR, Engineering |
| ws1 / ws2 | .15 / .25 | Workstations `ACMEE-WS1/2` | 3389 | `range-ws-1/2` (TCP 3389) | | join the domain, simulate daily use |

Dependencies: web needs MySQL (503 without it) and Mongo (news is empty without
it); webmail needs Dovecot and Postfix on the same box; the domain members need
the DC's DNS, Kerberos and LDAP; every box resolves names through DNS. SSH (22)
on the Linux boxes is for admin, not scored. Blue may lock it down but should
not need to remove it.

## Attack surface: what Blue should remove

A real server accumulates services nobody needs: a leftover FTP daemon, a second
web server from a test, a database bound to the world, printer and discovery
daemons. Each open port is a door for the red team and for Caldera's abilities.
The defender's job is to **reduce attack surface**: find everything that is
listening, compare it against the baseline above, and disable or firewall off
whatever is not required, without breaking a scored service.

The base build is clean. A scenario (see
[organizers/scenario-plans.md](organizers/scenario-plans.md), the Attack Surface
tier) plants the extra services; the per-box list of what is planted, why it is
risky, and how to remove it safely is in that scenario's answer key. The method
Blue learns is always the same:

```
ss -tulpn            # every listening socket and the process behind it
systemctl list-units --type=service --state=running
```

on Linux, and on Windows:

```
Get-NetTCPConnection -State Listen | Sort-Object LocalPort
Get-Service | Where-Object Status -eq Running
```

Then: is this in the baseline? If not, who owns it, is anything using it, and can
it be stopped and disabled (not just killed, so it stays gone after a reboot)?

## Accounts

Every box has its own accounts; no login or password works on more than one
box. Windows boxes have local accounts plus Active Directory users, each AD user
allowed in on one box only. The account map and the reasons behind it are
organizer-only: `docs/organizers/accounts.md`.

Each Blue player is handed a jump box login of their own and a list of every company login IT knows about and
password, without saying which box each belongs to; see
`docs/organizers/discord-message.md`.

## Not built yet

Roughly in the order they would matter for a CCDC-style event:

1. A firewall or router box. Blue is one flat subnet behind security groups,
   with nothing like pfSense to harden.
2. IIS and MSSQL on the Windows boxes.
3. An FTP or SFTP server.
4. SSH as a scored service.
5. An HTTPS check. The web box serves 443 with a self-signed certificate, but
   only port 80 is scored.
6. Backup, monitoring, NTP and central syslog servers.
7. A second DNS server or mail relay, for failover scenarios.
8. More database depth: a second schema, replication.
