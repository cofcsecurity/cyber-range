# Spectator overview


Coaches get a per-team, login-gated copy of this view; see [coach-view.md](coach-view.md). The public page can also be switched to live (not delayed) in the selector; it warns, because Red and Blue players can open it.
A public, read-only picture of the range for people watching: organizers, a gallery
at an event, a projector in the corner. It needs no login and no tunnel, the same as
the scoreboard. Players are not given the address and have nothing to gain from it (see
"Fair play" below).

![Overview](screenshots/overview-map.png)

## Opening it

The build prints the address (`Spectator overview: https://<scoring box>:8090`), and
`terraform output spectator_url` gives it at any time. Open it in any browser. It also
works on a phone, where the board moves under the map.

To keep it to a venue, set `SPECTATOR_CIDRS` (space separated, for example
`SPECTATOR_CIDRS="203.0.113.0/24"`) in `scripts/range.env` or the environment before
`range-up.sh`. It sets the `spectator_cidrs` Terraform variable. The default is anyone
outside the range.

It is the **Spectator overview** option (`ENABLE_SPECTATOR`, on by default; it needs the
scoring box).

## What it shows

- **The map**: a Packet Tracer style topology of the edge (jump box and VPN), the white
  team's scoring box, Red's network and Blue's network, with a router and a switch per
  subnet. Each box is a device card with its address and its services, ticked or crossed
  out as well as coloured. A service is crossed out when its port is closed **or** the
  scoring engine's check of it fails, and it carries the scored check's name everywhere.
- **What to notice**: a tab above a card says what is wrong with it: **Red inside** (a Red
  account is signed in on a Blue box, red outline), **web failing** (the box answers but a
  scored service does not, amber outline) or **Down 3 minutes**. The header counts the Blue
  boxes with Red inside, and a "Reading the map" key sits under the board.
- **Static**: a box that is down turns to TV static with **NO SIGNAL**. Its site
  snapshot, if it has one, goes to static too while the site is down. Its detail says how
  long it has been down.
- **Presence**: header counts of who is on for Blue, Red and Gold, and a disc on each box
  with the number of people on it per team. The board on the right lists everyone by team
  with the box they are on and where they came from. "Where from" is a range address: `VPN blue3`
  (10.200.0.4) for a VPN player, `via jump box` for an SSH player. A player's own home or
  venue address is never shown.
- **Traffic**: animated lines between boxes that are talking to each other. Red with long dashes when
  it is Red's (Red's network is one end, or a player came through the jump box onto a box Red is on), blue
  with short dashes for a Blue player's own connection, grey dots for boxes talking to each other and the
  scoring checks.
- **Services under a card**: as many as fit the card's width, failing ones first; the rest are counted in a
  `+2` chip, and the box's detail lists them all.
- **Box detail**: click a box (or open `/#web`) for its services, who is on it, its health
  (load, memory, uptime, network in and out, failed services), what it is talking to, and
  for the web and mail boxes a **still picture of the real page**: a PNG, nothing to click. Escape or
  the browser's Back button returns to the board. When a box has no picture, its detail says why (the
  page did not answer, the organizers do not show it, or the scoring box has no renderer).

  ![A box's picture](screenshots/overview-picture.png)
- **The ticker**: a stock-market style tape along the bottom. Each scored service runs past
  like a quote (`WEB DOWN`, `DNS UP`), then the score and recent events. The newest event
  pops into the **Latest** slot on the left as it happens: a box or service going down or
  coming back, Red getting inside a Blue box, someone signing in or leaving, every fifth
  round. With reduced motion set, the tape stands still.
- **The story**, worded by `scoring/overview/story.py` from the shared feed (as late as the map, with the
  never-show list applied):
  - **Red Activity**: the newest six things, in plain words: "Red got a foothold on Web server", "Mail smtp
    stopped answering", "Web server is back after 10 min".
  - **Highlights**: first foothold, longest outage (marked "and counting" while it lasts), fastest recovery,
    and the most boxes Red held at once.
  - **A caption under the map**: one sentence for people who do not know the scenario. It explains the
    latest thing from the last ten minutes, or else sums up ("Blue is keeping 13 of 14 scored services up").
  - **Pause**: when the organizers pause the scoring engine, a banner says so and since when. The header
    clock stops at that time and the tape stands still.

  ![The story](screenshots/overview-story.png)
  ![Paused](screenshots/overview-paused.png)
- **Replay, score over time and moment links**: **Replay the last 2 hours** under the map steps back
  through the event, rebuilt in the browser from the shared feed's one-line samples: which boxes were up,
  which services failed, how many people per team were on each box, the score and the round. Names of
  people, traffic, pictures and connections are not replayed. The slider moves in 10-second steps;
  **Play** runs it forward, **Copy link** gives a link to that moment (`/#t=<time>`) and **Back to live**
  returns. A replay never goes past the delayed picture. **Score over time** on the board charts the score
  and the share of scored services up, with a triangle for each foothold and a square for each box going
  down; a click on the chart replays that moment. Screen readers get the chart as one sentence.

  ![Replay](screenshots/overview-replay.png)
- **Explain**: a switch next to Motion for people new to cyber defense competitions. When it is on, the
  board opens with "What you are looking at": a few sentences that use the numbers on screen. "Reading the
  map" moves up under it, and each step in "Red Activity" gets a line on why it matters ("Blue misses the
  points for it every round until it answers again"). The browser remembers the choice. A link to
  `/?explain` opens the page with it on for that visit, for a QR code at the venue, for example.

  ![Explain on](screenshots/overview-explain.png)
- **Projector mode**: `/?projector`, or **Projector mode** at the bottom of the board, which also asks for
  full screen. It is for a wall screen. The board shows the story in large type: what Red did, the
  highlights, the score chart and the scored services. It leaves out the people lists, the traffic, the
  replay controls and the box detail, and clicking a box does nothing. The pointer and a **Leave projector
  mode** button appear when the mouse moves or a key is pressed, and Escape leaves. It polls no more often
  than the normal page. `/?projector&explain` adds the explanation after the story.

  ![Projector mode](screenshots/overview-projector.png)
- **Event summary**: **Save a summary** on the board opens `/summary`, one page with the headline numbers,
  highlights, the score chart and up to the last 40 steps, each with why it matters. **Save as PDF** prints it
  (the buttons are left out). **Save as image** draws it in the browser and downloads a PNG. Both are as late
  as the map and use the same scrubbed APIs, so they never show more than the overview does.

  ![Event summary](screenshots/overview-summary.png)
- **Header**: the round, Blue's score, scored services up, boxes up, Blue boxes with Red
  inside, who is on, the delay badge (`5:00 behind`, or `Live, for testing` with no delay),
  and a warning when box health is more than a few minutes old. If the page loses the
  server, the map greys out and says the picture is out of date.
- **Motion**: a switch at the top right. Off stops every animation (the dashes, the static, the pop of
  a new headline), hides the ticker tape (the latest headline stays) and slows updates from every 4
  seconds to every 30. It starts off when the device asks for reduced motion, and the browser remembers
  the choice. Organizers can turn it off by default for everyone with `SPECTATOR_MOTION=0`; a visitor can
  still turn it back on.
- **Tape**: the button next to Motion picks how the ticker tape along the bottom changes. **Flip**
  (the default) shows the quotes that fit and turns every letter over like a station departures
  board every 7 seconds. **Pages** fades to the next set instead. **Scroll** is the classic ticker
  that moves right to left without stopping. The browser remembers the choice, and `/?tape=scroll`
  (or `flip`, `pages`) picks one for a single visit, such as a projector. The tape holds still
  while the range is paused or the mouse is over it.

  ![Motion off](screenshots/overview-calm.png)
- **Accessibility**: every text colour has a contrast of at least 4.5:1 in both themes (checked by
  `tests/test_spectator_a11y.py`). No state is shown by colour alone: lines differ by dash, services by
  tick or cross and strike-through, boxes by their tab text. Every box and every person on the board opens
  from the keyboard (Enter or Space), and focus moves to what opened. A "Skip to the board" link comes
  first. Screen readers hear only the headlines (a box or service down, Red inside, a pause), at most one
  every 30 seconds; nothing else on the page is a live region.
- **Light and dark**: it follows the device's setting; the button at the top right switches
  it and the browser remembers the choice. The header and ticker stay dark in both.

## Traffic (optional)

![Traffic on the board](screenshots/overview-traffic.png)

The **Spectator traffic view** option (`ENABLE_SPECTATOR_TRAFFIC`, off by default; it needs the
spectator overview) adds a **Traffic** list to the board: who is talking to whom, on which service,
and roughly what it is. A box's detail lists its own traffic in place of "Talking to".

![Traffic in a box's detail](screenshots/overview-traffic-box.png)

- **What a row says**: the service (`SSH`, `HTTP`, `CALDERA`, `PORT SCAN`), the two ends by box name, and
  what it looks like: *from Red*, *to Red*, *Scoring check*, *Caldera beacon*, *player session* (through
  the jump box or VPN), *inside Blue*. Then the port, packets and bytes, and whether the firewall
  blocked it. The dot follows the map's colours: red for Red's moves, blue for a Blue player's own session
  (through the jump box or VPN onto a box where Blue is signed in), grey for everything else.
- **How much**: two minutes of traffic at a time, read once a minute. One source knocking on 15 or more
  ports of one box is a single **PORT SCAN** row. The board shows six rows, at most four of them Red's.
  A box's detail shows eight. `state.json` keeps the top 40. Nothing moves or blinks, and nothing goes
  to the ticker.
- **When there is nothing to show, it says why**, then shows what it can:
  - *Not observable yet*: the first records arrive a few minutes after the range starts.
  - *Not observable right now*: the last read of the records failed. A list that did come in stays up,
    marked as the last one.
  - *Not observable from here*: the box's address is not known yet.
  - *No traffic captured for this box in these two minutes* (and *It is down* when it is).
  - A box that was busy but quieter than the 40 kept conversations shows its own totals: bytes, packets
    and how many other boxes it talked to.
  - Under any of these, the box's open connections from its last health check, when it sent one.
  Without the traffic view, "Talking to" also says when there were no connections, or when the box sends
  no health report at all.

  ![A box with no traffic](screenshots/overview-traffic-quiet.png)

### How it works

- **Where it comes from**: [VPC Flow Logs](https://docs.aws.amazon.com/vpc/latest/userguide/flow-logs.html)
  for the range's VPC, sent to the CloudWatch log group `/cyber-range/spectator-traffic` (kept one day).
  AWS records them outside the instances: no agent, no packet capture, no extra packets and no load on
  any box. Red and Blue cannot see it or stop it. A record is addresses, ports, protocol, packet and byte
  counts and accept or reject. It never holds what was sent. (`spectator-traffic.tf`)
- **Reading it**: the collector calls CloudWatch Logs `FilterLogEvents` once a minute (`TRAFFIC_SEC`),
  at most ten pages of 10,000 lines. The scoring box may read that one group and nothing else in
  CloudWatch Logs. It counts each packet once, where it arrives, and drops traffic to or from outside the
  range. (`scoring/overview/traffic.py`)
- **Late, like the rest**: the window always ends at least `SPECTATOR_DELAY_SEC` ago and at least
  `TRAFFIC_LAG_SEC` (default 420) ago, because AWS delivers flow logs a few minutes after the fact. So the
  list runs a little later than the map, and the panel gives its own times.
- **What it never shows**: no address outside the range (a player's home, AWS, mirrors), and no address
  at all: every end is a box name or a network name such as *Blue network*. A port that is neither a
  well-known service nor named in the setup's box list is shown as *other port*. So a planted listener's
  port number never appears, and nothing from inside a packet is shown.
- **Cost**: CloudWatch Logs charges for the flow log data it takes in (cents for a range night; more if
  Red floods the network). Reading it with `FilterLogEvents` costs nothing extra.
- **Why not something else**: a capture on the jump box or router sees only part of the network and uses
  their CPU; the boxes' own connection lists (the SSM report above) are a snapshot once a minute, miss
  short connections and Kali, and would mean running more on Blue's boxes.

To build with it: set `ENABLE_SPECTATOR_TRAFFIC=1`, and `TF_VAR_spectator_traffic=true` for
Terraform. `scoring/deploy.sh` picks up the log group from `terraform output spectator_traffic_log_group`.

## Fair play

The page is public, so it is built so that watching it gives neither team an edge.

- **It runs late.** `SPECTATOR_DELAY_SEC` (default 300) holds back *everything*: the
  map, presence, events and the site snapshots, which are kept per picture and served only
  when the delayed state points at them. Set it to 0 only for testing; the header then says
  `Live, for testing`.
- **Nobody inside the range can reach it.** The white subnet's network ACL denies port 8090
  from every address in the VPC and from the NAT gateway, so Kali, Caldera and every Blue box
  are refused. VPN players are held to the destinations in their role's firewall chain, which
  does not include 8090. A player on their own network can open the public address, and then
  sees the same five-minute-old picture as everyone else.
- **Traffic, when on, is connection records only**, at least as late as the map, with every address
  replaced by a name and odd ports unnamed (see "Traffic" above).
- **A never-show list.** Words, patterns, events and fields on `/etc/overview/never-show.txt` are hidden
  from everything spectators get: the picture, the feed, snapshots, and later the timeline and exports.
  `scoring/deploy.sh` builds it from `setups/<setup>/spectator-never-show.txt`, each scenario's own
  `spectator-never-show.txt`, the range passwords and the web flaws planted in this build. The collector
  applies it when writing and the web app again when serving. See [the plan](spectator-plan.md), stage 1.
- **It holds nothing worth stealing.** No passwords, no plant details, no flags, no player
  home addresses. Spectators get **pictures** of the sites, never the sites: the collector fetches a
  page once (as the scoring engine would), strips it, inlines its CSS and images, and renders that local
  copy to a PNG on the scoring box (`picture.py`, using `wkhtmltoimage`, installed by `scoring/deploy.sh`).
  The renderer's network points at a closed port, and the copy carries a policy that allows no scripts
  and no loads. Only the PNG is kept. The page shows it as a plain image; it has no frames, no links to
  a box and no forms.
- **It cannot be used to reach the range.** The web app only reads files the collector
  writes. It takes no input beyond a box name and a snapshot time that must match the
  current picture.

## For the organizers: the live view and the health page

The organizers have their own copy of the overview: **live, behind a password, and reachable only from the
scoring box itself.** Port 8090 is plain HTTP and open to people outside the range, so the copy is a
separate service on `127.0.0.1:8091` (`overview-organizers`, run as user `overview-org`), and organizers
open it through the same tunnel as the help desk:

```bash
scripts/range-ssh.sh scoring -L 8091:localhost:8091
```

Then open <http://localhost:8091> and sign in as `organizers` with the password `scoring/deploy.sh` prints with
the other logins at the end of a build (`overview-organizers`). It is made for this page alone, so no player
and no other box has it. Only its hash stays on the box. A new one comes with `--reset-db`. After 10 wrong
passwords in 5 minutes, the copy refuses every login for 5 minutes.

- **Live view**: the same page with no delay, so everything runs live: map, story, replay, summary,
  projector and explain. The header says **Live: organizers only**. The never-show list still applies, in
  case the screen is shown in the room. Keep it away from players.

  ![The organizers' live view](screenshots/overview-organizers.png)
- **Overview health** (`/health`, linked at the bottom of the board) is for checking that the overview itself
  is working. It refreshes every 10 seconds and shows:
  - whether the collector is running and keeping time;
  - how old the spectators' picture is compared with the delay;
  - each source: box health over SSM, the scoring engine's API, page pictures and flow logs, with its last
    success, last error and error count;
  - **boxes with no view**: every box spectators cannot see fully, and why (no address, down, no health
    report, no picture, no traffic captured);
  - the size of the shared feed's files.

  ![Overview health](screenshots/overview-health.png)

The public app on 8090 has none of these routes, and its user cannot read the live files: the collector
writes them to `/var/lib/overview-org` (750, `root:overview-org`). See [the plan](spectator-plan.md), stage 7.

## How it stays out of the way

It is **out of scope for Red and Blue** and does not change what either team experiences.
A Red player who attacks the scoring box may; the overview then simply shows the scoring
box as down.

- It only reads. The collector asks AWS Systems Manager (SSM) to run a read-only report on
  each box about once a minute (who is logged in, load, connection counts) and probes service
  ports the way the scoring engine does.
- Kali has no SSM agent. Red presence on Kali is counted from the jump box's open SSH
  connections to it.
- Everything it adds on a Blue box is labeled, so Blue can tell it from an attack:
  - `/etc/range-overview-notice.txt` (Linux) and `C:\ProgramData\range-overview-notice.txt`
    (Windows) say what it is.
  - On the scoring box: a system user `overview` whose description says it is a white
    team service, `/opt/scoring/overview/README-OUT-OF-SCOPE.txt`, and two systemd
    services (`overview-collector`, `overview-web`) with "not malware, do not touch"
    in their descriptions.
  - Probes come from 10.0.20.10 (the scoring box) and look like the scoring engine.
  - The SSM agent on each box is the same one Gold uses to recover boxes.
- Blue is told about all of this in the [company brief](acmee-brief.md).

## Any setup

Nothing on the page is specific to one setup. The boxes come from
`setups/<setup>/overview-boxes.tsv` (copied to `/etc/overview/boxes.tsv` by
`scoring/deploy.sh`), one line per box:

```
id|label|ip|zone|os|kind|port:name,port:name|snapshot path
web|Web server|10.0.10.10|blue|linux|server|80:http|/
bastion|Jump box + VPN|-|edge|linux|gateway|22:ssh|-
```

`zone` is `edge`, `white`, `red` or `blue`; `kind` is `server`, `pc` or `gateway`; an `ip`
of `-` is found from the instance's Name tag (the jump box); a snapshot path makes the box's
page appear in its detail. The map lays itself out from this list and from the screen's
shape, so a new setup only needs its own file. Without one, the overview shows only the jump
box and the scoring box. See [setups/acme/overview-boxes.tsv](../setups/acme/overview-boxes.tsv).

## Where it lives

`scoring/overview/`: `collector.py` (gathers, delays, writes
`/var/lib/overview/state.json` and the snapshots), `traffic.py` (the optional traffic view),
`app.py` (read-only Flask app on 8090; with `OVERVIEW_ORGANIZERS=1` the organizers' copy on 127.0.0.1:8091),
`health.py` (the health page's data), `static/index.html` (the page), `static/summary.html` and
`static/health.html`. Installed by
`scoring/deploy.sh`. The traffic view's AWS side is `spectator-traffic.tf`.

## Many Blue teams

The view has no team limit of its own (the cap on teams is a build-time safety net, see [multi-team.md](multi-team.md#the-team-cap)).
Up to 8 teams each get their own zone of box cards. Past 8, the map shows one tile per team (services up, boxes down, Red inside,
score) in a block the map area scrolls; the header shows the leader, the board lists the ten best scores and the ten teams most in
need of a look, and the lists of people, scored services and the ticker are capped. The per-cycle replay samples keep only boxes with
something to report, so the feed stays small. `scripts/spectator-dummy-state.py --teams 150 --out DIR` makes dummy data to look at
(serve it with `OVERVIEW_DIR=DIR`); `tests/test_spectator_many_teams.py` renders 6, 10 and 150 teams. Screenshots: `docs/screenshots/spectator-*-teams.png`.
