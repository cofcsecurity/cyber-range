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
python3 - "$BRIEF" "$HOURS" <<'PY'
import os, sys
brief, hours_arg = sys.argv[1] == "1", sys.argv[2]
e = lambda k, d="1": os.environ.get(k, d) not in ("0", "")
# name: (instance, $/h instance, GB root volume, group)
P = {"t3.micro": .0104, "t3.small": .0208, "t3.medium": .0416, "t2.micro": .0116, "t2.medium": .0464,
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
rows, tot = [], 0.0
for name, typ, gb, grp in BOXES:
    on = True if grp is None else (caldera_box if grp == "CALDERA_BOX" else e(grp))
    if not on: continue
    h = P[typ] + gb * 0.08 / 730            # instance + gp3 volume
    rows.append((name, typ.replace("w.", "") + (" (Windows)" if typ.startswith("w.") else ""), h)); tot += h
extra = [("NAT gateway", .045), ("public addresses", .005 * (3 if e("ENABLE_SCORING") else 2))]
for n, h in extra: rows.append((n, "", h)); tot += h
practice = float(os.environ.get("PRACTICE_MIN", "120") or 120) / 60
# the build: terraform + provisioning is mostly waiting; Caldera's image and Windows boot are the long parts
build = 0.5 + (0.2 if e("ENABLE_CALDERA") else 0) + (0.15 if e("ENABLE_WINDOWS") else 0)
hours = float(hours_arg) if hours_arg else build + practice
nat_data = 0.05                              # ~1 GB through the NAT gateway
total = tot * hours + nat_data
if brief:
    print("Estimated cost: about $%.2f (%d boxes, $%.2f/hour, %.1f h = %.1f h build + %.1f h practice). Destroy the range when done: scripts/range-down.sh" %
          (total, len(rows) - len(extra), tot, hours, build, practice) if not hours_arg else
          "Estimated cost: about $%.2f for %.1f h ($%.2f/hour)" % (total, hours, tot))
    sys.exit(0)
print("%-18s %-22s %s" % ("what", "type", "$/hour"))
for n, t, h in rows: print("%-18s %-22s %.4f" % (n, t, h))
print("%-18s %-22s %.4f" % ("TOTAL", "", tot))
print()
print("Build ~%.1f h + practice %.1f h = %.1f h  ->  about $%.2f" % (build, practice, hours, total))
print("Left running a full day: about $%.2f.  Stopped (scripts/range-pause.sh): disks, NAT and addresses only, about $%.2f/hour." % (tot * 24 + nat_data,
      sum(r[2] for r in rows if r[0] in ("NAT gateway", "public addresses")) + sum(g * .08 / 730 for _, _, g, grp in BOXES if (True if grp is None else (caldera_box if grp == "CALDERA_BOX" else e(grp))))))
off = [n for n, _, _, g in BOXES if g and not (caldera_box if g == "CALDERA_BOX" else e(g))]
if off: print("Not built (saving money): " + ", ".join(off))
print("Estimate from list prices; see scripts/cost-check.sh for your actual month-to-date spend.")
PY
