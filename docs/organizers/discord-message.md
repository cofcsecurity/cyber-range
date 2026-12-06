# Range announcement (Discord template)

Organizer-only. Run `scripts/range-discord.sh`: it prints the message below with
this build's addresses and jump box login filled in, copies it to the clipboard, and
writes `player-credentials.txt`. The VPN section is left out when the build has no VPN,
and the spectator line when the spectator overview is off. Post the message and attach:

- `player-credentials.txt`: every login IT knows about and its password (over a hundred),
  sorted by username, with no hint of which system each belongs to.
- `docs/acmee-brief.md` and `docs/acmee-staff.md`: the company brief and the HR
  staff roster.

If the VPN is on, also send each player **their own** config file from `vpn-configs/`
in a direct message (`blueN.conf` to Blue players, `redN.conf` to Red, `goldN.conf` to
Gold). Never post a config in a channel and never give one file to two people.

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

<!-- vpn -->
**VPN (optional, instead of the jump box)**
You will get your own WireGuard config file in a direct message. Do not share it.
1. Install WireGuard: <https://www.wireguard.com/install/> (Windows, macOS, Linux, phones).
2. In WireGuard, **Import tunnel from file**, pick your file, then **Activate**.
3. Check it: `ping 10.0.10.5` answers. Only range traffic goes through the tunnel.
You can then reach the boxes directly (`ssh webdev@10.0.10.10`, RDP to `10.0.10.15:3389`),
the scoreboard and the Help Desk. Step by step for every system: the VPN guide your
organizer links, or ask in this channel.
<!-- /vpn -->

**Scoreboard, Help Desk{{SPECTATOR_AND}}**
- Scoreboard: `https://{{SCORING_IP}}` (open it in a browser and accept the certificate warning).
- Help Desk, to talk to the Gold team: `http://{{SCORING_PRIVATE}}:8080`. Without the VPN, tunnel it first:
  `ssh -L 8080:{{SCORING_PRIVATE}}:8080 {{PLAYER_USER}}@{{JUMP_IP}}`, then open `http://localhost:8080`.
  Use it to send a new password for any account the scoreboard logs in with, or the
  service will show as down, and to ask Gold for help when you are locked out of a box.
<!-- spectator -->
- Spectator view: `{{SPECTATOR_URL}}`. Share it with anyone who wants to watch: a live map
  of the network, who is where, and the score. It runs 5 minutes behind, so it will not
  help you see what Red is doing right now.
<!-- /spectator -->

**Rules**
- The jump box is not a target. Do not attack the scoreboard, Help Desk,
  injects portal or spectator view.
- Do not break services you are scored on.
- Red team activity is part of the event and comes from inside the network.
