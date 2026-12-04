# Range announcement (Discord template)

Organizer-only. Fill in the jump box IP and paste the message below. Run
`scripts/range-discord.sh` to print it with the IP and the foothold login
already filled in from the current build (it also copies it to the clipboard).

The message gives players one IP, one jump box login and a foothold on one
server. The other boxes are named but not numbered: players map the network
themselves with nmap. Every box has its own local accounts, Windows has local
and Active Directory accounts, and nothing is shared between boxes. The full
account table is `setups/acme/users.csv`; do not post it. Attach the company
brief, [../acmee-brief.md](../acmee-brief.md), to the message: it is the staff
roster and system list a new IT team would get.

---

## Message

**ACMEE Corporation range**

You are the defenders of ACMEE Corporation, a (slightly dangerous) anvil and
rocket supplier. Everything is live and being scored. Find out what you own,
secure it, keep the services up.

Read the attached company brief first: who works here, what each system is
for, and what normal looks like.

**Where to start**
Jump box: `{{JUMP_IP}}`
```
ssh {{PLAYER_USER}}@{{JUMP_IP}}
Password: {{PLAYER_PASSWORD}}
```
The jump box is your only way into the network. Nothing else is handed out.

**Your foothold**
You have one account on one server:
```
user: {{FOOTHOLD_USER}}
password: {{FOOTHOLD_PASSWORD}}
```
From the jump box, find the web server's address and `ssh` to it with that login.
Everything else you have to find yourselves.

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
Each machine has its own local accounts, and the Windows machines also have
Active Directory users. Nothing is shared between boxes. Finding credentials is
part of the job. Change the weak ones.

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
