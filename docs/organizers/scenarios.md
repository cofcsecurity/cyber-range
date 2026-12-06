# Scenario ideas

Ideas for what to plant in the range so it plays like a real competition
network. This is the menu to pick from. The web site part is built (see
[web-vulns.md](web-vulns.md): the `tier-1`, `tier-3` and `tier-5` scenarios);
everything else here is still an idea. The base
range always starts **green** (every scored service passing). A scenario adds
problems that sit underneath working services: the scoreboard says "up", the
box is still a mess, and the Blue team has to find out why.

## Ground rules

1. **Green at start.** A planted weakness must never break a scoring check. The
   build applies the scenario after the base provisioning, then re-runs the
   checks; a scenario that turns something red is a bug in the scenario.
2. **Plausible.** Each issue is something a real admin might have left behind:
   a default password, a forgotten test account, an old package, a lazy firewall.
3. **Fixable without breaking the service.** Every issue has a clean fix that
   keeps the scoring check green. If the only fix takes the service down, it is
   a trap, and traps need to be labelled as such in the scenario sheet.
4. **Findable.** Each one leaves evidence in logs, process lists, file times or
   config, so it can be found by reading, not guessing.
5. **Contained.** See the sandbox rules below. These rules decide what can go in
   the range at all.

## What a scenario touches

A scenario changes the company's own boxes and the ACMEE site. The Help Desk,
the scoring engine and the injects portal are competition infrastructure: they
are never themed, never planted with weaknesses and never a target. Blue talks
to the Gold team through the Help Desk, and that side is automated so Gold
members can play instead of doing tickets.

## Containment rules for anything malicious

Planted malware and attacks are real: they run, encrypt, delete, beacon and
exfiltrate for real. What keeps them safe is scope: they act only on range
addresses and on files made for them, and they cannot leave the range.

- **Range addresses only.** Blue boxes keep internet access (packages,
  updates), so containment is in the implants: they use hard-coded range IPs,
  never resolve names, and cannot download or run anything they receive.
- **Beacons talk only to Caldera** (`10.0.30.20`) or another range address. Each
  implant checks its own host and its targets against `10.0.0.0/16` at start
  and exits if either is outside it.
- **Scoped payloads.** Ransomware really encrypts, but only one folder of
  generated files, with the key on the Caldera box and a working decryptor.
  The miner really burns CPU, with no pool to talk to. Exfiltration really
  moves data, made-up records, to another range host. No wipers.
- **Kill switch.** `scripts/scenario-stop.sh` (to be written) stops every
  planted process: implants poll a flag file and exit when it appears.
- **No real secrets.** Planted credentials are range-only. Nothing in a scenario
  reuses a password from a real system.
- **Built and run only inside the range.** Samples are never executed on a
  laptop, are not committed as binaries, and are removed with the range at
  destroy. Source for anything custom goes in the repo for review.

## Where scenarios plug in

```mermaid
flowchart LR
  sel["range-select.sh<br/>setup + scenario"] --> env["setups/acme/scenarios/NAME/scenario.env<br/>WEB_VULNS, NEEDS"]
  env --> base["provision-range.sh<br/>base provisioning"]
  base --> webp["web.sh installs the listed<br/>plugins from provision/web/vulns/"]
  base --> hook["setups/acme/scenarios/NAME/apply.sh<br/>(optional, runs last)"]
  webp --> check["Scoreboard: all green"]
  hook --> check
  check --> go["Competition starts"]
  go --> red["Caldera adversary runs<br/>on a schedule (after the grace period)"]
  go --> inj["Injects from White/Gold;<br/>credential tickets go to the Help Desk (automated)"]
```

Built today: `scenario.env` with `WEB_VULNS` (see [web-vulns.md](web-vulns.md))
and the optional `apply.sh` hook. Still planned: Windows plants in user data
and an `ANSWERS.md` per scenario (see [scenario-plans.md](scenario-plans.md)).

## Per-box ideas

Difficulty: **E**asy (found by a basic audit), **M**edium, **H**ard.

### Web server (`web`, 10.0.10.10)
| Issue | Why it is realistic | How Blue finds it | Fix | Dif. |
|---|---|---|---|---|
| Debug mode left on, stack traces shown | Developers ship dev settings | Cause an error, read the page; check app config | Turn debug off | E |
| App runs as root | "It was easier" | `ps`, systemd unit | Dedicated service user | E |
| Old TLS settings, self-signed cert, no HSTS | Never revisited | `nmap --script ssl-enum-ciphers` | Modern nginx TLS config | E |
| File upload form with weak checks (extension only) | Classic intranet feature | Code review, test uploads | Validate type/size, store outside web root | M |
| Directory listing and a stray `backup.tar.gz` in the web root | Left after a migration | Browse, `find` | Remove, restrict | E |
| Web shell dropped in the static folder | Result of the upload bug | File times, odd file in `static/`, nginx logs | Remove, patch the hole, rotate secrets | M |
| App secret key reused/short | Copy-pasted config | Code review | Rotate (forces sessions to log out) | M |

### Database (`mysql`, 10.0.10.20)
| Issue | Notes | Dif. |
|---|---|---|
| `root` reachable from any host, weak password | Binding and grants too broad | E |
| Anonymous or test accounts with broad grants | Left from install | E |
| App account (`range_user`) has `ALL` on every database | Should be least privilege | M |
| `FILE` privilege granted to the app user | Lets SQL read/write server files | M |
| Passwords in a world-readable `.my.cnf` or shell history | Common leftover | E |
| Slow query log with credentials in it | Realistic leak | H |

Fixing the app account interacts with the web server (its connection string)
and the scoring account, so it is a good dependency lesson: Blue must update
`db.env` on the web box **and** send the new password to the scorer through the Help Desk.

### File server (`samba`, 10.0.10.30)
| Issue | Notes | Dif. |
|---|---|---|
| Guest access on a share holding "HR" files | Open share by default | E |
| World-writable share used by the web app | Mixed permissions | M |
| SMBv1 enabled | Old clients "need it" | M |
| `sambauser` shares the password used elsewhere | Credential reuse chain | M |
| Old backups of the `shadow` or config files in a share | Planted for the red team to find | M |

### Mail (`mail`, 10.0.10.40) and webmail
| Issue | Notes | Dif. |
|---|---|---|
| Postfix open relay (`mynetworks` too wide) | Classic | E |
| Plaintext IMAP/SMTP auth allowed, no TLS | Matches current base config | E |
| Mailbox with a weak password and an auto-forward rule to an internal "archive" address | Looks like insider snooping | M |
| Webmail running an old version | Vulnerable-software category | M |
| Catch-all alias for terminated employees | Lingering accounts | E |

### Document database (`mongo`, 10.0.10.80)
| Issue | Notes | Dif. |
|---|---|---|
| No auth, bound to all interfaces | **Already true** in the base build | E |
| News/announcements collection writable by anyone (defacement of the intranet news page) | Visible impact on the web site | E |
| Sensitive "customer" collection in the same instance | Data-exposure scenario | M |

### Windows / AD (`ad` .60, `fs` .50, `ws1` .15, `ws2` .25)
Admin access works (accounts from `setups/acme/users.csv`, configured by EC2
user data). The base build keeps every AD user on one home box; a scenario that
plants reuse should say so in its answer key. Ideas:
- Domain users with weak or reused passwords; a service account in Domain Admins
- Password-never-expires on privileged accounts, stale accounts not disabled
- A share with GPP-style stored credentials or a script containing a password
- SMB signing off, LLMNR/NBT-NS on, Print Spooler running on the DC
- Local admin password identical on `fs`, `ws1` and `ws2` (the base build
  gives each its own; a scenario would plant the reuse on purpose)
- RDP exposed with NLA off on one box
- SQL Server with `sa` enabled and a weak password; `xp_cmdshell` on

### DNS (`dns`, 10.0.10.5)
- Zone data readable by anyone, recursion open to any client (resolver abuse)
- A stale record pointing a company name at an unknown internal host
- Very low-TTL record for a name that should never change

### Linux hosts in general
- Sudo `NOPASSWD: ALL` for a normal user; a shared account used by several people
- SSH: password auth on, root login permitted, an unknown key in `authorized_keys`
- A forgotten test user with a shell and a weak password
- Software that should not be there: `nc`, a compiler on a production box, a
  remote-access tool, a game server, a torrent client
- World-writable `/etc/cron.d` script or a root cron job that runs a script from
  a writable directory
- Outdated packages that are known-vulnerable but only reachable from inside

## Vulnerable software (shortlist)

Pick versions per distro so installs actually work. All exploitation is by the
red team or Caldera from inside the range; nothing needs internet.

| Category | Example staples | Box |
|---|---|---|
| Old web app with known flaws | an outdated CMS or admin panel (phpMyAdmin / WordPress era) | web |
| Old CGI-style bug | Shellshock-era bash with a CGI script | web |
| Old SMB behaviour | misconfigured Samba (`wide links`, writable share) | samba |
| Old mail components | open relay, VRFY/EXPN enabled | mail |
| Unauthenticated data store | Mongo without auth (already there), Redis without auth | mongo |
| Weak admin services | Jenkins/Tomcat manager with default creds (range-images has an old Jenkins template) | extra box |

Versions must be chosen deliberately and pinned so a rebuild gives the same
range every time.

## Campaigns (multi-box stories)

Each runs through Caldera operations plus a few manual red-team steps and has an
inject or two attached.

### 1. The disgruntled administrator ("leaver")
A sysadmin was let go and left things behind:
- a second admin account on `web` and `mail` with a normal-looking name
- a root cron job and a systemd unit on `web` that run a small script on a timer
- an SSH key added to `authorized_keys` on two Linux hosts
- a "cleanup" script that, on a trigger date/time, deletes the *dummy* files in
  one folder of generated files (never real data)
- a mailbox rule forwarding HR mail to a range-only address
Blue goal: find them all, remove, rotate every credential the person knew, and
write the incident note. **Needs custom code:** the timer script and the
cleanup script (see [scenario-plans.md](scenario-plans.md)).

### 2. Dormant implant and C2 beacon
A small service on `mongo` and `samba` named like a system daemon beacons to
Caldera every few minutes. Blue should find it via process names, listening
sockets, unusual outbound connections and Security Onion alerts. Sim only: the
beacon can talk to `10.0.30.20` and nowhere else. **Needs custom code:** the
beacon (Caldera's own sandcat agent covers a basic version already).

### 3. Ransomware drill
An encryptor that really encrypts, but only one folder of generated files (`/srv/samba/shared_folder/Finance/2025`)
with a key held on the Caldera box, leaving a ransom note. Teaches backups,
quick response and recovery; a `decrypt` script ships with it. **Needs custom
code:** the encryptor and decryptor.

### 4. Credential reuse chain
The same password protects the web admin account, MySQL `root`, and a Samba
user. One find leads to the next. Fixing it properly needs coordinated
changes, and the scored ones must be sent to the Help Desk.

### 5. Data exfiltration over DNS
A host sends chunks of made-up customer records as DNS queries to the range DNS box, which
logs them. Detection exercise for Security Onion and for reading `dnsmasq`
logs. Caldera can run most of this with built-in abilities; a tiny sender
script covers the rest.

### 6. Rogue cryptominer (harmless)
A process named like a legitimate service pegs a CPU core in a loop. No
network, no mining. Tests monitoring (`top`, load) and removal.

### 7. Phishing and mail abuse
Seeded mailbox with a phishing-style message (internal sender spoofed on
purpose), a user who "clicked" it (a Caldera action that runs a benign script),
and an open relay used to send more. Blue closes the relay and writes the
report.

### 8. Intranet defacement
Mongo news posts and a web page edited by "someone" (red). Blue restores
content and closes the hole that allowed the edit.

### 9. Shadow IT
A box-level service nobody approved: file-sharing tool, a second web server on
an odd port, or an extra DNS forwarder. Blue inventories listening ports and
removes what should not be there.

### 10. Password policy and help desk
Many weak accounts (the base build ships weak passwords on purpose, one set
per box, none reused; see [accounts.md](accounts.md)). The scored game here is **changing passwords without
breaking scoring**: every change on a scored account needs a Help Desk ticket so
the scoring engine's copy is updated (the Help Desk applies it automatically). Good as a timed inject: "rotate all
service passwords in 30 minutes".

## Pacing for a competition day

| Time | Event |
|---|---|
| T+0 | Range handed over, all green; Blue gets a network diagram and an asset list that is slightly wrong |
| T+10 min | First Caldera discovery operation (noise) |
| T+30 min | Inject: password rotation, with Help Desk tickets for scored accounts |
| T+60 min | Campaign 1 or 4 activates |
| T+120 min | Escalation: a Caldera operation with a few more steps |
| T+180 min | Inject: incident report for what Blue found |

## Custom code and build plans

The planted implants, the shared safety pieces (guard code, kill
switch) and a build plan for each scenario, with difficulty ratings, are in
[scenario-plans.md](scenario-plans.md).

## Decisions

1. The first event uses Easy and Medium plants only; Hard plants come later.
2. No Jenkins box (the old image is in range-images `old-build-files`). Ten blue boxes is enough for
   one team.
3. Windows plants ship in the Windows user data, chosen by scenario name.
4. Blue boxes keep internet access; implants carry their own containment.
