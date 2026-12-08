# cyber-range


Several Blue teams on separate networks: see [docs/multi-team.md](docs/multi-team.md) (up to 6 Blue teams by an intentional safety net; how to raise it is there).
Box brokenness (off, light, medium, heavy: ordinary admin snags on every Blue Linux box): see [docs/box-brokenness.md](docs/box-brokenness.md).
The Range is an infrastructure-as-code AWS environment for running cyber defense exercises: Blue, Red and White teams, a scoring engine, injects and a spectator view. It has been tested live with small teams; larger events and Windows-heavy builds are not yet proven (see [docs/scale-plan.md](docs/scale-plan.md)).

It is intended to be used for infosec training purposes including red/blue team simulations, incidence response training, etc.

Additionally, the range is meant to be ephemeral(ish) and destructible such that it can be spun up and down easily and state is reset upon initialization.

## Start here

**To build the range, run an event and tear it down, follow
[docs/run-the-range.md](docs/run-the-range.md) step by step.** In short:

```bash
scripts/range-up.sh --preset event    # build (about 30 minutes)
scripts/range-discord.sh              # announcement + acmee-credentials.txt
scripts/range-down.sh                 # always tear down; must end with "No leaks found."
```

### Where everything is on a running range

The build prints these addresses at the end (and copies them to the clipboard);
`terraform output` shows them again.

| What | Who uses it | How to open it |
|---|---|---|
| Jump box | players without the VPN | `ssh blue<i>@<jump box IP>` (Blue, one login per player: `t<k>blue<i>` on team k) or `ssh redplayer@<jump box IP>` (Red); passwords from `scripts/range-discord.sh` |
| VPN | players and Gold | WireGuard config from `vpn-configs/` (`blueN`, `redN`, `goldN`), one per person; setup for every system in [docs/vpn.md](docs/vpn.md) |
| Scoreboard | everyone | `https://<scoring box IP>` in a browser (self-signed certificate) |
| Help desk | Blue and Gold | `http://10.0.20.10:8080` over the VPN, or `ssh -L 8080:10.0.20.10:8080 player@<jump box IP>` then `http://localhost:8080` |
| Spectator view | anyone watching | `https://<scoring box IP>:8090`, public, no login, 5 minutes behind ([docs/spectator.md](docs/spectator.md)) |
| Caldera | organizers | `scripts/range-ssh.sh caldera -L 8888:localhost:8888`, then `http://localhost:8888` |

Do not run `terraform apply` or `terraform destroy` by hand: the scripts also
provision the boxes, deploy scoring, export the results and check for leftover
resources.

## macOS Shortcuts (optional)

`scripts/range-up.sh` and `scripts/range-down.sh` do the whole build and teardown in
one command each, with logging, a jumpbox IP lookup, and a guard that refuses
to run against the wrong AWS account. You can wire each one up to a macOS
Shortcut so the range can be built/destroyed with a click.

### 1. Configure your AWS CLI profile

Set up an AWS CLI profile for the range's AWS account (currently
`126301120351`):

```
aws configure --profile <your-profile-name>
```

Verify it resolves to the right account:

```
AWS_PROFILE=<your-profile-name> aws sts get-caller-identity
```

### 2. Point the scripts at your profile

The scripts require `AWS_PROFILE` to be set - they will refuse to run
otherwise, and they abort if the resolved account doesn't match
`126301120351`. You can set it in your shell profile, export it directly
in each Shortcut, or create an untracked `scripts/range.env` (the scripts
source it automatically). The SSH key is `~/Documents/range.pem`.

### 3. Create the Shortcuts

In the Shortcuts app:

1. **File → New Shortcut**, name it e.g. "Build Cyber Range".
2. Add a **Run Shell Script** action.
   - Shell: `/bin/zsh`
   - Script: `AWS_PROFILE=<your-profile-name> /path/to/cyber-range/scripts/range-up.sh`
3. Repeat for "Destroy Cyber Range", pointing at `scripts/range-down.sh`.
4. For the destroy shortcut, add a **Show Alert** action *before* the Run
   Shell Script action, with "Show Cancel Button" enabled. This makes it
   confirm before tearing anything down - canceling stops the shortcut
   before the script runs.

Once created, either shortcut can be run from Spotlight, the menu bar, or by
voice ("Hey Siri, Build Cyber Range").

### What the scripts do

- **range-up.sh**: asks what to build (or reuses the last choice), runs
  `terraform init`, `plan` and `apply`, provisions the Linux boxes over SSH
  (`scripts/provision-range.sh`), fetches VPN configs if the VPN is on, deploys
  the scoring box (`scoring/deploy.sh`), then copies a summary with the logins
  to the clipboard. The Windows boxes set themselves up from EC2 user data.
- **range-down.sh**: exports the inject board and scoreboard, runs
  `terraform destroy`, then `scripts/check-leaks.sh --expect-down` to catch
  anything still billing.

Both log full output to `~/Library/Logs/cyber-range/` and post a start and a
completion notification, so a run in progress doesn't look stalled.

**Following a build.** In a terminal, `range-up.sh` shows a progress view (percent, the
current step, time left from earlier builds); `q` leaves it and the build carries on, and
so does closing the window. The browser selector opens the same view as a page when you
press Build. Any time, from any terminal: `scripts/range-status.sh` (one look) or
`scripts/range-status.sh --watch`. A failed Terraform apply now stops the build, shows the
error and sends a "FAILED" notification instead of going on to configure a half-built range.

## Choosing what to build

Pick a setup (the network), a scenario (what is planted on it) and options
(VPN, Caldera, scheduled attacks, Security Onion, grace period). Details and
how to add your own: [docs/selector.md](docs/selector.md). Every option and
setting in one table: [docs/options.md](docs/options.md). Which doc to read
for what: [docs/README.md](docs/README.md).

| Shortcut script | What it does |
|---|---|
| `scripts/range-up-pick.sh` | macOS dialogs: setup, scenario, then the options list |
| `scripts/range-up-tui.sh` | opens Terminal and runs the numbered-toggle menu (`--pick`) |
| `scripts/range-up-last.sh` | rebuild with the previous choice, no questions |
| `scripts/range-status.sh` | where the build is: percent, step, time left (`--watch` follows it) |
| `scripts/range-up-ssh.sh` | quick practice: SSH only (no VPN) |
| `scripts/range-up-vpn.sh` | VPN on |

From a terminal: `scripts/range-up.sh --pick` (numbered toggles),
`--grace 30` for a 30 minute grace period before scheduled attacks,
`--preset full-training`, or `scripts/range-select.sh --list`.

## Spectator overview

A public, read-only picture of the range for people watching, at
`https://<scoring box>:8090` with no login and no tunnel (the build prints the address).
It is a Packet Tracer style map built from the setup's box list. It shows every box and
its services, Blue, Red and Gold presence (who is signed in where, with range addresses),
the scoreboard, box health and live traffic, and a snapshot of what the website and
webmail look like. A box that goes down turns to static, and a stock-ticker tape runs
along the bottom with each new event popping in as it happens. The picture runs five
minutes behind the range, so neither team can use it to watch the other. It is out of
scope for Red and Blue. Details: [docs/spectator.md](docs/spectator.md).

![Spectator overview](docs/screenshots/overview-map.png)

![A box whose site is down shows static](docs/screenshots/overview-web.png)

![Webmail as spectators see it](docs/screenshots/overview-mail.png)

### Several Blue teams

With `BLUE_TEAMS` set (selector: "Blue teams") the range builds one network per team, for example `4:mini,4:mini` to split eight
people into two teams of four. Each team gets its own subnet, VPN configs, logins, score and handout, and the overview draws one
zone per team with its players, network size and difficulty. See [docs/multi-team.md](docs/multi-team.md).

![The selector with two Blue teams](docs/screenshots/selector-teams.png)

![Spectator overview with two Blue teams, served over HTTPS](docs/screenshots/overview-teams.png)

The Blue team count is capped at 6 by default, an intentional safety net (cost, quota, address plan) kept in one file, `blue-teams-max.env`;
[docs/multi-team.md](docs/multi-team.md#the-team-cap) says why and how to raise it. The spectator page has no limit of its own: past 8 teams
the map draws one tile per team, the header shows the leader, and the board lists the top scores and the teams that need a look. Shown here
with dummy data (`scripts/spectator-dummy-state.py`):

![Spectator overview, 50 Blue teams](docs/screenshots/spectator-50-teams.png)

![Spectator overview, 150 Blue teams, whole page](docs/screenshots/spectator-150-teams-full-page.png)

### Red team size

`KALI_COUNT` sets how many Kali boxes Red gets (1 by default, up to the `MAX_KALI` cap), `KALI_TYPE` their size. Each Kali is its own tile on the spectator map, a red player's login names the box it lives on, and the cost line in the builder moves with the count. Shown with dummy data and fake addresses; details in [docs/red-kali.md](docs/red-kali.md).

![Spectator overview, 1 Kali box](docs/screenshots/red-size-spectator-1-kali.png)

![Spectator overview, 4 Kali boxes](docs/screenshots/red-size-spectator-4-kali.png)

![Spectator overview, 6 Kali boxes](docs/screenshots/red-size-spectator-6-kali.png)

![The builder with 1 Kali box: estimated cost $1.69](docs/screenshots/red-size-builder-1-kali.png)

![The builder with 6 Kali boxes: estimated cost $2.92](docs/screenshots/red-size-builder-6-kali.png)

### Box brokenness

`BOX_BROKENNESS` (off, light, medium, heavy) gives every Blue Linux box a few ordinary admin snags at the end of the build, scaled to the team's
boxes per player, so Blue has to look around before it patches. Nothing is fixed or hinted in advance, and every snag can be fixed by a Blue admin
login. The list is an organizer answer key. See [docs/box-brokenness.md](docs/box-brokenness.md).

### Coach view

An optional, login-gated view per Blue team (one login per team, loopback only, reached through an SSH tunnel). It shows that
team's shell sessions and site pictures, delayed like the public page and read-only. Any box tile expands to full size. See
[docs/coach-view.md](docs/coach-view.md). Optional interactive coaching lets a coach watch or take over a player's shared terminal (a banner, a notice to the player and an audit log), and open the web and mail sites through the coach login.

![Coach view for Blue team 2](docs/screenshots/coach-team2.png)

![A box expanded to full size, with its Back button](docs/screenshots/coach-expanded.png)

![Interactive coaching: red banner, a live terminal taken over](docs/screenshots/coach-interactive.png)

![The taken-over terminal expanded to full size](docs/screenshots/coach-interactive-expanded.png)

## Reaching the boxes

Without the VPN, every box is reached through the bastion:

```
scripts/range-ssh.sh                             # list boxes
scripts/range-ssh.sh web                         # shell on a box
scripts/range-ssh.sh web -L 8080:10.0.10.10:80   # web service at http://localhost:8080
```

With the VPN (`scripts/range-up.sh --vpn`), import your own config from
`vpn-configs/` (`blueN.conf` for Blue, `redN.conf` for Red, `goldN.conf` for Gold; late arrivals: `scripts/range-vpn-add.sh --team K --count N` (Blue) or `--role red --count N` (Red), spares in `handout/vpn-spares/`, see [docs/vpn.md](docs/vpn.md)) into the
WireGuard app (<https://www.wireguard.com/install/>). Each role reaches only its part of the
range. The tunnel carries the range VPC
(`10.0.0.0/16`) only, with DNS at `10.0.10.5` for `range.internal` names such as
`web.range.internal`. Turn it on or off on a running range with
`ENABLE_VPN=1 scripts/provision-range.sh vpn && scripts/vpn-configs.sh` (or
`ENABLE_VPN=0 scripts/provision-range.sh vpn`). Teammate guide:
[docs/vpn.md](docs/vpn.md).

`VPN_SPARES` (default 2, up to 10) pre-generates spare configs per team at build time. Someone arriving late gets one from the organizer, or you
add more live with `scripts/range-vpn-add.sh --team K --count N`, which prints a QR code per config (the same code is saved as a PNG in
`handout/vpn-late/team-K/`, for the WireGuard phone app to scan). It fails clearly if the team's pool is full. Delivery is by direct message
or the QR, from the laptop that built the range.

## Caldera, help desk and webmail

- **Caldera** (`caldera.tf`, `provision/caldera*.sh`): a MITRE Caldera server at
  `10.0.30.20:8888` on the red subnet. Sandcat agents run as an unprivileged
  user on web, mail and mongo, under ordinary-looking names (listed in
  `docs/organizers/answer-keys.md`). A systemd timer runs a stock
  adversary on a timer (see `docs/organizers/red-cadence.md`),
  starting after the grace period; settings are in
  `provision/range.env`. Control it with
  `scripts/caldera-attack.sh creds|list|run <name>|next|pause|resume|status`.
  UI without the VPN: `scripts/range-ssh.sh caldera -L 8888:localhost:8888`.
- **Help desk** (`scoring/helpdesk/`, `http://10.0.20.10:8080/`, white subnet):
  Blue files a ticket when they change a password the scoring engine uses, and
  the new password is applied to the scoring DB right away (`HD_AUTO_APPLY=0` in
  `/etc/helpdesk.env` makes Gold approve each one). Not scored.
- **Webmail**: Roundcube at `http://10.0.10.40/roundcube/`, scored as
  `range-webmail`.

## Scoring

ScoringEngine runs on the scoring box (`scoring.tf`, white subnet, public EIP,
`https://<scoring EIP>`). One Blue team owns 12 checks: DNS, web, webmail,
MySQL, Samba, SMTP, IMAP, the Windows file server, AD, both workstations and
Mongo. Most are functional (the web page must come from the database, the share
must hold the right file); AD, Mongo and the Windows boxes are TCP checks.
Runbook: [scoring/README.md](scoring/README.md).

| Script | What it does |
|---|---|
| `scripts/baseline-probe.sh` | Read-only snapshot of every box: service ports, name resolution through `10.0.10.5`, optional firewall posture. Run it on the bastion or the scoring box. |
| `scripts/check-connectivity.sh` | Read-only check of the intended paths between boxes. Exits 1 if any fails. Run it after changing user data, images or security groups. |
| `scripts/check-leaks.sh` | Read-only check for billable leftovers (volumes, addresses, NAT gateways, old instances). |
| `scripts/gold-revive.sh` | Gold's manual lifeline: new password and lockout removed on any box (Linux or Windows) over SSM, even when SSH is dead. `scripts/gold-revive.sh web`, or `ws1 Administrator`. |

## Security Onion (on-prem)

Security Onion runs on our own hardware and is provided at competition time.
The range can set up the clients (the blue Linux boxes), leave them for Blue to
set up, or skip Security Onion entirely (a menu choice), plus an optional
site-to-site link (`onprem.tf`) that only exists when `onprem_public_ip` is set. Plan and runbook:
[docs/security-onion.md](docs/security-onion.md).

## Handing the range to players

Run `scripts/range-discord.sh`. It prints the announcement
(`docs/organizers/discord-message.md`) with the jump box address and login filled
in, copies it to the clipboard, and writes `acmee-credentials.txt`: every company
login and password, over a hundred, sorted by username, with no hint of which box
each is for. Post the message and attach `acmee-credentials.txt`,
[docs/acmee-brief.md](docs/acmee-brief.md) and
[docs/acmee-staff.md](docs/acmee-staff.md). The message tells players how to reach the
jump box, the scoreboard, the help desk and (when on) the VPN and the spectator view.
With the VPN on, send each player their own `vpn-configs/` file in a direct message.

With several Blue teams `scripts/range-handout.sh` writes one folder per team (`handout/team-<k>/`: message, credentials, VPN configs
and a Blue packet that states the team's network size and difficulty). The packet's connection section for team 2, with the
password hidden and example addresses:

![Blue packet, team 2](docs/screenshots/blue-packet-team2.png)

The packet is themed per setup (company name, colors, optional logo): [docs/blue-packet.md](docs/blue-packet.md). A finished sample is in [docs/examples/](docs/examples/blue-team-packet-example.pdf).

The cover, the company letter and a rules page (from the sample, `docs/examples/blue-team-packet-example.pdf`, 14 pages; a no-logo version is beside it):

![Packet cover](docs/screenshots/blue-packet-cover.png) ![Packet letter](docs/screenshots/blue-packet-letter.png) ![Packet rules](docs/screenshots/blue-packet-rules.png)

## Known limits and what is unverified

- **Not tested on a live range:** the VPN spare configs and `scripts/range-vpn-add.sh` (unit tests with a fake `wg` only: no peer was added to a
  running range, connected, or checked for isolation), more than 2 Blue teams, the Windows coach view and shadowing, the Windows ACL changes and
  the domain controller skip, the coach websocket Origin check (a source-level test only), the **coach VPN role** (ssh to the scoring box only; never run against a live bastion), the on-demand per-account coach logs (`/opt/whiteteam/mklog`) and the player-created-file case, the Windows pictures now kept in each player's profile, and team isolation after these changes. A live check of these needs AWS access and `wg`, which were not available.
- **The team cap** (6) is a safety net, not a measured limit; the address plan allows 10. See [docs/multi-team.md](docs/multi-team.md#the-team-cap).
- **Many-team spectator view** was checked with dummy data in headless Chrome, not against a live range.
- Box brokenness light and medium were tested in containers; heavy and the live Windows boxes were not.

## Organizer docs

[docs/organizers/](docs/organizers/) holds the account map, the web
vulnerability tiers, the scenario ideas and plans, the answer keys, the incident
report template graders score against, and the announcement template. Injects
and their schedule: [scoring/injects/README.md](scoring/injects/README.md). What runs on the blue network: [docs/bluenet-services.md](docs/bluenet-services.md).
Network layout and build flow: [docs/architecture.md](docs/architecture.md).
Flowcharts for the shortcuts, VPN, Security Onion, Caldera and the help desk:
[docs/setup-guides.md](docs/setup-guides.md). Every tool on the range, what it
is and how professionals use it: [docs/tools.md](docs/tools.md).

## Screenshots

From a live build. Every service starts green.

| Service | Screenshot |
|---|---|
| Spectator overview (map) | ![Overview](docs/screenshots/overview-map.png) |
| Scoreboard (12 checks) | ![Scoreboard](docs/screenshots/scoreboard-services.png) |
| ACMEE company site | ![Site](docs/screenshots/acmee-home.png) |
| ACMEE product catalog | ![Products](docs/screenshots/acmee-products.png) |
| ACMEE product page | ![Product](docs/screenshots/acmee-product.png) |
| ACMEE customer reviews | ![Reviews](docs/screenshots/acmee-feedback.png) |
| ACMEE support and returns FAQ | ![Support](docs/screenshots/acmee-support.png) |
| ACMEE support case lookup | ![Case](docs/screenshots/acmee-case.png) |
| ACMEE staff intranet | ![Intranet](docs/screenshots/acmee-intranet.png) |
| ACMEE company news | ![News](docs/screenshots/acmee-news.png) |
| Build selector, browser (`range-up.sh --select`) | ![Browser selector](docs/screenshots/startup-gui.png) |
| Build selector, terminal (`range-up.sh --pick`) | ![Terminal selector](docs/screenshots/startup-tui.png) |
| Help Desk home | ![Help Desk](docs/screenshots/helpdesk-home.png) |
| Help Desk: Blue files a ticket | ![New ticket](docs/screenshots/helpdesk-new.png) |
| Help Desk: Blue's ticket list | ![Tickets](docs/screenshots/helpdesk-tickets.png) |
| Help Desk: ticket applied to scoring automatically | ![Ticket](docs/screenshots/helpdesk-ticket.png) |
| Help Desk: Gold admin | ![Admin](docs/screenshots/helpdesk-admin.png) |
| Webmail login | ![Webmail login](docs/screenshots/webmail-login.png) |
| Webmail inbox | ![Inbox](docs/screenshots/webmail-inbox.png) |
| Injects portal | ![Injects](docs/screenshots/scoreboard-injects.png) |
| Caldera | ![Caldera](docs/screenshots/caldera-home.png) |
| Caldera agents | ![Agents](docs/screenshots/caldera-agents.png) |
| DNS | ![DNS](docs/screenshots/service-dns.png) |
| MySQL | ![MySQL](docs/screenshots/service-mysql.png) |
| Samba | ![Samba](docs/screenshots/service-samba.png) |
| MongoDB | ![Mongo](docs/screenshots/service-mongo.png) |
| Windows servers and AD | ![Windows](docs/screenshots/service-windows.png) |
| Bastion | ![Bastion](docs/screenshots/service-bastion.png) |

DNS, MySQL, Samba, Mongo, Windows and the bastion have no web page, so those
images are the output of commands run against the live boxes.

### Live testing

Start `scripts/range-watchdog.sh` (under `nohup caffeinate -s`) before any live build: it destroys the range and leak-checks it if the test is not finished in time. See [docs/scale-plan.md](docs/scale-plan.md#live-testing-safety-the-watchdog).
