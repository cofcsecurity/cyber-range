# Several Blue teams

One range can host several Blue teams (at most the cap, 6 as shipped; see [the cap](#the-team-cap)), each on its own Blue network, defending against the same Red team.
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
- Its own VPN pool (a /26 of its own: team 1 keeps `10.200.0.x`, team k >= 2 is the (k-2)th /26 of `10.208.0.0/12`, so team 2 is `10.208.0.x` and team 3 `10.208.0.64/26`) and configs. A team's tunnel reaches only its own subnet
  plus the scoreboard.
- Its own jump box logins, one per player and named like the VPN configs: `blue1` ... (team 1), `t2blue1` ... (team 2), each with its own password, limited to that team's subnet.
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

Scheduled attacks come less often to an Easy team and more often to a Hard one (the formula is in
[organizers/red-cadence.md](organizers/red-cadence.md)). Scenario re-hit intervals scale the same way, and destructive actions are off for
Easy teams. The level shows in the selector summary, the cost estimate and the team's packet.

## The team cap

The cap is an **intentional safety net**, not a technical limit of the range. It stops a typo (`BLUE_TEAMS` with 40 entries)
from becoming a huge build and an AWS bill, and it keeps the range inside what has been tested. It is set in one place,
[`blue-teams-max.env`](../blue-teams-max.env) (`MAX_BLUE_TEAMS`, shipped as 6). Terraform (`blue-teams.tf`), the selector and its web
and terminal menus, and this page all use that file. Over the cap, the build stops before anything is created, with a message that says so.
Nothing else, including the spectator view, the coach page and the packets, has a team limit of its own.

### Raising the cap

1. **Address plan.** Teams 1 to 10 are `10.0.<9+k>.0/24` (team 1 is `10.0.10.0/24`, unchanged). Teams 11 and up get one /24 each in the blue
   supernet `10.16.0.0/12`, 250 to a /16, each /16 added to the VPC as a secondary CIDR block (`blue-teams.tf`, `scripts/addrplan.py`,
   `scripts/lib-teams.sh`; a test makes the three agree). `BLUE_TEAMS_ADDRESS_CEILING` in `blue-teams-max.env` (1260 with the default 5 secondary
   blocks per VPC) is the limit and Terraform refuses a cap above it. **Teams 11 and up are planned (Terraform) but not built or tested live, and
   not yet usable end to end:** the VPN pools, Red's guard (`sim/guard.py`) and the scoring scale work are later stages of
   [scale-plan.md](scale-plan.md). The plan for hundreds of teams (design only, not built) is [scale-plan.md](scale-plan.md).
2. **Cost.** About $0.29 an hour for a full team (10 boxes), $0.21 standard (8), $0.07 mini (5), on top of the shared
   boxes. Run `BLUE_TEAMS=... scripts/range-cost.sh` for the real number before you build.
3. **AWS quota.** Roughly two vCPUs a box, so a full team is about 20 vCPUs. Check the *Running On-Demand Standard instances*
   vCPU quota in the region and ask for more before you raise the cap.
4. **Scoring box.** It checks every service of every team each round. More teams mean longer rounds; watch round length on a small
   build first.
5. **VPN.** Each team has its own pool (61 addresses); `VPN_SPARES` and the pools grow with teams, so check the VPN section of the range after a build.
6. **Edit** `MAX_BLUE_TEAMS` in `blue-teams-max.env` (not above the ceiling). Commit it so everyone builds the same range.
7. **Test it.** Nothing above 2 teams has been tested on a live range. Build the largest count you intend with the `mini`
   network first, check `scripts/range-status.sh`, each team's packet and VPN, then destroy it. Offline, `tests/test_blue_team_cap.py` checks the cap, the
   raised cap and the ceiling with `terraform plan`.

## Many teams: how load scales

- Caldera: each team's timer is `max(base / pressure, ceil(N x op time / workers))` minutes, first attacks spread over one interval. With 10 teams or fewer nothing changes. Tune with `CALDERA_OP_MIN` (default 2) and `CALDERA_PARALLEL_OPS` (default 4).
- Scoring: `scoring/deploy.sh` sizes workers and records the round time from the number of checks (`scoring/scoring_load.py`).
- Provisioning: `scripts/provision-range.sh --batch N --stagger S` caps boxes at once; the bastion is the single ssh entry.
- Spectator and coach collectors talk to SSM in chunks of 50 with back-off.
- Red's guard knows teams past 10 only through the root-owned marker provisioning writes. Details and the live checks still owed: [scale-plan.md](scale-plan.md).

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
(`provision/player-jail.sh`, per-user OUTPUT rules, re-applied at boot by `range-player-jail.service`). every `blue<i>` and `t<k>blue<i>` login reaches its
own team's subnet, the scoring box on 80/443/8080 and DNS, nothing else; `redplayer` reaches Red and every Blue subnet. The logins are not in
`sudo`, their homes are mode 750, and no scanner is installed on the jump box or on any Blue box by us. Checked live: a team 1 login gets a
refusal for team 2's boxes and the reverse.
