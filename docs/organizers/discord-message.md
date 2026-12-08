# Range announcement (Discord template)

Organizer-only. Run `scripts/range-discord.sh`: it prints the message below with
this build's addresses filled in, copies it to the clipboard, and
writes `acmee-credentials.txt` and `blue-bastion-credentials.txt`. The VPN section is left out when the build has no VPN,
and the spectator line when the spectator overview is off. Post the message and attach:

- `blue-bastion-credentials.txt`: NOT attached to the post. It lists one jump box login per Blue player
  (`blue1` ... on team 1, `t<k>blue1` ... on team k) with its own password. Send each player only their own line
  by direct message, with their VPN config; the posted message names no login and no password.
- `acmee-credentials.txt`: every login IT knows about and its password (over a hundred),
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
rocket supplier. Everything is live. Find out what you own,
secure it, keep the services up.

Read the attached company brief first: what each system is for and what normal
looks like.

**Where to start**
Jump box: `{{JUMP_IP}}`
```
ssh <your login>@{{JUMP_IP}}
Password: <your password>
```
Your own jump box login and password come to you by direct message, one login per player: do not share yours, and do not use a teammate's.
It is deliberately minimal: no scanning tools, no sudo for players, and it reaches only your own team's network.

**What is on the network**
Servers you are responsible for:
- DNS server (Debian)
- Web server (Ubuntu), company website and staff intranet
- Database server (CentOS), MySQL
<!-- samba -->
- File server (CentOS), Samba share
<!-- /samba -->
- Mail server (Ubuntu), mail and webmail
- Document database (Ubuntu), MongoDB
<!-- dc -->
- Windows domain controller (Active Directory)
<!-- /dc -->
<!-- fs -->
- Windows file server
<!-- /fs -->
<!-- ws1 -->
- {{WS_WORD}} Windows employee workstation{{WS_S}}
<!-- /ws1 -->

The network is `10.0.10.0/24`. Log in to the jump box (bring the VPN up first if you have one), then connect to the first box in the network, `10.0.10.5`.

**Accounts**
`acmee-credentials.txt` (attached) lists every login IT knows about, with its
password: over a hundred of them, all legitimate. It does not say which system
each one is for. Assume the attackers have the same list. HR's staff roster
(attached) says who works here.

<!-- rdp -->
**Connecting to Windows (RDP)**
Forward a port through the jump box, then point an RDP client at it:
```
ssh -L 50000:10.0.10.<host>:3389 <your login>@{{JUMP_IP}}
RDP client: localhost:50000
```
You will need a valid login for that machine (local or domain).
<!-- /rdp -->

<!-- vpn -->
**VPN (optional)**
You will get your own WireGuard config file in a direct message. Do not share it.
1. Install WireGuard: <https://www.wireguard.com/install/> (Windows, macOS, Linux, phones).
2. In WireGuard, **Import tunnel from file**, pick your file, then **Activate**.
3. Check it: `ping 10.0.10.5` answers. Only range traffic goes through the tunnel.
You can then reach the boxes directly (`ssh webdev@10.0.10.10`{{RDP_VPN}}),
the scoreboard and the Help Desk. Step by step for every system: the VPN guide your
White Team links, or ask in this channel.
<!-- /vpn -->

**Scoreboard, Help Desk{{SPECTATOR_AND}}**
- Scoreboard: `https://{{SCORING_IP}}` (open it in a browser and accept the certificate warning).
- Help Desk, to talk to the Gold team: `http://{{SCORING_PRIVATE}}:8080`. Without the VPN, tunnel it first:
  `ssh -L 8080:{{SCORING_PRIVATE}}:8080 <your login>@{{JUMP_IP}}`, then open `http://localhost:8080`.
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
- Red Team activity is part of the event. It may come at any time, and a quiet stretch means nothing.
- Your command-line sessions on the Linux boxes may be watched by the White Team: a `[WHITE TEAM]` line in
  the status bar says so. The `gold` login and the files under `/opt/whiteteam` are theirs. Leave them alone.
