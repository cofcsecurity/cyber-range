#!/usr/bin/env bash
# tier-9 "Paper Trail": plant the DNS exfil sender on mongo, turn on dnsmasq
# query logging on dns, and drop the uploaded-file evidence on web.
# Organizer runs this from the repo root after base provisioning:
#   RANGE_SCENARIO=tier-9 setups/acme/scenarios/tier-9/apply.sh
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

# The guard and its files get this box's own names (scripts/implant-lib.sh, docs/organizers/implant-names.md). The mongo box
# runs the guard (the mongo-drop verb is gated by its settings file, fail-closed without it); dns and web carry only a manifest.
# Gates come from the provision env, same write as tier-6's apply.sh.
DESTRUCTIVE="${ENABLE_DESTRUCTIVE:-0}"
LOCKOUT="${ENABLE_LOCKOUT:-0}"
REHITS="${ENABLE_REHITS:-0}"
REHIT_MIN="${REHIT_MIN:-30}"
. scripts/implant-lib.sh

# ---------------------------------------------------------------- mongo (10.0.10.80)
echo "[tier-9] mongo: sender + cron + seed + manifest"
impl_load mongo tier-9; rm -rf "${STAGE:?}"/*
impl_stage_guard "$STAGE"
printf 'DESTRUCTIVE=%s\nLOCKOUT=%s\nREHITS=%s\nREHIT_MIN=%s\n' \
    "$DESTRUCTIVE" "$LOCKOUT" "$REHITS" "$REHIT_MIN" > "$STAGE/g.env"
impl_stage_sample setups/acme/scenarios/tier-9/sim/dns_sender.py "$STAGE/dns_sender.py"
cp setups/acme/scenarios/tier-9/disrupt/mongo.conf "$STAGE/m.conf"
COPYFILE_DISABLE=1 tar --no-xattrs -C "$STAGE" -cf - . | bxin 10.0.10.80 ubuntu \
  'umask 022; rm -rf /tmp/tier9 && mkdir -p /tmp/tier9 && tar -xf - -C /tmp/tier9'
bx 10.0.10.80 ubuntu "command -v dig >/dev/null 2>&1 || { sudo apt-get update -qq; sudo apt-get install -y -qq dnsutils; }
$(STAGE_DIR=/tmp/tier9 impl_infra_script)
sudo install -d -m 755 /usr/local/lib/dns-metrics
sudo install -m 755 /tmp/tier9/dns_sender.py /usr/local/lib/dns-metrics/sender.py
sudo install -m 644 /tmp/tier9/$IMPL_LIB_MOD.py /usr/local/lib/dns-metrics/$IMPL_LIB_MOD.py
printf '%s\\n%s\\n' $IMPL_SHARED_GUARD $IMPL_MANIFEST_DIR/$IMPL_MANIFEST_FILE | sudo tee /usr/local/lib/dns-metrics/.installed >/dev/null
sudo install -D -m 644 /tmp/tier9/m.conf $IMPL_MANIFEST_DIR/$IMPL_MANIFEST_FILE
sudo rm -rf /tmp/tier9
printf '*/5 * * * * splunk /usr/bin/python3 /usr/local/lib/dns-metrics/sender.py\\n' | sudo tee /etc/cron.d/tier9-dns-metrics >/dev/null
sudo chmod 644 /etc/cron.d/tier9-dns-metrics"
bx 10.0.10.80 ubuntu '# seed the collection the sender exports (made-up customers)
            mongosh --quiet --eval "
              const d = db.getSiblingDB(\"appdb\");
              if (d.customers_export.countDocuments() === 0) {
                const rows = [];
                for (let i = 1; i <= 40; i++) rows.push({ id: i, name: \"Customer \" + i,
                  tier: i % 3 === 0 ? \"gold\" : \"standard\", cases: (i * 7) % 23,
                  note: \"internal - do not quote in refunds\" });
                d.customers_export.insertMany(rows);
              }
              print(\"customers_export: \" + d.customers_export.countDocuments());"'

# ---------------------------------------------------------------- dns (10.0.10.5)
echo "[tier-9] dns: query logging on + manifest"
impl_load dns tier-9; rm -rf "${STAGE:?}"/*
cp setups/acme/scenarios/tier-9/disrupt/dns.conf "$STAGE/dns.conf"
cp setups/acme/scenarios/tier-9/sim/dns-redirects.txt "$STAGE/dns-redirects.txt"
COPYFILE_DISABLE=1 tar --no-xattrs -C "$STAGE" -cf - . | bxin 10.0.10.5 ubuntu \
  'umask 022; rm -rf /tmp/tier9 && mkdir -p /tmp/tier9 && tar -xf - -C /tmp/tier9'
bx 10.0.10.5 admin "sudo install -D -m 644 /tmp/tier9/dns.conf $IMPL_MANIFEST_DIR/$IMPL_MANIFEST_FILE
             sudo install -m 644 /tmp/tier9/dns-redirects.txt /tmp/tier9/dns-redirects.txt"
bx 10.0.10.5 admin 'sudo tee /etc/dnsmasq.d/range-log.conf >/dev/null <<"LOG"
# tier-9: keep every query so the exfil run leaves evidence
log-queries
log-facility=/var/log/dnsmasq-query.log
LOG
            sudo touch /var/log/dnsmasq-query.log && sudo chmod 640 /var/log/dnsmasq-query.log
            sudo systemctl restart dnsmasq
            sleep 1
            systemctl is-active dnsmasq'

# ---------------------------------------------------------------- web (10.0.10.10)
echo "[tier-9] web: uploaded-file evidence + manifest + deface"
impl_load web tier-9; rm -rf "${STAGE:?}"/*
cp setups/acme/scenarios/tier-9/disrupt/web.conf "$STAGE/web.conf"
cp setups/acme/scenarios/tier-9/sim/defaced-news.html "$STAGE/defaced-news.html"
COPYFILE_DISABLE=1 tar --no-xattrs -C "$STAGE" -cf - . | bxin 10.0.10.10 ubuntu \
  'umask 022; rm -rf /tmp/tier9 && mkdir -p /tmp/tier9 && tar -xf - -C /tmp/tier9'
bx 10.0.10.10 ubuntu "sudo install -D -m 644 /tmp/tier9/web.conf $IMPL_MANIFEST_DIR/$IMPL_MANIFEST_FILE"
bx 10.0.10.10 ubuntu 'sudo install -m 644 /tmp/tier9/defaced-news.html /opt/rangeweb/uploads/defaced-news.html
             sudo install -d -m 755 /opt/rangeweb/uploads
             if [ ! -f /opt/rangeweb/uploads/9f3c1a7b2e04.txt ]; then
               sudo tee /opt/rangeweb/uploads/9f3c1a7b2e04.txt >/dev/null <<"SHELL"
staging notes - do not delete
got in through the careers upload form (accepts .txt), this file is the drop.
next: cron sender on mongo reads appdb.customers_export and ships it out as
dns labels to 10.0.10.5; dnsmasq keeps the log. check in with 10.0.30.20:8888.
SHELL
               sudo chmod 644 /opt/rangeweb/uploads/9f3c1a7b2e04.txt
             fi
             ls -l /opt/rangeweb/uploads/'

echo "[tier-9] done. Caldera profile 'Paper Trail' loads from setups/acme/scenarios/tier-9/caldera/"