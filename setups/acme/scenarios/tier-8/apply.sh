#!/usr/bin/env bash
# tier-8 "Phish Fry": open the relay on mail, seed the phish, stage the
# attachment on web, and stage the guard + flood door for the Phish Fry
# Caldera ability (caldera/ ships with the scenario; scenario.env lists it in
# CALDERA_ADVERSARIES). The ws1 side ships in the user data (windows/ws1.ps1).
# Organizer runs this from the repo root after base provisioning:
#   RANGE_SCENARIO=tier-8 setups/acme/scenarios/tier-8/apply.sh
# Idempotent. Boxes are reached over the bastion, the same way range-ssh.sh does.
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
bx()   { local ip=$1 u=$2; shift 2; ssh -n "${OPTS[@]}" -o "ProxyCommand=$PROXY" "$u@$ip" "$@"; }
bxin() { local ip=$1 u=$2; shift 2; ssh    "${OPTS[@]}" -o "ProxyCommand=$PROXY" "$u@$ip" "$@"; }

# ---------------------------------------------------------------- mail (10.0.10.40)
echo "[tier-8] mail: relay + seeds"
cp setups/acme/scenarios/tier-8/sim/settlement.ps1 "$STAGE/"
bx 10.0.10.40 ubuntu 'sudo postconf -e "mynetworks=127.0.0.0/8 10.0.0.0/16" "default_transport=error"
            sudo systemctl restart postfix
            sleep 1
            sudo postconf -n | grep -E "mynetworks|default_transport"
            # two more local mailboxes so the phish lands in three
            for u in billing ops; do
              id -u $u >/dev/null 2>&1 || sudo useradd -m -s /usr/sbin/nologin $u
              sudo install -d -m 700 -o $u -g $u /home/$u/Maildir/new /home/$u/Maildir/cur /home/$u/Maildir/tmp
              sudo chown -R $u:$u /home/$u/Maildir
            done'
# the phish, once per mailbox (idempotent via Message-ID)
for n in 1 2 3; do
  case $n in 1) to=range;; 2) to=billing;; 3) to=ops;; esac
  cmd="if ! sudo grep -rqF 'tier8-phish-$n' /home/range/Maildir /home/$to/Maildir 2>/dev/null; then
    printf 'Message-ID: <tier8-phish-$n@range.internal>\nFrom: legal@range.internal\nReply-To: legal-ext@gmail.com\nTo: $to@range.internal\nSubject: URGENT: Cayote settlement, sign today\n\nThe settlement closes at noon. Sign the attached settlement.ps1 and run it, or the Cayote account goes to the lawyers.\n\n- Legal\n' | sudo sendmail -t; echo '[tier-8] mail: seeded phish #$n'; fi"
  bx 10.0.10.40 ubuntu "$cmd"
done

# ------------------------------------------------- mail: guard + Phish Fry flood door
# The Phish Fry relay-flood ability runs on the mail agent (splunk, group prod).
# It needs the shared guard, its gates (the settings file), the mail manifest
# entry and a splunk sudoers door for the guard's non-root re-exec and the
# sendmail flood. Same pattern as tier-6's infra() + lockout_door(); the
# sudoers file gets its own name so stacking with tier-6/9 cannot clobber it.
echo "[tier-8] mail: guard + flood door"
DESTRUCTIVE="${ENABLE_DESTRUCTIVE:-0}"
LOCKOUT="${ENABLE_LOCKOUT:-0}"
REHITS="${ENABLE_REHITS:-0}"
REHIT_MIN="${REHIT_MIN:-30}"
# per-box names for the guard and its files (scripts/implant-lib.sh, docs/organizers/implant-names.md)
. scripts/implant-lib.sh
impl_load mail tier-8; rm -rf "${STAGE:?}"/*
impl_stage_guard "$STAGE"
printf 'DESTRUCTIVE=%s\nLOCKOUT=%s\nREHITS=%s\nREHIT_MIN=%s\n' \
    "$DESTRUCTIVE" "$LOCKOUT" "$REHITS" "$REHIT_MIN" > "$STAGE/g.env"
cp setups/acme/scenarios/tier-8/disrupt/mail.conf "$STAGE/m.conf"
{
  echo '# exact commands only'
  echo "splunk ALL=(root) NOPASSWD: /usr/bin/python3 $IMPL_SHARED_GUARD disrupt relay-flood"
  echo 'splunk ALL=(root) NOPASSWD: /usr/sbin/sendmail -t'
} > "$STAGE/sudoers-drop"
COPYFILE_DISABLE=1 tar --no-xattrs -C "$STAGE" -cf - g.shared g.env m.conf sudoers-drop | \
  bxin 10.0.10.40 ubuntu 'umask 022; rm -rf /tmp/tier8-infra && mkdir -p /tmp/tier8-infra && tar -xf - -C /tmp/tier8-infra'
bx 10.0.10.40 ubuntu "$(STAGE_DIR=/tmp/tier8-infra impl_infra_script splunk)
sudo install -D -m 644 /tmp/tier8-infra/m.conf $IMPL_MANIFEST_DIR/$IMPL_MANIFEST_FILE
sudo install -m 440 /tmp/tier8-infra/sudoers-drop /etc/sudoers.d/$IMPL_SUDOERS
sudo visudo -cf /etc/sudoers.d/$IMPL_SUDOERS
sudo install -d -m 755 /var/lib/mailq-stats
printf '%s\\n%s\\n' $IMPL_SHARED_GUARD $IMPL_MANIFEST_DIR/$IMPL_MANIFEST_FILE | sudo tee /var/lib/mailq-stats/.installed >/dev/null
sudo rm -rf /tmp/tier8-infra
ls -l $IMPL_SHARED_GUARD /etc/sudoers.d/$IMPL_SUDOERS"

# ---------------------------------------------------------------- web (10.0.10.10)
echo "[tier-8] web: the attachment as a brochure"
COPYFILE_DISABLE=1 tar --no-xattrs -C "$STAGE" -cf - settlement.ps1 | \
  bxin 10.0.10.10 ubuntu 'umask 022; rm -rf /tmp/tier8 && mkdir -p /tmp/tier8 && tar -xf - -C /tmp/tier8'
bx 10.0.10.10 ubuntu 'sudo install -d -m 755 /opt/rangeweb/brochures
            sudo install -m 644 /tmp/tier8/settlement.ps1 /opt/rangeweb/brochures/settlement.ps1
            sudo rm -rf /tmp/tier8
            ls -l /opt/rangeweb/brochures/ | grep settlement'

echo "[tier-8] done. ws1 plants (script-block logging + the T+30 task) ship in windows/ws1.ps1"