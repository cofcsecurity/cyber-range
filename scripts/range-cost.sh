#!/usr/bin/env bash
# What will this selection cost? An estimate from the saved selection (or the flags below):
# every box that would be built, its hourly price, and a total for the build plus the practice.
#
#   scripts/range-cost.sh                  the saved selection (.range-selection.env)
#   scripts/range-cost.sh --brief          one line (the selector shows it)
#   scripts/range-cost.sh --hours 6        total for 6 hours instead of build + practice
# Prices: us-east-1 on-demand list prices, Linux and Windows (licence included), Dec 2026.
# They are approximate and change; scripts/cost-check.sh compares your real month-to-date bill.
# Not counted: data transfer beyond ~1 GB, Security Onion (runs on-prem), your own time.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
[ -z "${RANGE_COST_ENV:-}" ] && [ -f "$REPO/.range-selection.env" ] && { set -a; . "$REPO/.range-selection.env"; set +a; }
BRIEF=0; HOURS=""
while [ $# -gt 0 ]; do case "$1" in --brief) BRIEF=1;; --hours) HOURS="$2"; shift;; -h|--help) sed -n 2,10p "$0"; exit 0;; *) echo "unknown option: $1" >&2; exit 2;; esac; shift; done
REPO_DIR="$REPO" python3 - "$BRIEF" "$HOURS" <<'PY'
import os, sys
brief, hours_arg = sys.argv[1] == "1", sys.argv[2]
e = lambda k, d="1": os.environ.get(k, d) not in ("0", "")
# name: (instance, $/h instance, GB root volume, group)
P = {"t3.micro": .0104, "t3.small": .0208, "t3.medium": .0416, "t2.micro": .0116, "t2.medium": .0464, "t3.large": .0832,
     "w.t3.small": .0392, "w.t3.medium": .0784}
BOXES = [  # name, type, GB, group (None = always built)
    ("bastion", "t2.medium", 20, None), ("dns", "t3.micro", 8, None), ("web", "t3.micro", 8, None),
    ("mysql", "t3.micro", 8, None), ("samba", "t3.micro", 10, None), ("mongo", "t3.micro", 8, None),
    ("mail", "t3.small", 10, None),
    ("dc", "w.t3.medium", 40, "ENABLE_WINDOWS"), ("fs", "w.t3.small", 40, "ENABLE_WINDOWS"),
    ("ws1", "w.t3.small", 40, "ENABLE_WINDOWS"), ("ws2", "w.t3.small", 40, "ENABLE_WINDOWS"),
    ("caldera", "t3.medium", 30, "CALDERA_BOX"), ("scoring", "t3.medium", 20, "ENABLE_SCORING"),
    ("kali", "t2.micro", 30, "ENABLE_KALI"),
]
caldera_box = e("ENABLE_CALDERA") or e("ENABLE_DESTRUCTIVE", "0")
# Blue teams (docs/multi-team.md): BLUE_TEAMS = "players:network,..." (empty = one full team of 8). The Blue boxes above are
# one team's; every further team adds its own set, only the boxes its network has.
BLUE = ("dns", "web", "mysql", "samba", "mail", "mongo", "dc", "fs", "ws1", "ws2")
MISSING = {"full": set(), "standard": {"fs", "ws2"}, "mini": {"samba", "dc", "fs", "ws1", "ws2"}}
teams = []
for part in [s.strip() for s in os.environ.get("BLUE_TEAMS", "").split(",") if s.strip()] or ["8:full"]:
    ppl, _, net = part.partition(":"); teams.append((int(ppl or 8), net or "full"))
# the cap lives in blue-teams-max.env (an intentional safety net): say so here rather than quoting a number of our own
try:
    import re as _re
    _cap = int(_re.search(r"^MAX_BLUE_TEAMS=(\d+)", open(os.path.join(os.environ.get("REPO_DIR", "."), "blue-teams-max.env")).read(), _re.M).group(1))
    if len(teams) > _cap: print("NOTE: %d Blue teams is over the cap of %d in blue-teams-max.env; Terraform will refuse this range (docs/multi-team.md, Raising the cap)." % (len(teams), _cap), file=sys.stderr)
except (OSError, AttributeError, ValueError): pass
def has(net, box): return box not in MISSING.get(net, set()) and (box not in ("dc", "fs", "ws1", "ws2") or e("ENABLE_WINDOWS"))
rows, tot, team_h = [], 0.0, {}
try: kali_n = max(0, int(os.environ.get("KALI_COUNT", "1") or 1))   # docs/red-kali.md: N Kali boxes of KALI_TYPE (default t2.micro, 1 box)
except ValueError: kali_n = 1
kali_typ = os.environ.get("KALI_TYPE", "t2.micro") or "t2.micro"
if kali_typ not in P: kali_typ = "t2.micro"
try:
    import re as _re2
    _kc = int(_re2.search(r"^MAX_KALI=(\d+)", open(os.path.join(os.environ.get("REPO_DIR", "."), "kali-max.env")).read(), _re2.M).group(1))
    if kali_n > _kc: print("NOTE: %d Kali boxes is over the cap of %d in kali-max.env; Terraform will refuse this range (docs/red-kali.md, Raising the Kali cap)." % (kali_n, _kc), file=sys.stderr)
except (OSError, AttributeError, ValueError): pass
for name, typ, gb, grp in BOXES:
    on = True if grp is None else (caldera_box if grp == "CALDERA_BOX" else e(grp))
    if not on: continue
    if name == "kali":
        for n in range(1, kali_n + 1):
            h = P[kali_typ] + gb * 0.08 / 730
            rows.append(("kali" + (" %d" % n if n > 1 else ""), kali_typ, h)); tot += h
        continue
    for k, (ppl, net) in enumerate(teams, 1):
        if name in BLUE:
            if not has(net, name): continue
        elif k > 1: break
        h = P[typ] + gb * 0.08 / 730            # instance + gp3 volume
        label = name + (" (team %d)" % k if k > 1 else "")
        rows.append((label, typ.replace("w.", "") + (" (Windows)" if typ.startswith("w.") else ""), h)); tot += h
        if name in BLUE: team_h[k] = team_h.get(k, 0.0) + h
extra = [("NAT gateway", .045), ("public addresses", .005 * (3 if e("ENABLE_SCORING") else 2))]
for n, h in extra: rows.append((n, "", h)); tot += h
practice = float(os.environ.get("PRACTICE_MIN", "120") or 120) / 60
# the build: terraform + provisioning is mostly waiting; Caldera's image and Windows boot are the long parts
build = 0.5 + (0.2 if e("ENABLE_CALDERA") else 0) + (0.15 if e("ENABLE_WINDOWS") else 0)
hours = float(hours_arg) if hours_arg else build + practice
nat_data = 0.05                              # ~1 GB through the NAT gateway
total = tot * hours + nat_data
def pressure(k):   # boxes per player against a full network of 8 (1.00); see docs/multi-team.md
    ppl, net = teams[k - 1]; n = sum(1 for b in BLUE if has(net, b))
    return (n / max(ppl, 1)) / (10 / 8)
def level(p): return "Easy" if p < 0.8 else "Even" if p <= 1.25 else "Hard"
def cadence(p): return int(float(os.environ.get("CALDERA_ATTACK_INTERVAL_MIN", "20")) / min(2, max(0.5, p)) + 0.5)
if brief and len(teams) > 1:
    print("Estimated cost: about $%.2f for %d Blue teams (%s)" % (tot * ((float(hours_arg) if hours_arg else 0.5 + (0.2 if e("ENABLE_CALDERA") else 0) + (0.15 if e("ENABLE_WINDOWS") else 0) + practice)) + 0.05, len(teams),
          ", ".join("%d players %s %s" % (p, n, level(pressure(i))) for i, (p, n) in enumerate(teams, 1))))
    sys.exit(0)
if brief:
    print("Estimated cost: about $%.2f (%d boxes, $%.2f/hour, %.1f h = %.1f h build + %.1f h practice). Destroy the range when done: scripts/range-down.sh" %
          (total, len(rows) - len(extra), tot, hours, build, practice) if not hours_arg else
          "Estimated cost: about $%.2f for %.1f h ($%.2f/hour)" % (total, hours, tot))
    sys.exit(0)
print("%-18s %-22s %s" % ("what", "type", "$/hour"))
for n, t, h in rows: print("%-18s %-22s %.4f" % (n, t, h))
print("%-18s %-22s %.4f" % ("TOTAL", "", tot))
if len(teams) > 1 or os.environ.get("BLUE_TEAMS"):
    print(); print("%-8s %-8s %-9s %-6s %-9s %-10s %-9s %s" % ("team", "players", "network", "boxes", "$/hour", "load/person", "level", "attack every"))
    for k, (ppl, net) in enumerate(teams, 1):
        p = pressure(k); print("%-8s %-8d %-9s %-6d %-9.3f %-10.2f %-9s %d min" % ("Blue" + ("" if k == 1 else str(k)), ppl, net, sum(1 for b in BLUE if has(net, b)), team_h.get(k, 0), p, level(p), cadence(p)))
    print("load/person = boxes per player against a full network of 8 players (1.00). Red attacks a smaller or lighter team less often.")
print()
print("Build ~%.1f h + practice %.1f h = %.1f h  ->  about $%.2f" % (build, practice, hours, total))
print("Left running a full day: about $%.2f.  Stopped (scripts/range-pause.sh): disks, NAT and addresses only, about $%.2f/hour." % (tot * 24 + nat_data,
      sum(r[2] for r in rows if r[0] in ("NAT gateway", "public addresses")) + sum(g * .08 / 730 for _, _, g, grp in BOXES if (True if grp is None else (caldera_box if grp == "CALDERA_BOX" else e(grp))))))
off = [n for n, _, _, g in BOXES if g and not (caldera_box if g == "CALDERA_BOX" else e(g))]
if off: print("Not built (saving money): " + ", ".join(off))
print("Estimate from list prices; see scripts/cost-check.sh for your actual month-to-date spend.")
PY
