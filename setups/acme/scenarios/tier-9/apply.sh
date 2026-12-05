#!/usr/bin/env bash
# tier-9 "Free Anvils": plant the kworker-helper CPU burner on web + mongo.
# Organizer runs this from the repo root after base provisioning:
#   RANGE_SCENARIO=tier-9 setups/acme/scenarios/tier-9/apply.sh
# Idempotent; safe to re-run. Boxes are reached over the bastion, the same
# way scripts/range-ssh.sh and scripts/provision-range.sh do.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/../../../.." && pwd)"
cd "$REPO"
KEY="${SSH_KEY:-$HOME/Documents/range.pem}"
[ -f "$KEY" ] || { echo "SSH key not found: $KEY (set SSH_KEY)" >&2; exit 1; }
BASTION="${BASTION_HOST:-$(terraform output -raw bastion_public_ip 2>/dev/null)}"
[ -n "$BASTION" ] || { echo "no bastion IP: set BASTION_HOST or run terraform output first" >&2; exit 1; }
KH="$(mktemp)"; STAGE="$(mktemp -d)"; MUXD="$(mktemp -d)"
trap 'rm -rf "$KH" "$STAGE" "$MUXD"' EXIT
OPTS=(-i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=10
      -o UserKnownHostsFile="$KH" -o StrictHostKeyChecking=no -o LogLevel=ERROR)
PROXY="ssh -i $KEY -o IdentitiesOnly=yes -o UserKnownHostsFile=$KH -o StrictHostKeyChecking=no -o LogLevel=ERROR -o ControlMaster=auto -o ControlPersist=900 -o ControlPath=$MUXD/mux -W %h:%p ubuntu@$BASTION"
bx()   { local ip=$1; shift; ssh -n "${OPTS[@]}" -o "ProxyCommand=$PROXY" "ubuntu@$ip" "$@"; }
bxin() { local ip=$1; shift; ssh    "${OPTS[@]}" -o "ProxyCommand=$PROXY" "ubuntu@$ip" "$@"; }

cp setups/acme/scenarios/tier-9/sim/kworker_helper.py "$STAGE/"
cp sim/guard.py "$STAGE/"

for pair in "web 10.0.10.10" "mongo 10.0.10.80"; do
  set -- $pair; name=$1; ip=$2
  echo "[tier-9] planting on $name ($ip)"
  COPYFILE_DISABLE=1 tar --no-xattrs -C "$STAGE" -cf - . | \
    bxin "$ip" 'umask 022; rm -rf /tmp/tier9-stage && mkdir -p /tmp/tier9-stage && tar -xf - -C /tmp/tier9-stage'
  bx "$ip" 'sudo install -d -m 755 /usr/local/lib/kworker-helper
            sudo install -m 755 /tmp/tier9-stage/kworker_helper.py /usr/local/lib/kworker-helper/kworker_helper.py
            sudo install -m 644 /tmp/tier9-stage/guard.py /usr/local/lib/kworker-helper/guard.py
            [ -f /usr/local/lib/kworker-helper/helper.env ] || printf "PERCENT=80\n" | sudo tee /usr/local/lib/kworker-helper/helper.env >/dev/null
            sudo touch /usr/local/lib/kworker-helper/.installed
            sudo rm -rf /tmp/tier9-stage
            id -u kworker >/dev/null 2>&1 || sudo useradd -r -s /usr/sbin/nologin -d /nonexistent kworker
            sudo tee /etc/systemd/system/kworker-helper.service >/dev/null <<"UNIT"
[Unit]
Description=kworker helper
After=network.target

[Service]
User=kworker
ExecStart=/usr/bin/python3 /usr/local/lib/kworker-helper/kworker_helper.py
Restart=no

[Install]
WantedBy=multi-user.target
UNIT
            sudo systemctl daemon-reload
            sudo systemctl enable kworker-helper.service >/dev/null 2>&1 || true
            sudo systemctl stop kworker-helper.service >/dev/null 2>&1 || true
            printf "* * * * * pgrep -x kworker-helper >/dev/null 2>&1 || /usr/bin/python3 /usr/local/lib/kworker-helper/kworker_helper.py\n" | sudo crontab -u kworker -
            if id -u splunk >/dev/null 2>&1; then
              printf "splunk ALL=(root) NOPASSWD: /usr/bin/systemctl start kworker-helper.service\n" | sudo tee /etc/sudoers.d/range-scenario >/dev/null
              sudo chmod 440 /etc/sudoers.d/range-scenario
              sudo visudo -cf /etc/sudoers.d/range-scenario >/dev/null
            else
              echo "  note: no splunk user (ENABLE_BEACONS off?) - sudoers drop-in skipped"
            fi'
done
echo "[tier-9] done: unit enabled but STOPPED on web+mongo; the Caldera 'Free Anvils' profile (or scripts/caldera-attack.sh run \"Free Anvils\") starts it"