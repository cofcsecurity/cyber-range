# Several Blue teams

One range can host up to 6 Blue teams, each on its own Blue network, defending against the same Red team.
The default is one team of 8 on the full network, exactly as before; nothing here applies until you set
`BLUE_TEAMS`.

## Choosing teams

`BLUE_TEAMS="people:network,..."` (selector setting **Blue teams**). The two halves are independent: the number before the colon is how
many players the team has, the word after it is how many boxes (full 10, standard 8, mini 5), and any combination works (`8:mini` is eight
players on five boxes, `4:full` four on ten). Difficulty uses both (below). For example:

| Value | What you get |
|---|---|
| *(empty)* / `8:full` | one team, the range as it has always been |
| `8:full,8:full` | two full-size teams of 8 |
| `4:mini,4:mini` | one group of 8 split into two teams of 4, each on a small network |
| `6:full,3:standard` | uneven teams; the smaller one gets a smaller network |
| `4:full,4:mini` | the same players, different box counts: the first team is Hard, the second Even |

Networks: **full** (dns web mysql samba mail mongo dc fs ws1 ws2, 10 boxes), **standard** (no fs, ws2; 8 boxes),
**mini** (dns web mysql mail mongo; 5 boxes, no Windows). `ENABLE_WINDOWS=0` removes the Windows boxes from any network.

## What each team gets

![Overview with two Blue teams](screenshots/overview-teams.png)

- Its own subnet: team 1 keeps `10.0.10.0/24`, team *k* is `10.0.(9+k).0/24`. Last octets are the same on every team
  (.5 dns, .10 web, .15 ws1, .20 mysql, .25 ws2, .30 samba, .40 mail, .50 fs, .60 dc, .80 mongo).
- Isolation: network ACL deny rules block team-to-team traffic. Red and the bastion reach every team; white (scoring) too.
- Its own VPN pool (`10.200.<k>.x`, team 1 keeps `10.200.0.x`) and configs. A team's tunnel reaches only its own subnet
  plus the scoreboard.
- Its own jump box login: `player` (team 1), `player2`, ... limited to that team's subnet.
- Its own credentials: every account and service password is generated per team. No login or password works on more
  than one box, and none is shared across teams.
- Its own score, scoreboard login (`blueuser`, `blueuser2`, ...) and Help Desk login (`blueteam`, `blueteam2`, ...);
  recovery and apply only touch that team's boxes.
- Its own handout: `handout/team-<k>/` (message, credentials, VPN configs, PDF packet).
- Its own zone on the spectator overview map, with players, network and level in the title.

## Difficulty

Pressure = (boxes / people) / (10 / 8). A full network with 8 people is 1.00.

| Pressure | Level |
|---|---|
| under 0.8 | Easy |
| 0.8 to 1.25 | Even |
| over 1.25 | Hard |

Scheduled-attack cadence is the base interval divided by pressure (clamped to half to double, never under 5 minutes),
so a Hard team is hit more often. Scenario re-hit intervals scale the same way, and destructive actions are off for
Easy teams. The level shows in the selector summary, the cost estimate and the team's packet.

## Costs

`scripts/range-cost.sh` prints a per-team box count and cost table.

## Known limits

- Runsheet operations (named Caldera operations) hit all teams at once; pressure scaling applies to the rotation
  timers and the scenario hooks only.
- Scenario plants are the same on every team, except that the three planted values that are a `users.csv` password
  are replaced per team so no credential repeats across teams.
- Windows-plant scenarios have nothing to attack on a mini network.
- Organizer tools default to team 1. `scripts/range-ssh.sh web@2` reaches a box on team 2;
  `BLUE_PREFIX=10.0.11` points `check-connectivity.sh`, `baseline-probe.sh` and `gold-revive.sh` at team 2.
  `event-verify` and the rest are team 1 only.
- Terraform: team 1 keeps its old state addresses via `moved` blocks (`module.blue_team["1"]`), so existing single-team
  ranges plan with no changes.

## How it is built

`modules/blue-team` is one team's network; `blue-teams.tf` parses `blue_teams` and instantiates it per team.
`scripts/range-teams.py` builds `.teams/team-<k>/` (git-ignored): a copy of the repo tree with that team's `users.csv`,
`range.env` and scenario files. Provisioning runs once per team from that view. `scripts/lib-teams.sh` is the shell
helper (`team_prefix`, `team_boxes`, `team_pressure`, ...).

## Jump box limits

The jump box's own subnet may reach every Blue subnet, so the player logins are held to their own part of the range on the jump box itself
(`provision/player-jail.sh`, per-user OUTPUT rules, re-applied at boot by `range-player-jail.service`). `player` and `player<k>` reach their
own team's subnet, the scoring box on 80/443/8080 and DNS, nothing else; `redplayer` reaches Red and every Blue subnet. The logins are not in
`sudo`, their homes are mode 750, and no scanner is installed on the jump box or on any Blue box by us. Checked live: a team 1 login gets a
refusal for team 2's boxes and the reverse.
