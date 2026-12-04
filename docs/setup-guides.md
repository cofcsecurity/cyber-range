# Setup guides

Scoreboard after a build, for reference:

![Scoreboard](screenshots/scoreboard-services.png)

Everything here is optional unless noted. Passwords for the demo range are in
`provision/range.env`. Box logins are per box and organizer-only; see
[organizers/accounts.md](organizers/accounts.md).

## 1. Build shortcuts (macOS)

```mermaid
flowchart TD
  a["aws configure --profile NAME"] --> b["echo 'AWS_PROFILE=NAME' > scripts/range.env"]
  b --> c["Key at ~/Documents/range.pem"]
  c --> d{"Need the VPN?"}
  d -- "no: quick practice" --> e["Shortcut 'Range SSH'<br/>Run Shell Script (zsh):<br/>scripts/range-up-ssh.sh"]
  d -- "yes" --> f["Shortcut 'Range VPN'<br/>Run Shell Script (zsh):<br/>scripts/range-up-vpn.sh"]
  e --> g["Tear down: 'Destroy Cyber Range'<br/>scripts/range-down.sh<br/>(add a Show Alert confirm step first)"]
  f --> g
  e --> h["On finish: summary + logins on the clipboard"]
  f --> h
```

Steps: Shortcuts > New Shortcut > **Run Shell Script** (shell `/bin/zsh`) with the
absolute path to the script. Build takes 20+ minutes; a notification appears when done.

## 2. VPN (optional)

```mermaid
flowchart TD
  s{"Build mode"} -- "range-up-vpn.sh / --vpn" --> p["provision/vpn.sh on bastion<br/>WireGuard, 10 clients"]
  p --> f["vpn-configs.sh fetches<br/>vpn-configs/client1..10.conf"]
  f --> h["Give one file per teammate"]
  h --> i["WireGuard app > Import tunnel > Activate"]
  i --> j["Browse web.range.internal, ssh, nmap 10.0.0.0/16<br/>DNS 10.0.10.5"]
  s -- "range-up-ssh.sh / --no-vpn" --> k["No WireGuard, no configs"]
  k --> l["scripts/range-ssh.sh BOX [-L local:remote]"]
  t["Toggle later"] --> t1["ENABLE_VPN=1 scripts/provision-range.sh vpn<br/>then scripts/vpn-configs.sh"]
  t --> t2["ENABLE_VPN=0 scripts/provision-range.sh vpn"]
```

## 3. Security Onion (on-prem)

Full plan: [security-onion.md](security-onion.md).

```mermaid
flowchart TD
  a["Agree on-prem subnet + public IP of your IPsec device"] --> b["terraform.tfvars:<br/>onprem_public_ip, onprem_cidrs"]
  b --> c["terraform apply (onprem.tf)<br/>VGW + CGW + VPN + route propagation"]
  c --> d["Download device config from VPC console<br/>apply on your router, bring tunnel up"]
  d --> e["On the grid: so-firewall includehost<br/>elastic_agent_endpoint 10.0.0.0/16, apply"]
  e --> f["scripts/range.env:<br/>SO_MANAGER_IP, SO_MODE, SO_AGENT_URL"]
  f --> g["scripts/provision-range.sh so"]
  g --> h["scripts/check-so.sh"]
  h --> i["Confirm hosts appear in SOC;<br/>install Windows agents via RDP"]
```

## 4. Caldera (automated red attacks)

![Caldera agents](screenshots/caldera-agents.png)

```mermaid
flowchart TD
  a["Built automatically at 10.0.30.20<br/>(caldera.tf + provision/caldera.sh)"] --> b["Agents on web, mail, mongo<br/>as user splunk, group prod"]
  b --> c["Timer launches an operation<br/>every CALDERA_ATTACK_INTERVAL_MIN"]
  a --> d["scripts/caldera-attack.sh creds"]
  d --> e["scripts/range-ssh.sh caldera -L 8888:localhost:8888<br/>open http://localhost:8888"]
  c --> f["list | run NAME | next | pause | resume | status"]
  f --> g["Watch results in the Caldera UI and in Security Onion"]
```

## 5. Help desk portal

![Help desk ticket](screenshots/helpdesk-ticket.png)

The Help Desk runs on the scoring box (white subnet, `http://10.0.20.10:8080/`).
Blue only talks to the Gold team here, and Gold's side is automated. When Blue
changes a password that the scoring engine logs in with, they file a ticket
with the new password and it is written into the scoring DB as soon as they
submit. Questions and service issues get an automatic reply. Gold can still read
the queue and step in; set `HD_AUTO_APPLY=0` in `/etc/helpdesk.env` to make Gold
approve each credential change.

```mermaid
sequenceDiagram
  participant B as Blue team
  participant H as Help Desk (:8080)
  participant G as Gold team (optional)
  participant S as ScoringEngine DB
  B->>B: change the password on the box (e.g. range_user in MySQL)
  B->>H: ticket: Scoring credential update (service, account, new password)
  H->>S: sudo helpdesk-apply (fixed script in scoring-web), update the account (automatic)
  H-->>B: ticket moves to "applied", password is wiped from the ticket
  S->>S: next round logs in with the new password
  G-->>H: can read the queue and reset team logins
```

Logins: `blueteam` and `goldteam`; passwords are the
`helpdesk-blue` and `helpdesk-gold` lines in `/opt/scoring/credentials.txt` on the scoring
box. Gold can also reset the team logins from the Admin page.

![Help desk new ticket](screenshots/helpdesk-new.png)

If Blue changes a scored password and does not file a ticket, that service goes
red until someone does.

## 6. Picking what to build

Setup, scenario and options are chosen before the build; see [selector.md](selector.md).
