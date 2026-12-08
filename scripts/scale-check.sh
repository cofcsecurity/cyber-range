#!/usr/bin/env bash
# OFFLINE scale check (docs/scale-plan.md, stage 0): how big does the Terraform plan get, and how long do the generators take, for N Blue
# teams. It works in a scratch COPY of the repo and never touches this checkout, creates no AWS resource and makes no AWS call:
# the AMI lookups are replaced by a fixed id, the provider skips credential checks, and the command is `terraform plan` only (no apply).
#   scripts/scale-check.sh 6 10 50 100          plan size and times for each team count (teams of 4 players, mini network)
#   NET=full scripts/scale-check.sh 6           full networks instead
# The cap (blue-teams-max.env) and the address ceiling apply in the copy exactly as in the repo, unless RAISE=1 lifts the cap there
# (the address ceiling still holds): that is how counts above the shipped cap are measured without a live range.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
[ $# -ge 1 ] || { sed -n 2,9p "$0" | sed 's/^# \{0,1\}//'; exit 2; }
NET="${NET:-mini}"; W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
rsync -a --exclude .git --exclude .teams --exclude 'terraform.tfstate*' --exclude handout --exclude docs --exclude tests --exclude vpn-configs --exclude .range-selection.env "$REPO/" "$W/"
cd "$W"
# scratch-only changes: no credentials, no AMI lookups
cat > zz_override.tf <<'T'
provider "aws" {
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
  access_key                  = "offline"
  secret_key                  = "offline"
}
T
grep -rl 'data\.aws_ami' --include='*.tf' . | while read -r f; do sed -i.bak -E 's/data\.aws_ami\.[a-zA-Z_-]+\.id/"ami-00000000"/g' "$f"; rm -f "$f.bak"; done
python3 - <<'P'
import re
open("images.tf", "w").write("")
s = open("scoring.tf").read(); open("scoring.tf", "w").write(re.sub(r'data "aws_ami" "scoring_ubuntu" \{.*?\n\}\n', '', s, flags=re.S))
P
export AWS_DEFAULT_REGION=us-east-1 AWS_EC2_METADATA_DISABLED=true
printf '%-8s %-10s %-10s %-12s %s\n' teams resources plan_s teams_gen_s result
for n in "$@"; do
  spec="$(python3 -c "print(','.join(['4:$NET'] * $n))")"
  [ "${RAISE:-0}" = 1 ] && sed -i.bak -E "s/^MAX_BLUE_TEAMS=.*/MAX_BLUE_TEAMS=$n/" blue-teams-max.env && rm -f blue-teams-max.env.bak
  rm -rf .teams
  t0=$(python3 -c 'import time;print(time.time())'); python3 scripts/range-teams.py "$spec" >/dev/null; t1=$(python3 -c 'import time;print(time.time())')
  TF_VAR_blue_teams="$spec" terraform plan -refresh=false -input=false -no-color -parallelism="${PAR:-10}" > plan.txt 2>&1 || true
  [ -z "${KEEP:-}" ] || cp plan.txt "$KEEP"   # KEEP=file: keep the last plan's text
  t2=$(python3 -c 'import time;print(time.time())')
  res="$(grep -m1 '^Plan:' plan.txt || true)"; [ -n "$res" ] || res="no plan: $(grep -m1 -A1 -i 'error' plan.txt | tr '\n' ' ' | cut -c1-120)"
  printf '%-8s %-10s %-10s %-12s %s\n' "$n" "$(echo "$res" | sed -n 's/^Plan: \([0-9]*\) to add.*/\1/p')" "$(python3 -c "print(round($t2-$t1,1))")" "$(python3 -c "print(round($t1-$t0,1))")" "$res"
done
