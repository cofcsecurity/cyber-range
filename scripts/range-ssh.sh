#!/usr/bin/env bash
# SSH to any range box through the bastion: no VPN needed. For quick practice.
#
#   scripts/range-ssh.sh                   list boxes
#   scripts/range-ssh.sh web               shell on the web box
#   scripts/range-ssh.sh web -L 8080:10.0.10.10:80
#                                          port-forward (then browse http://localhost:8080)
#   scripts/range-ssh.sh caldera -L 8888:localhost:8888
#                                          Caldera UI at http://localhost:8888
#   scripts/range-ssh.sh web 'cmd ...'     run one command
#   scripts/range-ssh.sh web@2             the web box of Blue team 2 (any Blue box: <box>@<team>; docs/multi-team.md)
#
# Env: SSH_KEY (default ~/Documents/range.pem), BASTION_HOST (default: terraform output).
set -euo pipefail
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"; cd "$REPO_DIR"
KEY="${SSH_KEY:-$HOME/Documents/range.pem}"
# name ip user
BOXES="bastion - ubuntu
dns 10.0.10.5 admin
web 10.0.10.10 ubuntu
mysql 10.0.10.20 ec2-user
samba 10.0.10.30 ec2-user
mail 10.0.10.40 ubuntu
mongo 10.0.10.80 ubuntu
kali 10.0.30.10 kali
$(for n in $(awk -v m="$(sed -n 's/^MAX_KALI=\([0-9]*\).*/\1/p' "$REPO_DIR/kali-max.env")" 'BEGIN{for(i=2;i<=m;i++)print i}'); do echo "kali$n 10.0.30.$((9 + n)) kali"; done)
caldera 10.0.30.20 ubuntu
scoring - ubuntu"
if [ $# -eq 0 ]; then echo "boxes:"; echo "$BOXES" | awk '{printf "  %-8s %s\n",$1,($2=="-"?"":$2)}'; exit 0; fi
NAME="$1"; shift
TEAM=1; case "$NAME" in *@[0-9]*) TEAM="${NAME#*@}"; NAME="${NAME%@*}";; esac
ROW="$(echo "$BOXES" | awk -v n="$NAME" '$1==n')"
[ -n "$ROW" ] || { echo "unknown box '$NAME' (run with no args to list)" >&2; exit 1; }
read -r _ IP USER <<<"$ROW"
[ "$TEAM" != 1 ] && IP="${IP/10.0.10./$(. "$(dirname "$0")/lib-teams.sh"; team_prefix "$TEAM").}"   # Blue team k's copy of the box
[ -f "$KEY" ] || { echo "SSH key not found: $KEY (set SSH_KEY)" >&2; exit 1; }
BASTION="${BASTION_HOST:-$(terraform output -raw bastion_public_ip)}"
[ "$NAME" = scoring ] && IP="$(terraform output -raw scoring_private_ip)"
KH=/dev/null   # rebuilds reuse IPs with new host keys
COMMON=(-i "$KEY" -o IdentitiesOnly=yes -o UserKnownHostsFile=$KH -o StrictHostKeyChecking=no -o LogLevel=ERROR)
if [ "$NAME" = bastion ]; then exec ssh "${COMMON[@]}" "$USER@$BASTION" "$@"; fi
exec ssh "${COMMON[@]}" -o "ProxyCommand=ssh ${COMMON[*]} -W %h:%p ubuntu@$BASTION" "$USER@$IP" "$@"
