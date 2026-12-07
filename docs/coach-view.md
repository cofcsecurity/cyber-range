# Coach view

A login-gated view for coaches, one per Blue team. A coach for team N sees team N and nothing of any other team.
Off by default. This is phase B1: read-only. Interactive coaching (typing and clicking from the view, Windows
shadowing) is phase B2 and does not exist yet. The public page on :8090 is untouched.

## Turning it on

| Setting | Default | Meaning |
|---|---|---|
| Spectator overview (`ENABLE_SPECTATOR`) | on | the public page, unchanged |
| Delay the public page (`ENABLE_SPECTATOR_DELAY`) | on | off = the public page is live. The selector warns: Red and Blue players can open it too |
| Coach view (`ENABLE_COACH`) | off | the coach logins, per-team views and the shared terminal sessions below |
| Delay the coach views (`ENABLE_COACH_DELAY`) | on | off = live, still read-only |
| `SPECTATOR_DELAY_SEC` | 300 | the length of both delays, as before |

The selector and review step list which views are live and which are delayed. Today's default (spectator on, delayed,
coach off) is unchanged.

## What a coach sees

![Coach view for Blue team 2](screenshots/coach-team2.png)

- Every box of their team: its shell sessions (Linux boxes) and, for the web and mail boxes, the same still pictures of the
  site the public page has.
- A banner that says which mode it is: amber **DELAYED, read-only** (history, not the box right now; it cannot be used to
  steer the team in real time) or blue **LIVE, read-only**. Every box tile carries the same chip.
- Windows desktops are **not** in B1. The tile says so. They come with phase B2.

## Shared terminal sessions

With the coach view on, ordinary staff ssh logins on the Blue Linux boxes run inside a tmux session whose status line reads
"WHITE TEAM, coaches can watch this session". The session's output is copied to `/var/log/whiteteam/<user>.log`; the scoring
box reads and empties those files every ~20 s over AWS SSM (`scoring/overview/coach_capture.py`) and the coach page shows
them no newer than the coach delay allows.

- Not wrapped: root, `ubuntu`, `admin`, `ec2-user`, the jump box logins `player` and `redplayer`, service accounts, Caldera,
  scoring, scp and sftp. Commands run as `ssh box command` pass straight through.
- Players can see it (status line, `$TMUX`, Ctrl-b) and, being root on their boxes, could remove it. It is not hidden or
  defended. If a box's capture stops, the tile stays empty.
- Red: a Red with root on a box can read the live tmux session and the on-box log, which holds Blue's commands. The log is
  emptied about every 20 s so little builds up, and nothing is sent anywhere Red can reach. Anyone, Red included, who logs in
  with a staff account lands in the same wrapped session, so Red's activity through such a login shows in the coach view too.
- Labeling: `/opt/whiteteam/README-OUT-OF-SCOPE.txt`, the `[WHITE TEAM]` status line, and the services
  `overview-coach` / `overview-coach-capture` (user `overview-coach`) all say white team, out of scope for Red and Blue.

## Logins

One per team: `coach` (team 1), `coach2`, `coach3`, ... Random passwords, made at build time, only hashes on the
scoring box, the plain text in `/opt/scoring/credentials.txt` (`overview-coach` lines). None of them is a password on any
other box or team. Reach the view through an SSH tunnel (the gold VPN role can):

```bash
scripts/range-ssh.sh scoring -L 8092:localhost:8092
```

then open http://localhost:8092. It listens on 127.0.0.1 only. Ten wrong passwords lock all coach logins for five minutes.

## Expanding a view

![A box expanded to full size](screenshots/coach-expanded.png)

Every per-box tile in the coach view, and every site picture on the public page, has an Expand button: Enter or F on a
focused tile (coach view), a tap or double-click, or the button, opens it full size (full screen where the browser allows);
Esc, Back or a tap on the backdrop closes it and focus returns where it was. Expanding changes only the size: the public page
shows the same delayed, scrubbed picture, and the coach view the same team-only content.

## Cost

Negligible: tmux and the log reads cost nothing, two small services run on the scoring box that is already there. The
logs are tens of MB an hour at most.

## Limits (B1)

- Read-only; no live attach, no coaching from the view (phase B2).
- No Windows desktops (phase B2: a coach station and RDP shadowing).
- The coach page shows shell text, not a replay of the terminal. A full-screen program (vim, top) comes out as its last text.
- The player's own browser cannot be seen; the coach sees the site pictures.
- An existing range is not changed by turning the option on: build with it on.
