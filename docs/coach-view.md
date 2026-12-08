# Coach view

A login-gated view for coaches, one per Blue team. A coach for team N sees team N and nothing of any other team.
Off by default. Read-only by default (phase B1). With **Interactive coaching** on (phase B2a, below) coaches can also take over
players' Linux terminals and use the web and mail sites, live, and shadow Windows desktops with the player's consent (phase B2b).
The public page on :8090 is untouched.

## Turning it on

| Setting | Default | Meaning |
|---|---|---|
| Spectator overview (`ENABLE_SPECTATOR`) | on | the public page, unchanged |
| Delay the public page (`ENABLE_SPECTATOR_DELAY`) | on | off = the public page is live. The selector warns: Red and Blue players can open it too |
| Coach view (`ENABLE_COACH`) | off | the coach logins, per-team views and the watched terminal sessions below |
| Delay the coach views (`ENABLE_COACH_DELAY`) | on | off = live, still read-only |
| Interactive coaching (`ENABLE_COACH_INTERACTIVE`) | off | needs the coach view. Live and logged, whatever the coach delay says. The selector warns |
| `SPECTATOR_DELAY_SEC` | 300 | the length of both delays, as before |

The selector and review step list which views are live and which are delayed. Today's default (spectator on, delayed,
coach off) is unchanged.

## What a coach sees

![Coach view for Blue team 2](screenshots/coach-team2.png)

- Every box of their team: its shell sessions (Linux boxes) and, for the web and mail boxes, the same still pictures of the
  site the public page has.
- A banner that says which mode it is: amber **DELAYED, read-only** (history, not the box right now; it cannot be used to
  steer the team in real time) or blue **LIVE, read-only**. Every box tile carries the same chip.
- Windows desktops in B1 are delayed pictures only (B2b, below); the tile says so until the first picture arrives.

## Watched terminal sessions

With the coach view on, ordinary ssh logins on the Blue Linux boxes, the company's employee accounts included, run inside a tmux session whose status line reads
"WHITE TEAM, coaches can watch this session". Every login gets its own session (`wt-<user>-<pid>`, never an existing one), so a second login as the same account does not land in a live shell. The session's output is copied to `/var/log/whiteteam/<user>.log` (the directory is root's and cannot be listed; each account's log is its own file, mode 600, so one player cannot read or replace another's); the scoring
box reads and empties those files every ~20 s over AWS SSM (`scoring/overview/coach_capture.py`) and the coach page shows
them no newer than the coach delay allows.

- Not wrapped: root, `ubuntu`, `admin`, `ec2-user`, `gold` (the management and recovery login: never wrapped and never attachable, even by the
  coach helper), the jump box logins (`blue<i>`, `t<k>blue<i>` and `redplayer`), service accounts, Caldera,
  scoring, scp and sftp. Commands run as `ssh box command` pass straight through.
- Players can see it (status line, `$TMUX`, Ctrl-b) and, being root on their boxes, could remove it. It is not hidden or
  defended. If a box's capture stops, the tile stays empty.
- Red: a Red with root on a box can read the live tmux session and the on-box log, which holds Blue's commands. The log is
  emptied about every 20 s so little builds up, and nothing is sent anywhere Red can reach. Anyone, Red included, who logs in
  with an employee account lands in the same wrapped session, so Red's activity through such a login shows in the coach view too.
- Labeling: `/opt/whiteteam/README-OUT-OF-SCOPE.txt`, the `[WHITE TEAM]` status line, and the services
  `overview-coach` / `overview-coach-capture` (user `overview-coach`) all say white team, out of scope for Red and Blue.

## Logins

One per team: `coach` (team 1), `coach2`, `coach3`, ... Random passwords, made at build time, only hashes on the
scoring box, the plain text in `/opt/scoring/credentials.txt` (`overview-coach` lines). None of them is a password on any
other box or team. Reach the view through an SSH tunnel with the restricted `coach-tunnel` login, over a coach VPN config (`coach1.conf`, `coach2.conf`, ... one per coach, made at build with the coach view on; `VPN_COACH_CLIENTS` sets how many, default one per team). That role reaches ssh on the scoring box and nothing else: no Blue or Red box, no other team, no gold access. The login is tunnel only: no shell, no sudo,
it can open the coach pages (and in interactive mode their site ports) and nothing else, and it cannot read `credentials.txt`. Its
password is the `coach-tunnel` line of `/opt/scoring/credentials.txt`. **Coaches do not need the range key**, and must not be given it:
`ubuntu` on the scoring box can read every credential on the range.

```bash
ssh -N -L 8092:localhost:8092 coach-tunnel@10.0.20.10      # or: scripts/coach-tunnel.sh 10.0.20.10
```

then open http://localhost:8092. It listens on 127.0.0.1 only. Ten wrong passwords lock that coach login for five minutes (the others are
not affected). Organizers with the range key can use `scripts/coach-tunnel.sh <ip> --bastion` from outside the VPN.
The coach service reads only the delayed picture (`/var/lib/overview-coachfeed`); the undelayed organizer files are not readable by it.
Its terminal websocket refuses any page that is not the coach page itself (no cross-site use of a coach's saved login).

## Expanding a view

![A box expanded to full size](screenshots/coach-expanded.png)

Every per-box tile in the coach view, and every site picture on the public page, has an Expand button: Enter or F on a
focused tile (coach view), a tap or double-click, or the button, opens it full size (full screen where the browser allows);
Esc, Back or a tap on the backdrop closes it and focus returns where it was. Expanding changes only the size: the public page
shows the same delayed, scrubbed picture, and the coach view the same team-only content.

## Interactive coaching (B2a)

![Taken over terminal with the red banner](screenshots/coach-interactive.png)

![The same terminal expanded](screenshots/coach-interactive-expanded.png)

Off unless `ENABLE_COACH_INTERACTIVE` is on; until then every coach view is read-only and none of the endpoints below exist.

- **Banner:** red, "LIVE, INTERACTIVE: WHITE TEAM ACTIVITY". A tile with a live terminal shows a red chip "LIVE, WATCHING" or
  "LIVE, TYPING"; every other tile keeps its delayed or live read-only chip. The delayed mode cannot be used to steer a team: live
  terminals only exist in this mode.
- **Terminals:** each Linux box tile lists the accounts that have a watched terminal open (Refresh looks again). Each login has its own session; if an account has several open, a coach attaches to its most recently active one, and only that one. **Watch live** attaches
  read-only (the server drops anything typed). **Take over** asks for confirmation, then what you type goes into the player's session.
  Esc stays with the terminal while you type in it; use Back or Leave. The player's terminal shows a `[WHITE TEAM]` notice when a coach
  attaches and when they leave, and the box's log (`logger -t whiteteam`) records it.
- **How it connects:** the scoring box keeps one ssh key per box (`/var/lib/overview-coach/keys/<box>`, only there). It installs the
  public half over SSM for a key-only `wt-coach` login whose key can run exactly one thing, `/opt/whiteteam/coach-attach`, which asks
  a root helper to attach to the named account's tmux session. `wt-coach` has no password and no other sudo rights. A coach who takes
  over has the player's own powers in that shell: that is the point, and why it is logged.
- **Sites:** web and mail boxes get a loopback port each (`127.0.0.1:8100` and up, listed on the coach page) that forwards to the
  box's site, behind HTTP Basic with the box's own team's coach login. The coach login never reaches the site. Add each port to the
  tunnel: `scripts/coach-tunnel.sh <scoring-ip>` forwards 8092, 8095 and 8100 to 8139 for you (the `coach-tunnel` login allows exactly those).
- **Log:** `/var/lib/overview-coach/audit.jsonl` on the scoring box (owner `overview-coach`): attach, typed text, detach, and the method
  and path of every site request (never a body or a query string). It is not on the public feed, so what coaches did does not show to
  spectators; the players' shell log also records what a coach typed into their session.
- **Scoring and Red:** unchanged. Changes a coach makes count like any other change on the box. Red's cadence is not touched.
- **Limits:** a shared tmux window is as small as the smallest client, so a coach with a larger window sees a dotted border while the player is attached (tmux 3.0 has no way around it). A web terminal
  is text only; Windows boxes are shadowed through Guacamole (below).

## Windows boxes (B2b)

- **Pictures (always, with the coach view):** a small program started at each logon on each Windows box saves a small picture of every signed-in desktop every
  10 s. The capture service pulls the newest over SSM and the coach page shows them, delayed like everything else (read-only).
- **Shadowing (interactive only):** the coach opens a Windows box's **Shadow (watch)** or **Shadow (control)** in the tile. It is Apache
  Guacamole, running in docker on the scoring box (no extra machine, containers `whiteteam-guacd` and `whiteteam-guacamole`, loopback
  `127.0.0.1:8095` only, reached with `-L 8095:localhost:8095` like the coach page). Guacamole opens an RDP session as the box's own
  `wt-coach` (watch) or `wt-coach-ctl` (control) account; a logon task for that account runs `mstsc /shadow` on the player's session, so **Windows asks the player to allow it, every
  time** (policy Shadow = 1; the silent modes 2 and 4 are never set). Watch is read-only; control asks the coach to confirm.
- **Who can reach what:** each coach login (the same name and password as the coach page, stored only as a hash) sees the Windows boxes
  of its own team and no others. Every `wt-coach` has its own random password, kept on the scoring box, never shown to anyone and never
  on two boxes. Blue and Red cannot reach port 8095, and the public spectator page never mentions it. Opening a shadow is logged in the audit log.
- **Expand:** the shadow view is inside the tile, so Expand makes it full size.
- **Limits:** only RDP sessions can be shadowed, not a console session; nobody signed in means nothing to shadow. The player has to answer the prompt in time or the coach sees "the operator or administrator has refused the request". The Windows evaluation image on the boxes shuts itself down about an hour after its licence runs out (the desktop says "Windows License is expired"); start the boxes again from the AWS console or `aws ec2 start-instances`. The coach signs in to Guacamole once inside the tile (same login as the coach page).

## Cost

Negligible: tmux and the log reads cost nothing, two small services run on the scoring box that is already there, and Guacamole's two containers (about 600 MB of memory, only with interactive coaching on) run there too. No extra machine. The
logs are tens of MB an hour at most.

## Limits (B1)

- Read-only unless interactive coaching is on.
- Windows desktops are delayed pictures; shadowing needs interactive coaching. The domain controller is never shadowed and gets no coach accounts.
- The coach page shows shell text, not a replay of the terminal. A full-screen program (vim, top) comes out as its last text.
- The player's own browser cannot be seen; the coach sees the site pictures.
- An existing range is not changed by turning the option on: build with it on.
