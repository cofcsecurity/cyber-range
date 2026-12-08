# Scaling to hundreds of Blue teams: PLAN, stages 0-1 partly built offline only

Status: stage 2's VPN pools and parallel per-team handouts too (see below); stage 0 (`scripts/scale-check.sh`, an offline plan-size harness) and the Terraform part of stage 1 (address plan past 10 teams, one shared route table, constant-size NACLs, secondary CIDR blocks) are written and checked **offline only** (`terraform plan` in a scratch copy, tests); nothing has been applied or tested live. Everything else below is still a plan. Today the range supports 1 to 10 teams (see [multi-team.md](multi-team.md)), and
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
| 3 | Scoring and spectator scaling, batch provisioning | 2 to 3 days | live test within the 6-team rule | medium |
| 4 | Pods, peering or TGW, sharded scorer | 3 to 5 days | two small pods | high |

Stage 4 only if more than about 100 teams are really needed.

## Verified live (one range of 3 mini Blue teams, destroyed afterwards)

Stage 1 and 2 were built and checked once at 3 teams: every team could reach its own web box (22 and 80) and none could reach either other team's, in all six directions; Kali, the scoring box and the jump box reached every team; every team reached the scoring box on 443 and the internet through the shared NAT and route table (HTTP 200 from each); the live network ACLs held 6 rules per direction in the planned order; the VPN server had the team pools in 10.208.0.0/12 with the planned firewall chains and the coach pool limited to ssh to the scoring box; the jump box logins were limited to their own team; the coach tunnel login had stream-local forwarding off; an account created after provisioning got its own log through `mklog`. **Not verified:** a real WireGuard client tunnel (no root on the test machine), the umask and player-created-file case in a live shell, anything past 3 teams.

## Unverified without a live run

AWS limit behaviour and quotas, SSM throughput, real round time, TGW or peering routing, NAT under load, and everything at more
than 6 teams, which is never run live.

## AWS quota list to request before any large build

On-Demand Standard vCPUs (about 2,500 / 7,000), VPC subnets and security groups per VPC, network interfaces per region, NACL rules
(only if the constant-size NACL is not used), secondary CIDRs per VPC.
