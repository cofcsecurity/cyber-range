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

# guard.env for the mongo box: guard.py is staged there and the mongo-drop
# verb is gated by it (fail-closed without the file). Gates come from the
# provision env, same write as tier-6's apply.sh.
DESTRUCTIVE="${ENABLE_DESTRUCTIVE:-0}"
LOCKOUT="${ENABLE_LOCKOUT:-0}"
REHITS="${ENABLE_REHITS:-0}"
REHIT_MIN="${REHIT_MIN:-30}"
printf '# tier-9 guard.env - gates from provision (no secrets; world-readable)\nDESTRUCTIVE=%s\nLOCKOUT=%s\nREHITS=%s\nREHIT_MIN=%s\n' \
    "$DESTRUCTIVE" "$LOCKOUT" "$REHITS" "$REHIT_MIN" > "$STAGE/guard.env"

# ---------------------------------------------------------------- mongo (10.0.10.80)
echo "[tier-9] mongo: sender + cron + seed + manifest"
cp setups/acme/scenarios/tier-9/sim/dns_sender.py "$STAGE/"
cp setups/acme/scenarios/tier-9/disrupt/mongo.conf "$STAGE/mongo.conf"
cp sim/guard.py "$STAGE/"
COPYFILE_DISABLE=1 tar --no-xattrs -C "$STAGE" -cf - . | bxin 10.0.10.80 ubuntu \
  'umask 022; rm -rf /tmp/tier9 && mkdir -p /tmp/tier9 && tar -xf - -C /tmp/tier9'
bx 10.0.10.80 ubuntu 'command -v dig >/dev/null 2>&1 || { sudo apt-get update -qq; sudo apt-get install -y -qq dnsutils; }
            sudo install -d -m 755 /usr/local/lib/dns-metrics
            sudo install -m 755 /tmp/tier9/dns_sender.py /usr/local/lib/dns-metrics/sender.py
            sudo install -m 644 /tmp/tier9/guard.py /usr/local/lib/dns-metrics/guard.py
            sudo install -m 644 /tmp/tier9/guard.env /etc/range-implants/guard.env
            sudo chown root:root /etc/range-implants/guard.env
            sudo touch /usr/local/lib/dns-metrics/.installed
            sudo install -D -m 644 /tmp/tier9/mongo.conf /etc/range-implants/manifest.d/tier-9.conf
            sudo rm -rf /tmp/tier9
            printf "*/5 * * * * splunk /usr/bin/python3 /usr/local/lib/dns-metrics/sender.py\n" | sudo tee /etc/cron.d/tier9-dns-metrics >/dev/null
            sudo chmod 644 /etc/cron.d/tier9-dns-metrics
            # seed the collection the sender exports (made-up customers)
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
cp setups/acme/scenarios/tier-9/disrupt/dns.conf "$STAGE/dns.conf"
cp setups/acme/scenarios/tier-9/sim/dns-redirects.txt "$STAGE/dns-redirects.txt"
COPYFILE_DISABLE=1 tar --no-xattrs -C "$STAGE" -cf - . | bxin 10.0.10.5 ubuntu \
  'umask 022; rm -rf /tmp/tier9 && mkdir -p /tmp/tier9 && tar -xf - -C /tmp/tier9'
bx 10.0.10.5 admin 'sudo install -D -m 644 /tmp/tier9/dns.conf /etc/range-implants/manifest.d/tier-9.conf
             sudo install -m 644 /tmp/tier9/dns-redirects.txt /tmp/tier9/dns-redirects.txt'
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
cp setups/acme/scenarios/tier-9/disrupt/web.conf "$STAGE/web.conf"
cp setups/acme/scenarios/tier-9/sim/defaced-news.html "$STAGE/defaced-news.html"
COPYFILE_DISABLE=1 tar --no-xattrs -C "$STAGE" -cf - . | bxin 10.0.10.10 ubuntu \
  'umask 022; rm -rf /tmp/tier9 && mkdir -p /tmp/tier9 && tar -xf - -C /tmp/tier9'
bx 10.0.10.10 ubuntu 'sudo install -D -m 644 /tmp/tier9/web.conf /etc/range-implants/manifest.d/tier-9.conf
             sudo install -m 644 /tmp/tier9/defaced-news.html /opt/rangeweb/uploads/defaced-news.html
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