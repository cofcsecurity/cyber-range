# Range announcement (Discord template)

Organizer-only. Run `scripts/range-discord.sh`: it prints the message below with
this build's jump box IP and login filled in, copies it to the clipboard, and
writes `player-credentials.txt`. Post the message and attach two files:

- `player-credentials.txt`: every login IT knows about and its password (over a hundred),
  sorted by username, with no hint of which system each belongs to.
- `docs/acmee-brief.md` and `docs/acmee-staff.md`: the company brief and the HR
  staff roster.

The boxes are named but not numbered: players map the network themselves.

---

## Message

**ACMEE Corporation range**

You are the defenders of ACMEE Corporation, a (slightly dangerous) anvil and
rocket supplier. Everything is live and being scored. Find out what you own,
secure it, keep the services up.

Read the attached company brief first: what each system is for and what normal
looks like.

**Where to start**
Jump box: `{{JUMP_IP}}`
```
ssh {{PLAYER_USER}}@{{JUMP_IP}}
Password: {{PLAYER_PASSWORD}}
```
The jump box is your only way into the network.

**What is on the network**
Servers you are responsible for:
- DNS server (Debian)
- Web server (Ubuntu), company website and staff intranet
- Database server (CentOS), MySQL
- File server (CentOS), Samba share
- Mail server (Ubuntu), mail and webmail
- Document database (Ubuntu), MongoDB
- Windows domain controller (Active Directory)
- Windows file server
- Two Windows employee workstations

The network is `10.0.10.0/24`. The jump box has `nmap`, so map it:
```
nmap -sn -PS22,80,445,3389 10.0.10.0/24   # who is up (plain ping misses most boxes)
nmap -sV -T4 10.0.10.<host>               # what a host runs
```

**Accounts**
`player-credentials.txt` (attached) lists every login IT knows about, with its
password: over a hundred of them, all legitimate. It does not say which system
each one is for. Assume the attackers have the same list. HR's staff roster
(attached) says who works here.

**Connecting to Windows (RDP)**
Forward a port through the jump box, then point an RDP client at it:
```
ssh -L 50000:10.0.10.<host>:3389 {{PLAYER_USER}}@{{JUMP_IP}}
RDP client: localhost:50000
```
You will need a valid login for that machine (local or domain).

**Scoring and help**
Scoreboard: `https://{{SCORING_IP}}`
Help Desk (talk to the Gold team): `http://{{SCORING_PRIVATE}}:8080`, use it to send
a new password for any account the scoreboard logs in with, or the service will
show as down.

**Rules**
- The jump box is not a target. Do not attack the scoreboard, Help Desk or
  injects portal.
- Do not break services you are scored on.
- Red team activity is part of the event and comes from inside the network.
