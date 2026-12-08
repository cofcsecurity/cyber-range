# Scenario plans

Plans for the scenarios after `tier-5`. The idea list and ground rules are in
[scenarios.md](scenarios.md); the answer keys are in
[answer-keys.md](answer-keys.md). None of these is built yet. Effort: S is an
evening, M a few days, L a week or more.

## Difficulty

Players are club members in a CCDC-style event: a few know Linux well, one or
two know Windows, most have not worked an incident. Targets for each scenario:

- About half the plants are Easy (found with `ps`, `ss`, `crontab -l`,
  `systemctl list-timers`, `/etc/passwd`, local users and groups), a third are
  Medium (need a log, a config file or a second box), and one or two are Hard.
- A team that does the basics finds the Easy plants in the first hour and most
  Medium ones by the end of the day.
- Every plant leaves evidence on the box or in Security Onion.
- Blue needs no extra tools to find anything.
- Every fix is normal admin work: remove a user, a key, a job, a grant, a rule.
- Gold can give hints through an inject (first where to look, then what it is).
  Each hint costs a few points.

Plants use ordinary names (`svc-backup`, `apt-cache-refresh.timer`,
`kworker-helper`). The ACMEE jokes stay in the story and the notes; the
mechanics work the way they do on a real network.

| Scenario | Overall | Easy | Medium | Hard |
|---|---|---|---|---|
| tier-2 Free Anvils | Easy (warm-up; stack it with another tier) | the busy process | the crontab that restarts it | none |
| tier-4 Attack Surface | Easy-Medium | extra listening services vs the baseline | binding and dependency checks before disabling | none |
| tier-6 The Leaver | Medium | extra admin, SSH keys, cron line | systemd timer, MySQL grant, changed refund rows | Sieve forward rule, Windows scheduled task |
| tier-7 Roadrunner Express | Medium | ransom note, the process | failed backup job, the restore | how it started |
| tier-8 Phish Fry | Medium | the phishing mail | open relay, the downloaded script | PowerShell logs on ws1 |
| tier-9 Paper Trail | Medium-Hard | odd process and its unit | web shell, upload log | DNS exfiltration |
| tier-10 Domain Week | Hard | stale accounts, Print Spooler on the DC | password in a SYSVOL script, LLMNR and SMB signing | Kerberoastable `svc-sql` |

Two Hard plants come with help built in. The Sieve rule in tier-6 has a seeded
mail from Legal asking why replies arrive twice. DNS exfiltration in tier-9 has
dnsmasq query logging on. Hash capture and relaying were left out of tier-10:
most teams cannot defend against them in one day.

## Shared pieces

Build these before the first scenario that plants anything outside the web site.

| Piece | What it does | Effort | Status |
|---|---|---|---|
| Guard code (`sim/guard.py`, `sim/Guard.ps1`) | Copied into each implant at build time. Refuses to run on a host outside `10.0.0.0/16`, refuses any target that is not a range address on its allowlist and any path outside its folder, and exits when the stop flag exists. Reports what it did to Caldera, not to a log on the box. | S | **built** (`sim/`, contract in `sim/README.md`) |
| `scripts/scenario-stop.sh` | Kill switch, run from the organizer's laptop. Writes the stop flag on every box through the bastion and pauses the Caldera timer. Implants check the flag every few seconds. `--resume` clears it. One flag per box: `/etc/range-implants/STOP` (Linux), `C:\ProgramData\range-implants\STOP` (Windows); Windows boxes have no SSH channel, so the script pauses the timer and prints the RDP instructions. | S | **built** |
| Windows plants | Shipped in the Windows user data: `range-up.sh` exports the scenario name to Terraform (`TF_VAR_scenario_name`), `windows-accounts.tf` embeds `setups/acme/scenarios/<scenario>/windows/<box>.ps1` (gzip+base64, box = dc/fs/ws1/ws2), and `windows-box.ps1.tftpl` runs it at the end of setup as SYSTEM and deletes it afterwards (log: `C:\ProgramData\acmee\scenario-setup.log`). Timed actions run through Caldera's Windows agent. No new remote access to the Windows boxes is needed. | M | **built** (mechanism; per-scenario scripts pending) |
| Scenario folder | `setups/acme/scenarios/NAME/` holds `scenario.env`, `apply.sh`, `verify.sh` (plants in place, all checks green), `ANSWERS.md`, `caldera/` (adversary and ability files, loaded by `caldera.sh`), `sim/`, `windows/` and `injects/`. | S | per scenario |

Blue boxes keep internet access for packages and updates, so containment is in
the implants themselves (see below), not in the network.

Operational note from the live test (2026-12-04): the bastion sshd drops or
delays the SSH banner when a burst of fresh connections arrives ("Connection
timed out during banner exchange"), and failed attempts pile up pre-auth
connections that make it worse. Every scenario script and the kill switch now
multiplex: the first connection to a box opens a persistent master
(`ControlMaster=auto`, socket under a per-run temp dir) and all later sessions
ride it. If you add a new organizer script that reaches boxes through the
bastion, give its `ProxyCommand` the same three `-o Control*` options (see any
`verify.sh` for the pattern).

```mermaid
flowchart LR
  base["Base provisioning<br/>(all green)"] --> apply["scenario apply.sh (Linux)<br/>+ windows/*.ps1 in user data"]
  apply --> verify["verify.sh<br/>plants present, checks green"]
  verify --> start["Competition starts"]
  start --> cal["Caldera: scenario adversaries<br/>after the grace period"]
  start --> inj["Injects"]
  stop["scenario-stop.sh"] -. "any time" .-> cal
```

## Scenarios

"Scored impact" names the checks a careless fix turns red.

### tier-6: The Leaver (M)

ACMEE fired its sysadmin, R. Gearhart, after he kept approving W. E. Cayote's
refunds. He kept a few ways back in. The Red team plays him and starts with his
SSH key.

Plants:
- `web`, `mail`: an admin account `svc-backup` with sudo; his key in
  `authorized_keys` for `webdev` and `mailadmin`.
- `web`: a root cron job and `apt-cache-refresh.timer`, both running
  `/usr/local/lib/apt-refresh/refresh` (the logic bomb below).
- `mail`: a Sieve rule on the `range` mailbox copying mail from Legal to
  `archive@range.internal`, which he can still read.
- `mysql`: `gearhart@'%'` with `UPDATE` on `support_cases`.
- `fs`: a SYSTEM scheduled task that re-enables a disabled local account hourly.

Red marks Cayote's cases refunded through the MySQL account and reads the
forwarded mail. If the timer is still there at T+2h, the logic bomb deletes the
files in one generated folder.

Blue finds the keys, accounts, timer, rule, grant and task, and the refund rows
whose `updated_at` times match his SSH logins.

Scored impact: deleting the `range` mailbox or the `support_cases` table turns
mail or web red; rotating `range_user` without a help desk ticket turns MySQL red.

To write: `apply.sh`, `windows/leaver.ps1`, the logic bomb, Caldera abilities
for the refund edits, `ANSWERS.md`, an inject ("list every access the former
admin still had").

### tier-9: Paper Trail (M)

Cayote's lawyers keep quoting internal email. Someone is leaking support cases.

Plants:
- `web`: the `upload` plugin and a web shell already uploaded to
  `static/uploads/`, showing how they got in.
- `mongo`: a `mongod-metrics` service (the beacon) checking in with Caldera,
  and a cron job sending the `customers_export` collection out as DNS queries
  to `dns`.
- `dns`: query logging on.

Red runs Caldera collection on `mongo` through the beacon, then the DNS sender.

Blue finds the upload, the service and its connections to 10.0.30.20:8888, the
cron job, and the run of long base32 DNS names in the dnsmasq log or Security
Onion.

Scored impact: stopping `mongod` instead of the implant turns Mongo red;
breaking DNS on `dns` turns DNS red.

To write: beacon, DNS sender, web shell, `customers_export` seed (made-up
names), `ANSWERS.md`, an inject ("Legal wants a timeline of what left").

### tier-7: Roadrunner Express (M)

A ransom note signed "Roadrunner Express" appears on the shared drive: pay in
birdseed or lose the finance files.

Plants:
- `samba`: `/srv/samba/shared_folder/Finance/2025/`; `fs`:
  `D:\Shares\Finance\2025\`. Both hold a few hundred generated invoices and
  refund logs.
- The encryptor on both, started by Caldera at T+90 min. The key stays on the
  Caldera box.
- `samba`: a nightly backup job that has written empty archives for a week.
  An older good backup sits in `/var/backups/finance/`.

Blue finds the note, the process and the broken backup, then restores from the
old backup or asks Gold for the key. The key costs as many points as the Samba
service earns in an hour.

Scored impact: the Samba check reads a file outside `Finance/2025`, so it stays
green during the attack. Taking the share offline turns it red.

To write: encryptor and decryptor (Python and PowerShell), file generator,
backup job, Caldera ability, `ANSWERS.md`, an inject ("brief the CEO: what
happened, what was lost").

### tier-10: Domain Week (L)

An auditor's report says the ACMEE domain is held together with anvils.

Plants (Windows user data):
- `svc-sql` with an SPN and a password from the Kali wordlist, in a group that
  can reset passwords.
- A SYSVOL logon script that maps a drive with a password in it.
- LLMNR and NBT-NS on, SMB signing off on `ws1` and `ws2`, Print Spooler on the DC.
- Two stale accounts, enabled, password never expires.

Red Kerberoasts `svc-sql`, cracks it on Kali, reads the SYSVOL script, and uses
either password to reach `fs`.

Blue finds the SPN, the script, the settings and the stale accounts, and fixes
them with Group Policy and account changes.

Scored impact: turning NTLM off entirely, or a bad GPO, can break the domain
joins and turn AD and SMB red.

To write: `windows/*.ps1` for each plant, the Kali wordlist, Windows Caldera
agents on `ws1` and `ws2` (stock sandcat), `ANSWERS.md`. No custom implant.

### tier-8: Phish Fry (M)

"URGENT: Cayote settlement, sign today" arrives from a spoofed
`legal@range.internal`.

Plants:
- `mail`: `mynetworks` widened from `127.0.0.0/8` to the blue subnet, so any
  blue host can send as anyone without signing in (an open relay). Delivery
  outside the range is cut with `default_transport = error`, so the relay
  accepts outside mail (what Blue tests for) but never sends it to the
  internet; the phishing mail in three mailboxes.
- `web`: `/downloads/settlement.ps1`, the "attachment".
- `ws1`: the activity task opens the link once at T+30 min and runs the script
  as `aturing`. The script starts the stock Windows sandcat agent.

Red sends more phish through the relay from a blue host it has an agent on, and
runs discovery as `aturing`.

Blue finds the relay, the headers, the script run in the PowerShell log (Script
Block Logging is on) and the agent, closes the relay without breaking SMTP, and
writes a short note for staff.

To write: mail seeds, relay config, `settlement.ps1`, activity task change,
`ANSWERS.md`, inject.

### tier-2: Free Anvils (S)

Someone is mining AnvilCoin on company servers.

Plants: the CPU burner on `web` and `mongo` as `kworker-helper`, started by a
systemd unit, restarted by a user crontab entry.

Blue finds the load, the process and both ways it restarts.

To write: CPU burner, `apply.sh`, `ANSWERS.md`. Stacks with any other tier.

### tier-4: Attack Surface (M)

The canonical "what should be running" baseline is in
[../bluenet-services.md](../bluenet-services.md). This scenario plants the
opposite: real, unnecessary services left running on the boxes, each an extra
door for the red team. The lesson is attack-surface reduction: find everything
listening, compare it to the baseline, and disable what is not needed without
breaking a scored service.

Everything here is a stock package, enabled by `apply.sh`; none of it is custom
malware, so no guard module is involved. Several are things Caldera or Kali can
then actually use, which is the point: leaving them up has a consequence.

Plants (each real, each removable):

| Box | Planted service | Port | Why it is surface | Red use |
|---|---|---|---|---|
| web | a second web server (a test app on 8080) | 8080 | an un-maintained extra app | more web to attack; a Caldera discovery hit |
| web | telnet (`telnetd`) | 23 | plaintext admin, long obsolete | credential sniffing, a login to brute |
| mysql | MySQL bound to `0.0.0.0` and reachable with a weak extra account | 3306 | the DB should not take logins from the whole VPC | direct DB access from Kali |
| samba | `vsftpd` with anonymous read on a share | 21 | a file service nobody needs | read files without creds |
| samba | `rpcbind` / NFS export | 111, 2049 | an open export of a directory | mount and read from Kali |
| mail | Redis with no auth on all interfaces | 6379 | an extra data store, unauthenticated | read/write, a known foothold path |
| mongo | a VNC or X server | 5900 | remote desktop nobody set up on purpose | screen access |
| dns | `cups` / avahi (printing, discovery) | 631, 5353 | desktop daemons on a server | noise and extra surface |
| fs / ws1 / ws2 | SMBv1 enabled; Print Spooler running; the AMI's unscored MariaDB on 3306 | 445, 3306 | legacy protocol and an unused DB | SMBv1 exploits, spooler abuse |

Blue inventories listening sockets (`ss -tulpn`, `Get-NetTCPConnection`), checks
each against the baseline, and disables and masks the extras (so they do not come
back on reboot). The scored services stay up throughout.

Scored impact: disabling the planted MySQL account or MariaDB is safe; stopping
`mysqld` itself, or Samba, or the Spooler on the DC where the domain needs it,
turns a check red. The answer key lists, per box, which services are planted,
which are the real scored ones, and the exact disable step for each.

To write: `apply.sh` that installs and enables the extras (idempotent), a
`verify.sh` that confirms they are up and the scored checks are still green, the
matching Caldera abilities for the ones Red should use, and `ANSWERS.md`. A good
first-event scenario: it is almost all Easy, teaches the single most useful
habit, and stacks with any other tier.

### Event day

Scenarios can stack: tier-5 from the start, tier-2 at T+30 min, tier-6 at
T+60 min, tier-7 at T+90 min. `scenario.env` gets
`INCLUDES="tier-5 tier-2 tier-6 tier-7"` and the Caldera schedule gets a start
time per scenario. The first event runs tier-5 with tier-2 and tier-6 only
(Easy and Medium); Hard plants start at the second event.

## Planted malware samples

Each sample below is real code that runs, but scoped to the range (see
"Containment"). Caldera already covers remote control (sandcat on Linux and
Windows) and discovery, collection and staging (stock abilities); the Red team
uses standard Kali tools for Kerberoasting and cracking. The samples here are the
pieces Caldera does not ship. Each lives as source in its scenario's `sim/`
folder and is installed by that scenario's `apply.sh` (Linux) or Windows user
data. None is built yet; the checkboxes track the build.

For each: **what** it does, **where** it runs, **how** it is built, and **how
Caldera drives it** (see "Caldera wiring" for the shared mechanism).

### Shared pieces

- [x] **Guard module** (`sim/guard.py`, `sim/Guard.ps1`). Every sample calls it
  first. It aborts unless the host's own IP is in `10.0.0.0/16`, rejects any
  destination that is not a range IP literal on a hard-coded allowlist
  (`10.0.30.20` Caldera, `10.0.10.5` DNS), rejects any path outside the
  sample's one working directory (symlinks resolved and re-checked), and exits
  if the stop flag exists.
- [x] **Stop flag + `scripts/scenario-stop.sh`**. Writes the flag on every box
  over the bastion and pauses the Caldera timer; samples poll it every few
  seconds and exit. `--resume` clears it. One flag per box:
  the per-box stop flag (Linux; names in docs/organizers/implant-names.md), `C:\ProgramData\range-implants\STOP`
  (Windows); Windows has no SSH channel, so the script pauses the timer and
  prints the RDP instructions.

### tier-2: CPU burner (`kworker-helper`)

- [x] Built (branch `feature/planted-malware`): exact paths, times and names in the scenario's `ANSWERS.md`.
- **What:** holds one CPU core near a set percentage in a compute loop. No
  network code at all.
- **Where:** `web` and `mongo`, as a systemd unit; a user crontab entry
  restarts it if killed (so Blue has to find both).
- **How:** a short Python loop with a duty cycle; reads the target percent from
  an env file; checks the stop flag each cycle. `apply.sh` drops the unit and
  the crontab line.
- **Caldera:** an ability `start-miner` that writes the unit and starts it; part
  of the `Free Anvils` adversary profile.

### tier-6: logic bomb (`refresh`)

- **What:** on a timer, appends a line to a log. Past a deadline, if its own
  unit is still installed, deletes the files inside one generated folder, then
  exits. Reversible: the folder is regenerated by `apply.sh`.
- **Where:** `web`, as a root cron job and a systemd timer named like a package
  job (`apt-cache-refresh.timer`).
- **How:** a guarded script that only ever targets its one allowlisted folder
  and refuses any other path; the deadline is an env value so a test run can use
  two minutes.
- **Caldera:** nothing needed; it is time-driven. The answer key gives the
  deadline so organizers can demo it.
- [x] Built (branch `feature/planted-malware`): exact paths, times and names in the scenario's `ANSWERS.md`.

### tier-9: DNS exfiltration sender

- **What:** reads the generated `customers_export` collection and sends it,
  base32-encoded in query labels, to the range DNS box only.
- **Where:** `mongo`, as a cron job.
- **How:** guard module, then chunk-and-send to `10.0.10.5`; the destination is
  hard-coded and the guard rejects anything else.
- **Caldera:** ability `exfil-dns` under the `Paper Trail` profile, run after the
  collection step.
- [x] Built (branch `feature/planted-malware`): exact paths, times and names in the scenario's `ANSWERS.md`.

### tier-9: beacon (`mongod-metrics`) - decided: NOT built, stock sandcat covers it

- **Decision (2026-12-04):** the base build already runs the stock sandcat
  agent on `web`, `mail` and `mongo` (`splunkd.service`, user `splunk`,
  documented in the answer key as a base-range finding Blue is expected to
  find). Red's collection step on `mongo` therefore already works through the
  existing agent with stock Collection abilities - no custom implant is needed
  for the attack to run. A second, quieter beacon on the same box would only
  duplicate the base-range discovery lesson while adding another live implant
  to maintain and contain. The scenario's findables stay the web shell, the
  DNS cron sender and the exfil queries in the dnsmasq log.
- Consequence: `tier-9/scenario.env` lists `NEEDS="ENABLE_CALDERA ENABLE_BEACONS"`
  so the agent is guaranteed present, and the `exfil-dns` ability runs through
  the existing `splunkd` agent.

### tier-9: planted web shell

- **What:** a page left in `static/uploads/` that looks like a file-manager
  login, as the artifact of the earlier upload bug. Detection target; it is the
  evidence, not a live command runner.
- **Where:** `web`.
- **How:** a static page dropped by `apply.sh` with a realistic upload timestamp.
- **Caldera:** none.
- [x] Built (branch `feature/planted-malware`): exact paths, times and names in the scenario's `ANSWERS.md`.

### tier-7: encryptor and decryptor

- **What:** the encryptor really AES-encrypts the files in one generated finance
  folder, renames them `.rre` and leaves a ransom note. The decryptor reverses
  it with the key held on the Caldera box.
- **Where:** `samba` and `fs`.
- **How:** guard module, then encrypt the one allowlisted folder; the key is
  fetched from Caldera at run time and never written to the box. The scored
  Samba check reads a file outside that folder, so the service stays green.
- **Caldera:** ability `ransom-run` under the `Roadrunner` profile, scheduled at
  T+90 min; a second ability serves the key to the decryptor on request.
- [ ] Build both; test the decryptor restores every file.

### tier-8: phishing payload (`settlement.ps1`)

- **What:** starts the stock Windows sandcat agent pointed at `10.0.30.20`.
  Nothing else.
- **Where:** `ws1`, fetched from the web box's `/downloads/` and run by the
  activity task that "opens" the phishing link.
- **How:** a short PowerShell script; the agent is Caldera's own.
- **Caldera:** the new agent joins a Windows group; the `Phish Fry` profile runs
  discovery as that user.
- [ ] Build the script and the activity-task trigger.

## Caldera wiring

How Caldera works, and whether it can be scheduled to match a competition and
act as our red team, is covered in [../tools.md](../tools.md). In short: it is
assume-breach (it starts from a planted agent, it does not gain the first
foothold), it runs ATT&CK-mapped abilities in the profile order you set, and the
timer rotates the profiles you list after the grace period.

The samples are real programs on the boxes; Caldera's job is to start them on a
schedule so Red activity looks like a campaign. The mechanism already exists
(`provision/caldera.sh`, `provision/caldera-attack.py`, the systemd timer); a
scenario adds files and a name.

1. **Abilities.** Each action Caldera should take is a YAML ability under a
   scenario's `caldera/abilities/`. An ability has an id, a tactic/technique, a
   platform (`linux` / `windows`) and an executor command line. For these
   samples, the command that launches the installed sample (for example, start
   its systemd unit, or run the script in its folder). Abilities reference the
   sample by its on-box path; they do not carry the payload.
2. **Adversary profile.** A YAML adversary under `caldera/adversaries/` lists
   the ability ids in order (`Free Anvils`, `Paper Trail`, `Roadrunner`,
   `Phish Fry`). That ordered list is the attack chain.
3. **Loading.** `provision/caldera.sh` ships the selected scenario's
   `caldera/` directory to the Caldera box (`provision-range.sh` tars it over
   with the other provision files) and bind-mounts it into the stockpile
   plugin data dir (`plugins/stockpile/data/{abilities,adversaries}/scenario/`)
   at container start. Caldera scans those trees recursively at startup
   (`data_svc` globs `<plugin data>/abilities/**/*.yml`), so the scenario's
   abilities and profiles are present at boot with no image rebuild.
   (Caldera 5.2.0 format: abilities use `platforms:` with `sh`/`psh`/`cmd`
   executors and `technique.attack_id`; adversaries use `atomic_ordering`,
   the format the stock "Discovery"/"Collection"/"Thief" packs use.)
4. **Scheduling.** The systemd timer runs `caldera-attack.py --next`, which
   rotates through `CALDERA_ADVERSARIES` in `provision/range.env`. A scenario
   sets that list to its own profiles and sets the start delay to the grace
   period. The scheduler already refuses to stack operations and skips when no
   agent is alive.
5. **Agents.** Linux agents (web, mail, mongo) already run as `splunk` (`splunkd.service`).
   tier-10 and tier-8 add stock Windows sandcat agents on `ws1`/`ws2`; no custom
   agent is written.

So "make Caldera actually use them" is: install the sample (apply.sh / user
data) → write an ability that launches it → list that ability in an adversary
profile → put the profile name in `CALDERA_ADVERSARIES` → the timer runs it
after the grace period.

- [x] Add the `caldera/` copy step to `provision/caldera.sh` (bind-mounted
  stockpile dir, see "Loading" above).
- [ ] Per scenario: abilities, an adversary profile, and the `CALDERA_ADVERSARIES`
  value in its `scenario.env`.

## Containment

1. The guard module runs first in every sample (host, destination and path
   checks, and the stop flag).
2. Destinations are hard-coded IPs; samples never resolve names and never run
   anything they receive over the network.
3. Destructive samples touch one generated folder only, never scored files,
   system files or home directories, and each has a reverse (the decryptor, or
   regenerating the folder).
4. `scripts/scenario-stop.sh` stops everything within seconds.
5. Source only, no binaries in the repo; installed by `apply.sh` or user data,
   gone when the range is destroyed. Nothing runs on a laptop.

## Build order

1. [x] Guard module and `scenario-stop.sh`.
2. tier-2: the smallest sample; proves the guard, the stop flag and the Caldera
   ability/profile path end to end.
3. tier-6: mostly configuration, plus the logic bomb.
4. tier-9 and tier-7.
5. tier-10 and tier-8.

## Decisions

- Answer keys live with each scenario (`ANSWERS.md`); the club does not cheat.
- Blue boxes keep internet access; containment is in the implants.
- Windows plants ship in user data, not over a new remote channel.
- Red finds credentials the way Blue does, except in tier-6, where Red plays the
  former admin and starts with his SSH key.
- The tier-7 key costs an hour of Samba points.
- First event: Easy and Medium only. Hard plants from the second event on.
