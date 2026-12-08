#!/usr/bin/env bash
# tier-4 "Attack Surface": unauthenticated Redis writes SSH key for mailadmin lockout.
# Organizer runs this from the repo root after base provisioning:
#   RANGE_SCENARIO=tier-4 setups/acme/scenarios/tier-4/apply.sh
# Idempotent. Only modifies mail box and Redis config.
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
SC="${RANGE_SCENARIO:-tier-4}"

# provision env (exported by scripts/provision-range.sh; defaults when run by hand)
DESTRUCTIVE="${ENABLE_DESTRUCTIVE:-0}"
LOCKOUT="${ENABLE_LOCKOUT:-0}"
REHITS="${ENABLE_REHITS:-0}"
REHIT_MIN="${REHIT_MIN:-30}"
SPREAD="${SPREAD:-hop}"

MAIL_IP="10.0.10.20"
CALDERA_IP="10.0.30.20"

# Wordlist for password guessing
WORDLIST="$STAGE/wordlist.txt"
cat > "$WORDLIST" <<'WORDLIST'
mailadmin-acme-2026
Password1
Acme2026!
Acme2026
admin123
Password123!
Password123
welcome1
iloveyou
dragon
master1
sunshine
ashley
bailey
shadow1
123456789
letmein
monkey
abc123
PASSWORD
acme
Acme123!
Acme2025
mailadmin
mailadmin-2026
mailadmin-acme
acme-mailadmin
mailadmin-acme-2025
WORDLIST

# SSH key for Red (staged on caldera)
REDIS_PUBKEY="ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQDredteam1234567890abcdefghijklmnopqrstuvwxyz RedTeam@Kali"
REDIS_PRIVKEY="$STAGE/redis_key"
ssh-keygen -t rsa -b 2048 -f "$REDIS_PRIVKEY" -N "" -C "RedTeam@Kali" >/dev/null 2>&1
RED_PUBKEY=$(cat "${REDIS_PRIVKEY}.pub")

# --- mail (10.0.10.20) ---
echo "[tier-4] mail ($MAIL_IP): configuring Redis without auth and planting SSH key"

# Stage files
cp "$WORDLIST" "$STAGE/wordlist.txt"
cp "$REDIS_PRIVKEY" "$STAGE/redis_key"
cp "$STAGE/redis_key.pub" "$STAGE/redis_key.pub"
. scripts/implant-lib.sh; impl_load "$(impl_box_of_ip "$MAIL_IP")" tier-4   # this box's names for the deployed guard (docs/organizers/implant-names.md)
impl_stage_guard "$STAGE"

COPYFILE_DISABLE=1 tar --no-xattrs -C "$STAGE" -cf - . | \
  bxin "$MAIL_IP" ubuntu 'umask 022; rm -rf /tmp/tier4 && mkdir -p /tmp/tier4 && tar -xf - -C /tmp/tier4'

bxin "$MAIL_IP" ubuntu "sudo install -d -m 700 /home/mailadmin/.ssh
echo '$RED_PUBKEY' | sudo tee /home/mailadmin/.ssh/authorized_keys >/dev/null
sudo chown mailadmin:mailadmin /home/mailadmin/.ssh /home/mailadmin/.ssh/authorized_keys
sudo chmod 700 /home/mailadmin/.ssh
sudo chmod 600 /home/mailadmin/.ssh/authorized_keys"

# Configure Redis without authentication
bxin "$MAIL_IP" ubuntu "sudo sed -i 's/^bind 127.0.0.1/bind 0.0.0.0/' /etc/redis/redis.conf
sudo sed -i 's/^# requirepass/requirepass/' /etc/redis/redis.conf
sudo sed -i 's/^requirepass .*/# requirepass disabled for scenario/' /etc/redis/redis.conf
sudo systemctl restart redis-server
sudo systemctl enable redis-server"

# the settings file, then the shared guard install, group and journal under this box's names
printf 'DESTRUCTIVE=%s\nLOCKOUT=%s\nREHITS=%s\nREHIT_MIN=%s\nSPREAD=%s\n' \
    "$DESTRUCTIVE" "$LOCKOUT" "$REHITS" "$REHIT_MIN" "$SPREAD" > "$STAGE/g.env"
COPYFILE_DISABLE=1 tar --no-xattrs -C "$STAGE" -cf - g.env | bxin "$MAIL_IP" ubuntu 'tar -xf - -C /tmp/tier4'
STAGE_DIR=/tmp/tier4
bx "$MAIL_IP" "$(impl_infra_script)"

# Copy wordlist to caldera for Kali attacks
echo "[tier-4] copying wordlist to caldera for password guessing"
COPYFILE_DISABLE=1 tar --no-xattrs -C "$STAGE" -cf - wordlist.txt | \
  bxin "$CALDERA_IP" ubuntu 'tar -xf - -C /tmp && sudo install -m 600 /tmp/wordlist.txt /opt/caldera/red-packet/wordlist.txt && rm -f /tmp/wordlist.txt'

# SSH key for caldera
echo "[tier-4] copying SSH key to caldera for lateral movement"
COPYFILE_DISABLE=1 tar --no-xattrs -C "$STAGE" -cf - redis_key | \
  bxin "$CALDERA_IP" ubuntu 'tar -xf - -C /tmp && sudo install -m 600 /tmp/redis_key /opt/caldera/red-packet/redis_key && rm -f /tmp/redis_key'

echo "[tier-4] done: Redis configured without auth on 0.0.0.0:6379; SSH key planted for mailadmin"
echo "        Wordlist and SSH key copied to caldera /opt/caldera/red-packet/"
