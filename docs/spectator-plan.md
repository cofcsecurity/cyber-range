# Spectator overview: staged plan

A short design note for the spectator work after the traffic view. Each stage is its own branch and
pull request. The stages are stacked, because they all touch the same page, collector and web app:
each branch starts from the one before it, and its pull request is opened against that branch.

## Rules every stage keeps

- **Spectators never reach a range service.** The page shows pictures and numbers the scoring box made.
  It has no proxy, no live embed and no link through to a box.
- **Nothing touches Blue's boxes** beyond what the overview already does (one read-only SSM report a
  minute, the scoring-style port probes, one page fetch per snapshot). New features read what the
  collector already wrote.
- **Everything runs late** by `SPECTATOR_DELAY_SEC`, except the organizer view (stage 7), which is behind
  a password.
- **Spoiler control** (stage 1) is applied to everything spectators get: state, feed, timeline, replay,
  captions and exports.
- **Accessible throughout**: text contrast of 4.5:1 or better, never colour alone, everything works from
  the keyboard, screen-reader names on every control, and live regions that speak only the newest
  headline.
- No changes to `scripts/range-up.sh`, `scripts/provision-range.sh`, `scripts/range-status.py` or
  `scripts/range-web.*`.

## Stages

| Stage | Branch | What it adds | Builds on |
|---|---|---|---|
| 0 | `feature/spectator-traffic` | Traffic view; says why a box has nothing to show | main |
| 1 | `feature/spectator-feed` | Spoiler control (9); shared event feed and history (the base for 1, 2, 3, 7, 8, 14) | 0 |
| 2 | `feature/spectator-calm` | Motion toggle; calm profile and page-update limit (10); accessibility pass | 1 |
| 3 | `feature/spectator-pictures` | Service snapshots become static images made on the scoring box | 2 |
| 4 | `feature/spectator-story` | Attack timeline (1), "what just happened" caption (4), highlights (7), pause banner (13) | 3 |
| 5 | `feature/spectator-replay` | Round replay (2), score over time (3), shareable moment links (8) | 4 |
| 6 | `feature/spectator-present` | Projector mode (5), explain mode (6), event summary export (14) | 5 |
| 7 | `feature/spectator-organizers` | Organizer-only view (11), organizer health page (12) | 6 |

(Numbers in brackets are the items in the request.)

## Stage 1: spoiler control and the shared feed

**Spoiler control.** `/etc/overview/never-show.txt` lists what spectators must never see. `scoring/deploy.sh`
builds it from three places:

- `setups/<setup>/spectator-never-show.txt`, for the whole setup;
- `setups/<setup>/scenarios/<scenario>/spectator-never-show.txt`, for each scenario in the build;
- secrets the build already knows: the range service passwords and the scenario's web-vulnerability
  names.

One rule per line:

```
text: backup.sql            any occurrence is shown as [hidden] (case ignored); a bare line means the same
re: flag\{[^}]*\}           the same for a regular expression
event: (?i)backup           an event whose text matches is dropped entirely
field: user                 that key is removed wherever it appears
nosnap: web                 never take a picture of this box
```

`scoring/overview/spoilers.py` applies the list. The collector applies it to everything it writes, and
the web app applies it again to everything it serves. The file is readable by root and the `overview`
group only.

**The shared feed.** The collector appends to two files in `/var/lib/overview`:

- `feed.jsonl`: every event, with structured fields (`kind`, `box`, `svc`, `role`) beside its wording;
- `samples.jsonl`: one small line per cycle (round, score, scored services up, boxes up, Red inside, and
  per box up / failing / Red inside / people by team).

Both keep the last `FEED_KEEP_HOURS` (default 12), are scrubbed before they are written, and are served
by `/api/feed` only up to the time of the delayed picture. The timeline, replay, score chart, highlights
and export all read this one feed, so they cannot disagree.

## Stage 6: projector mode, explain mode, event summary

**Projector mode.** `/?projector` is the page for a wall or a big screen. The map keeps its full size.
The board shows only what reads from across a room, in larger type: the caption, Red's newest steps,
the highlights, the score chart and the scored services. It leaves out the lists of people, the traffic
list, the replay controls and the box detail, and clicking a box does nothing. **Projector mode** at the
bottom of the board opens it and asks the browser for full screen. A **Leave projector mode** button
appears when the mouse moves or a key is pressed, and the pointer hides after 3 seconds of stillness.
Escape also leaves. Projector mode adds no requests and polls at the same rate as the normal page.

**Explain mode.** An **Explain** switch in the header, next to Motion, for people who do not know what
a cyber defense competition is. It is remembered like Motion. When it is on:

- the board opens with "What you are looking at": a few sentences that use the current numbers ("Blue
  keeps 13 of 14 scored services up").
- each step in "What Red did" gets a line on why it matters (`why` from `story.py`, the same wording
  everywhere);
- "Reading the map" moves up, under that introduction.

`/?explain` opens the page with it on for that visit only. Nothing in explain mode is new data: it is wording over
the same delayed, scrubbed feed.

**Event summary.** `/summary` is a one-page summary of the event so far, for sharing after the event or
at a break. It has the title, the time it covers, the headline numbers, the highlights, the score chart
and the whole timeline. **Save as PDF** uses the browser's print dialog with a print layout. **Save as
image** draws the same summary on a canvas in the browser and downloads a PNG. Neither adds work on the
scoring box, and both use the same delayed, scrubbed APIs as the page, so a summary is never newer than
the map and never shows what the never-show list hides.

## Stage 7: organizer view and health page

**Where it runs.** Port 8090 is plain HTTP and open to people outside the range, so a password typed there
would cross the internet in the clear, and the live view would sit one guess away from players. The
organizer view is therefore a second copy of the web app, on **127.0.0.1:8091 only**:

- it is a separate service, `overview-organizers`, run as its own user, `overview-org`;
- organizers reach it through the same SSH tunnel as the help desk: `scripts/range-ssh.sh scoring -L
  8091:localhost:8091`, then <http://localhost:8091>;
- the public app on 8090 does not have the organizer routes at all, and its user cannot read the live
  files.

**Organizer view.** It is the same page, with no delay:

- every cycle, the collector also writes `/var/lib/overview-org/live.json`, the newest state (directory 750,
  `root:overview-org`);
- the organizer app serves it under the same API names, so the map, story, replay and summary all run
  live;
- the header shows **Live: organizers only** and asks to keep the screen away from players;
- the never-show list still applies, in case the screen is shown in the room.

**Password.** It is HTTP Basic, user `organizers`, made only for this page, so no player and no other box
has it:

- `scoring/deploy.sh` generates a random password (96 bits) on first run or with `--reset-db`;
- it stores only a hash, in `/etc/overview/organizers.hash` (640, `root:overview-org`);
- it adds the password to the logins it prints at the end, like the help desk's;
- after 10 wrong passwords in 5 minutes, the app refuses every login for 5 minutes;
- a password that was checked is remembered, as a hash, for 10 minutes, so polling does not rerun the
  slow check every 4 seconds.

**Health page.** `/health` on the organizer app is for checking the overview itself during an event. The
collector writes `/var/lib/overview-org/health.json` every cycle. The page refreshes every 10 seconds and
shows:

- **the collector:** when its last cycle ran, how long it took, and the configured delay;
- **what spectators see:** how old the public picture is compared with the delay, and whether they still
  see "Starting";
- **each source:** box health (SSM), the scoring engine's API, page pictures and flow logs, with the last
  success, the last error and the error count;
- **boxes with no view:** each box spectators cannot see fully, and why: no address, no health report,
  down, no picture, or no traffic captured;
- **the shared feed:** the size of its files.
