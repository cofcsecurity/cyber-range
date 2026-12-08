# Scaling to hundreds of Blue teams: stages 0-3 built offline, stages 1-2 checked once live at 3 teams

Status: stage 3 (guard, cadence cap, batch provisioning, SSM fan-out, scoring load model) is built and tested **offline only** (see "Stage 3: built" below); stage 2's VPN pools and parallel per-team handouts too; stage 0 (`scripts/scale-check.sh`, an offline plan-size harness) and the Terraform part of stage 1 (address plan past 10 teams, one shared route table, constant-size NACLs, secondary CIDR blocks) are written and checked **offline only** (`terraform plan` in a scratch copy, tests); nothing has been applied or tested live. Everything else below is still a plan. Today the range supports 1 to 10 teams (see [multi-team.md](multi-team.md)), and
`MAX_BLUE_TEAMS=6` is an intentional spending safety net. **Hard rule: no live range with more than 6 Blue teams, in any test.**
Anything at 50, 100 or 300 teams is checked offline only (arithmetic, address-plan tests, config generation timing,
`terraform validate`), with no AWS resources and no apply.

Numbers below are arithmetic and code reading. AWS limits are defaults from general knowledge and must be checked in the
account before anything is built. No terraform plan at 50/100/300 teams has been run.

## Recommendation

One VPC up to about 100 teams; sharded pods of about 100 teams beyond that. Build stages 0 to 2 first.

## 1. Address plan

Team 1 is `10.0.10.0/24`, team k is `10.0.<9+k>.0/24`, so team 11 collides with the scoring subnet `10.0.20.0/24`.

- Keep `10.0.0.0/16` for shared infrastructure (bastion `10.0.0.0/24`, white `10.0.20.0/24`, red `10.0.30.0/24`).
- Team 1 stays `10.0.10.0/24`.
- Teams 2 and up get a dedicated supernet `10.16.0.0/12`, one /24 each, e.g.
  `10.(16 + (k-2)//250).((k-2) % 250).0/24`. The VPC takes it as secondary CIDR blocks (five by default).
- VPN pools: `10.200.k.0/26` used k as an octet and stopped at 255 teams. **Written (stage 2, offline only):** team 1 keeps `10.200.0.0/26`, team k >= 2 is the (k-2)th /26 of `10.208.0.0/12` (16384 teams), one formula in `provision/vpn.sh`, `scripts/addrplan.py`, `scripts/vpn-add-remote.sh` and the collector.
- A test proves uniqueness and no overlap with the infrastructure and VPN ranges at 50, 100 and 300 teams.

## 2. AWS limits at hundreds of teams

| Area | Today | At 100 / 300 teams | Design |
|---|---|---|---|
| NACL rules | N-1 deny rules per team per direction (19,800 / 179,400 total) | far past the 20 per direction default (40 max) | Constant 4 rules per team: allow own /24 and infrastructure, deny the whole blue supernet, allow the rest. Rule ordering does the work. |
| Subnets per VPC | 1 per team | 100 / 300 (default 200) | Quota raise, or pods |
| Route tables | 1 per team | 100 / 300 (default 200) | One shared route table (all teams are identical: 0.0.0.0/0 via the NAT) |
| Security groups | 6 per team | 600 / 1,800 (default 2,500 per VPC) | Quota raise for headroom; rules per SG are fine |
| ENIs | up to 10 per team | 1,000 / 3,000 (default 5,000 per region) | Quota raise for headroom |
| EIPs | none per team | none | Verify in stage 1 |
| vCPU (On-Demand Standard) | about 20 per full team | 2,000 / 6,000 | Request about 2,500 and 7,000 |
| NAT gateway | one | 45 Gbps, 55k connections per destination | Probably fine; batch provisioning and mirror packages |

Hourly cost: full team about $0.29, mini about $0.07. 100 teams is about $29 (full) or $7 (mini) an hour; 300 teams about $87 or $21.

## 3. One VPC or pods

One VPC to about 100 teams. Beyond that, pods of about 100 teams, each a VPC with its own bastion, NAT and WireGuard, with
shared scoring reached over peering (or Transit Gateway for three or more pods).

- VPN: one WireGuard per pod; the handout names the player's pod endpoint.
- Scoring: one box cannot poll 300 teams in a sensible round. A scorer per pod, one spectator aggregator.
- Red and Caldera: per pod, the same cadence per team.
- Cannot work as-is: the single scoring box at `10.0.20.10` and the single bastion.

## 4. Scoring and provisioning

- Round length grows with teams x services. Not benchmarked. Expect 8 to 16 workers per pod and a 60 to 120 second round at 100 teams.
- Spectator collector and SSM fan-out: SSM has per-account rate and concurrency limits; batch and stagger. Verify live (within the 6-team rule).
- Caldera: keep per-team cadence constant, cap active operations globally.
- Provisioning is bounded-parallel with a per-team timeout. Throughput is limited by SSM concurrency and NAT/apt. Rough guess 45 to 60
  minutes at 100 teams and 2 to 3 hours at 300; unmeasured. Add `--batch N` to build 25 to 50 teams at a time.
- Terraform, measured offline (`scripts/scale-check.sh`, mini teams of 4, plan only, no refresh): 42 fixed resources plus 19 per mini team and about 39 per full team: 233 at 10 teams, 994 at 50, 1,944 at 100, 5,745 at 300; the plan takes 8 s, 16 s and 27 s. Apply time is not measured (it needs a live range) and will be far longer. Use `-parallelism`, and one state per pod.

## 5. Handouts, packets, VPN

**Written, offline only:** `scripts/range-handout.sh` builds each team's folder in its own job (`HANDOUT_JOBS`, default 4) and sorts the VPN config names into per-team lists in one pass. Measured with a stand-in Chrome: 12 teams 1.5 s, 60 teams 3.3 s, 300 teams 12.9 s; a real packet PDF takes about 2.4 s, so 300 teams with 4 jobs is roughly 3 minutes (estimate). `provision/vpn.sh` for 300 teams (1,506 peers) took 43 s against stand-ins and writes 1,237 rule lines (three per team pool): the rules are still a linear chain, not an ipset.

Generation is O(N) per team and independent. Render in parallel and zip per team. VPN peers per pod, iptables per team via an
`ipset` rather than per-team rule chains.

## 6. Offline checks (planned)

`terraform validate`, address-plan uniqueness and no-overlap tests, NACL rule count at most 4 per team, scoring config
generation time, handout generation time, all in a scratch copy at 50, 100 and 300 teams. No AWS access.

## 7. Staged plan

| Stage | What | Effort | Cost | Risk |
|---|---|---|---|---|
| 0 | Offline harness and measurements | about 0.5 day | none | low |
| 1 | Address plan, shared route table, constant-size NACL, ceiling raised | 1 to 1.5 days | live isolation test at 6 teams or fewer | medium: touches every team's isolation |
| 2 | VPN pool re-plan, parallel per-team handouts | about 1 day | none | low |
| 3 | Red's guard for the supernet, cadence cap, scoring load model, batch provisioning, SSM fan-out limits (**built offline**) | 2 to 3 days | live test within the 6-team rule (menu below) | medium |
| 4 | Pods, peering or TGW, sharded scorer | 3 to 5 days | two small pods | high |

Stage 4 only if more than about 100 teams are really needed.

## Stage 3: built (offline, untested live)

| Piece | What it does | Where |
|---|---|---|
| Red's guard | Teams 11 and up live in `10.16.0.0/12`. The guard still treats only the VPC block as range, and adds a `/16` of the supernet only if it is listed in a root-owned, not group/world-writable marker (`/etc/range-implants/blue-supernet`, `C:\ProgramData\range-implants\blue-supernet` on Windows). Entries must be a `/16` or narrower inside the supernet; one bad line makes the whole file ignored. Deny by default, names and non-range addresses always refused. Provisioning writes the marker only past team 10. | `sim/guard.py`, `sim/Guard.ps1`, `scripts/provision-range.sh`, `tests/test_guard_range.py` |
| Caldera cadence | One global cap: no team is attacked more often than `ceil(N x CALDERA_OP_MIN / CALDERA_PARALLEL_OPS)` minutes (defaults 2 and 4, so no change up to 10 teams), on top of the per-team pressure. First attacks are spread over one interval so teams do not fire together. Same formula in three places, tested to agree. At 300 teams the floor is 150 min. | `scripts/range-timing.sh` (`team_interval`, `team_offset`), `provision/caldera.sh`, `scripts/event-start.sh`, `tests/test_cadence.py` |
| Scoring load | Checks per round -> workers (`ceil(checks x 3 s / (60 s x 4 threads x 0.6))`, max 12); past 12 workers the round is lengthened in 30 s steps, no check is dropped. `deploy.sh` runs `docker compose up --scale worker=N` and writes `scale.env`. Model numbers: 300 mini teams = 1,800 checks = 12 workers and a 210 s round. **Whether the engine's own round setting follows `ROUND_SEC` is not wired: it is printed and recorded only.** | `scoring/scoring_load.py`, `scoring/deploy.sh`, `tests/test_scoring_load.py` |
| Provisioning batches | `scripts/provision-range.sh --batch N [--stagger S]`: at most N boxes at once (default 5), starts S seconds apart (default 1 when N is over 5). Every ssh goes through the one bastion, so N is also the cap on its new connections. The wait loop prunes finished jobs, so its cost is N per box, not boxes squared. | `scripts/provision-range.sh`, `tests/test_ssm_fanout.py` |
| SSM fan-out | Collector and coach capture send in chunks of 50 ids (SSM's limit), 0.5 s apart, retry throttling with back-off, read status once per chunk per poll and each box's output once; `describe_instances` is paginated; coach key installs are capped at 40 per cycle. About `N/50` sends + `N` output reads per cycle, never `N x polls`. | `scoring/overview/ssm_fanout.py`, `collector.py`, `coach_capture.py` |

Still a plan: the engine's round-time setting, pods or peering (stage 4), and every number above that says model.

## Live testing safety: the watchdog

Before any live build, start `nohup caffeinate -s scripts/range-watchdog.sh &` (default 150 minutes; the laptop must stay on and online). It runs on its own, with no other process needed: at the deadline, or if `.range-watchdog.fire` exists, it checks the account (126301120351 only), runs `scripts/range-down.sh` (3 tries), `scripts/check-leaks.sh --expect-down`, deletes `.range-selection.env`, writes `INCOMPLETE-LIVE-TEST.md`, appends a "LIVE TEST DID NOT FINISH" entry here (uncommitted) and notifies. Extend by writing a later epoch to `.range-watchdog.deadline`. Whoever runs the test keeps `.range-live-progress.md` current and, as the last step of a normal finish (after its own destroy and leak check), touches `.range-watchdog.done` and confirms the PID in `.range-watchdog.pid` has exited. Offline tests: `tests/test_range_watchdog.py` (dry run).

## Live check menu (everything owed; all at 6 teams or fewer, none run yet)

Prices are estimates from the hourly list prices in `scripts/range-cost.sh` (run it on the real selection before each build and trust it over these). A mini team is about $0.10/hour, a full team with Windows about $0.8 to $1/hour, the shared core (Kali, scoring, Caldera, bastion) about $0.5/hour; a build takes 30 to 50 minutes, a Windows build longer. Always destroy, `scripts/check-leaks.sh --expect-down`, delete `.range-selection.env`.

| # | Check | Proves | Teams | Range hours / $ | Needs on the laptop |
|---|---|---|---|---|---|
| 1 | Real WireGuard client into `10.208.x`, one team and the coach role (ssh only to scoring) | pools, routes, masquerade and the coach restriction from a real client | 2 mini | 0.3 h / <$0.2 | `wg`, sudo/root to bring up the tunnel |
| 2 | `range-vpn-add` live: add a peer, hand out spare configs, use one | add-peer path and spares really work | 2 mini | 0.3 h / <$0.2 | `wg` (sudo only for the tunnel) |
| 3 | Brokenness light and medium; the mail, mongo and team 2 boxes | snags apply and are fixable; mail and mongo boxes behave per team | 2 mini | 0.5 h / <$0.3 | none |
| 4 | Player-created-file umask case in an interactive shell | a file a player makes is logged and readable per team | 2 mini | 0.1 h / ~$0 | none |
| 5 | Stage 3 on a real range: guard marker written only past team 10, cadence and `--batch`, SSM chunking, `--scale worker` | the new offline pieces run on boxes. Past 10 teams cannot be tried at 6, so the marker is checked only as "absent at 2 to 6 teams" and its writing by a unit test; the guard on a team-11 address stays offline | 3 mini | 0.5 h / <$0.3 | none |
| 6 | Windows shadow control and the clean-build Windows logon fixes | Guacamole shadowing and the logon fixes on a fresh build | 1 full + 1 mini | 1.5 h / $2 to 3 | none |
| 7 | Several Kali boxes (`KALI_COUNT=3`, `VPN_RED_CLIENTS=4`): each `red<N>` login works on its own box only and the baked `kali` password does not; `redplayer` can reach box 2 and 3; Red VPN configs 1 to 4 connect and reach every Kali; one spectator tile per Kali with Red presence on the right one; `range-ssh.sh kali3`; then `range-vpn-add.sh --role red --count 2`: the two `red-late` configs connect, reach every Kali, and appear as Red on the spectator view. See [red-kali.md](red-kali.md) | 3 mini + 3 Kali | 0.7 h / <$0.4 | `wg`, sudo for the tunnel |
| 8 | Guard de-fingerprint, tier-2 on 2 boxes (web, mongo) of 2 mini teams, plus one Windows box: on each box the `.installed` note resolves, the splunk sudoers door runs the shared guard (`sudo -l -U splunk` shows the per-box path), the Caldera ability runs, the stop flag (`scripts/scenario-stop.sh`, from the laptop that built it) stops the helper within a cycle, deleting the root-owned guard makes the sample fail closed, and `grep -r range-implants /etc /usr/local /var` finds nothing on any Linux box. Windows (one fs box, tier-7): the staged `.range-staged/` script ran in user data, `C:\ProgramData` holds only the per-box directory (nothing named range-implants), a copy of the staged guard script runs and refuses without its settings file, and creating the flag file that `scripts/scenario-stop.sh` prints stops the trigger | the per-box names work end to end and the old fixed names are gone on Linux | 2 mini (+ 1 full for Windows) | 0.5 h / <$0.5 (+ ~$1) | the build laptop's `.range-implant-seed` |

**Order, fewest builds.** Build A (cheapest sufficient): 3 mini teams with 3 Kali boxes, the coach role, brokenness medium and the spare configs: checks 1, 2, 3, 4, 5, 7 in about 1.5 hours, about **$1 to $1.6** in range cost, roughly 30 to 45 turns of your usage (most of it waiting on the build). Build B (full): A plus one full team with Windows for check 6, about 3 hours, about **$4 to $6**, 55 to 75 turns. Skippable with least risk: check 4 (one shell setting, low blast radius, tested offline) and the light brokenness half of 3; check 6 only matters if Windows is used at the event. Check 7 can share the VPN client of check 1. Do not skip 1, 5 or 7 if Red will be larger than one person: nothing else shows a real client tunnel or the new code on a box.

## Live results: Build A (2026-12-08, 3 mini teams + 3 Kali, tier-2, coach on, brokenness medium; about 1 h of range time, destroyed afterwards)

| Check | Result |
|---|---|
| 1 Real WireGuard client, coach role | Server side verified: the coach config routes only to the scoring box and the bastion firewall allows that pool ssh to scoring only. **Owed:** a real tunnel (needs root on the laptop). |
| 2 `range-vpn-add` | Server side verified: `--team 2 --count 1` added a peer to the live interface and wg0.conf; spare configs exist. **Owed:** a real client using one. |
| 3 Brokenness medium | Applied on all 15 Linux boxes (log); snags seen on web@2 (proxy, hosts) and mongo@2 (timezone); the fixes worked. `apt update` still failed afterwards with "no Release file" on the focal repo (base image, not a snag). Light level not run. |
| 4 Player umask | Verified: interactive shell umask 0002, new file 664, session log written. |
| 5 Stage 3 | Marker absent at 3 teams, `scale.env` written (1 worker), 3 staggered Caldera timers. SSM chunking and `--batch` cannot be told apart at 3 teams: not shown. |
| 6 Windows | Skipped by decision. Still owed. |
| 7 Several Kali | Verified: `red1/2/3` log in on their own Kali only, the baked `kali` password is refused everywhere, 3 Kali tiles in the spectator state, `range-vpn-add --role red --count 2` added `red-late1/2` live. Red presence shown on the right Kali tile (a `red2` login on kali2 appeared as a Red session on kali2 after the 5 minute spectator delay, labelled "session 1 via jump box" rather than by user name); real Red tunnel owed. **Defect:** `VPN_RED_CLIENTS=4` built 3 Red configs. |
| 8 Guard de-fingerprint, Linux (web, mongo) | Verified: note file resolves, sudoers door runs the per-box shared guard, per-box names differ between boxes, no fixed names left, `scenario-stop.sh` writes each box's flag and `--resume` clears it, deleting the guard makes the door call fail (rival unit stays up). Not shown: the stop flag stopping a running helper (the helper exits at once while the clock is not started). Windows part skipped, still owed. |

Found live: the tier-2 Caldera ability file had been corrupted by an earlier edit (22,258 lines); restored, with a test. `scenario-stop.sh` printed "agent ... delete failed (Expecting value...)" for each Caldera agent (not investigated).

## Fixed after the Build A live run (offline; re-check live on the next build)

- **Red VPN count:** `VPN_RED_CLIENTS=4` built 3 configs because `range-up.sh` sourced the selection without exporting it, so provisioning fell back to its default of 3. It is exported now, and the count comes from `scripts/lib-vpn.sh` (`red_vpn_count`): the requested number up to the pool's 60, with a message if capped; empty means one per Kali box, at least 3. Tests: `tests/test_vpn_red_and_stop_agents.py`. **Live re-check:** build with `KALI_COUNT=3 VPN_RED_CLIENTS=4` and see `red1` to `red4`.
- **Stop script, Caldera agents:** "delete failed (Expecting value...)" was the script parsing the empty body of a successful `DELETE` as JSON, so the agents were most likely deleted. Success and 404 (already gone) are now silent; any other failure is still printed with its HTTP code. Tested against a fake Caldera. **Live re-check:** run `scripts/scenario-stop.sh` with agents connected and confirm the agents are gone from Caldera and no "delete failed" lines appear.

## Verified live (one range of 3 mini Blue teams, destroyed afterwards)

Stage 1 and 2 were built and checked once at 3 teams: every team could reach its own web box (22 and 80) and none could reach either other team's, in all six directions; Kali, the scoring box and the jump box reached every team; every team reached the scoring box on 443 and the internet through the shared NAT and route table (HTTP 200 from each); the live network ACLs held 6 rules per direction in the planned order; the VPN server had the team pools in 10.208.0.0/12 with the planned firewall chains and the coach pool limited to ssh to the scoring box; the jump box logins were limited to their own team; the coach tunnel login had stream-local forwarding off; an account created after provisioning got its own log through `mklog`. **Not verified:** a real WireGuard client tunnel (no root on the test machine), the umask and player-created-file case in a live shell, anything past 3 teams.

## Unverified without a live run

AWS limit behaviour and quotas, SSM throughput, real round time, TGW or peering routing, NAT under load, and everything at more
than 6 teams, which is never run live.

## AWS quota list to request before any large build

On-Demand Standard vCPUs (about 2,500 / 7,000), VPC subnets and security groups per VPC, network interfaces per region, NACL rules
(only if the constant-size NACL is not used), secondary CIDRs per VPC.
