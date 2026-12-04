#!/usr/bin/env bash
# Compare month-to-date AWS spend (and a straight-line projection) with a budget. Read-only.
#   MONTHLY_BUDGET=200 ./scripts/cost-check.sh
# Exits 1 if the projected month total exceeds MONTHLY_BUDGET. Needs Cost Explorer (ce:GetCostAndUsage).
set -uo pipefail

export AWS_PAGER=""
MONTHLY_BUDGET="${MONTHLY_BUDGET:-200}"

python3 - "$MONTHLY_BUDGET" <<'PY'
import calendar, datetime as d, json, subprocess, sys
budget = float(sys.argv[1])
today = d.date.today()
if today.day == 1:
    print("First of the month: no month-to-date data yet, skipping."); sys.exit(0)
start, end = today.replace(day=1), today  # End is exclusive: through yesterday
def ce(group=None):
    cmd = ["aws","ce","get-cost-and-usage","--time-period",f"Start={start},End={end}",
           "--granularity","MONTHLY","--metrics","UnblendedCost","--output","json"]
    if group: cmd += ["--group-by", f"Type=DIMENSION,Key={group}"]
    return json.loads(subprocess.run(cmd, check=True, capture_output=True, text=True).stdout)["ResultsByTime"][0]
total = float(ce()["Total"]["UnblendedCost"]["Amount"])
days_elapsed = (end - start).days
days_in_month = calendar.monthrange(today.year, today.month)[1]
projected = total / days_elapsed * days_in_month
print(f"Month to date ({start} to {end - d.timedelta(days=1)}): ${total:,.2f}")
print(f"Projected for {today:%B}: ${projected:,.2f}   budget: ${budget:,.2f}")
print("Top usage types so far:")
groups = sorted(ce("USAGE_TYPE")["Groups"], key=lambda g: -float(g["Metrics"]["UnblendedCost"]["Amount"]))[:8]
for g in groups: print(f"  {float(g['Metrics']['UnblendedCost']['Amount']):9.2f}  {g['Keys'][0]}")
if projected > budget:
    print("OVER BUDGET: projected spend exceeds the monthly budget."); sys.exit(1)
print("Within budget.")
PY
