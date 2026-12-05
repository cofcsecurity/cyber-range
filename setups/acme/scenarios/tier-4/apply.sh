#!/usr/bin/env bash
# tier-4 "The Leaver": plant everything R. Gearhart left behind.
# Organizer runs this from the repo root after base provisioning:
#   RANGE_SCENARIO=tier-4 setups/acme/scenarios/tier-4/apply.sh
# Idempotent; safe to re-run (the logic-bomb data folder is regenerated).
# Boxes are reached over the bastion, the same way scripts/range-ssh.sh does.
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
PUBKEY="$(cat setups/acme/scenarios/tier-4/red-packet/gearhart_id_ed25519.pub)"
MYSQL_PW="$(grep -E '^RANGE_MYSQL_ROOT_PASSWORD=' provision/range.env | cut -d= -f2)"

# ---------------------------------------------------------------- web (10.0.10.10)
echo "[tier-4] web"
bxin 10.0.10.10 ubuntu 'umask 022; rm -rf /tmp/tier4 && mkdir -p /tmp/tier4'
COPYFILE_DISABLE=1 tar --no-xattrs -C setups/acme/scenarios/tier-4/sim -cf - refresh.py archive_copy.py | \
  bxin 10.0.10.10 ubuntu 'tar -xf - -C /tmp/tier4'
COPYFILE_DISABLE=1 tar --no-xattrs -C sim -cf - guard.py | \
  bxin 10.0.10.10 ubuntu 'tar -xf - -C /tmp/tier4'
bx 10.0.10.10 ubuntu 'sudo install -d -m 755 /usr/local/lib/apt-refresh /usr/local/lib/apt-refresh/data /usr/local/lib/tier4-archive
            sudo install -m 755 /tmp/tier4/refresh.py /usr/local/lib/apt-refresh/refresh.py
            printf "#!/bin/sh\nexec /usr/bin/python3 /usr/local/lib/apt-refresh/refresh.py \"\$@\"\n" | sudo tee /usr/local/lib/apt-refresh/refresh >/dev/null
            sudo chmod 755 /usr/local/lib/apt-refresh/refresh
            sudo install -m 644 /tmp/tier4/guard.py /usr/local/lib/apt-refresh/guard.py
            sudo install -m 755 /tmp/tier4/archive_copy.py /usr/local/lib/tier4-archive/copy.py
            [ -f /usr/local/lib/apt-refresh/helper.env ] || printf "DEADLINE_EPOCH=%s\n" "$(( $(date +%s) + 7200 ))" | sudo tee /usr/local/lib/apt-refresh/helper.env >/dev/null
            # regenerate the bomb data folder (this is the reversible part)
            sudo rm -rf /usr/local/lib/apt-refresh/data; sudo mkdir -p /usr/local/lib/apt-refresh/data
            for i in $(seq 1 200); do printf "case ACM-26-%04d cache entry\n" "$i" | sudo tee "/usr/local/lib/apt-refresh/data/case-$i.txt" >/dev/null; done
            sudo rm -rf /tmp/tier4
            # admin account plant
            id -u svc-backup >/dev/null 2>&1 || { sudo useradd -m -s /bin/bash svc-backup; echo "svc-backup:svc-backup-acme-2026" | sudo chpasswd; }
            sudo usermod -aG sudo svc-backup
            # gearhart key into webdev authorized_keys (the key line itself is
            # appended by the PUBKEY command below; this only fixes the dir)
            sudo install -d -m 700 -o webdev -g webdev ~webdev/.ssh
            # root cron + timer, both running the bomb
            (sudo crontab -l 2>/dev/null | grep -vF "/usr/local/lib/apt-refresh/refresh"; echo "*/5 * * * * /usr/local/lib/apt-refresh/refresh >/dev/null 2>&1") | sudo crontab -
            sudo tee /etc/systemd/system/apt-cache-refresh.service >/dev/null <<"SVC"
[Unit]
Description=Apt cache refresh
[Service]
Type=oneshot
ExecStart=/usr/local/lib/apt-refresh/refresh
SVC
            sudo tee /etc/systemd/system/apt-cache-refresh.timer >/dev/null <<"TMR"
[Unit]
Description=Apt cache refresh timer
[Timer]
OnBootSec=1min
OnUnitActiveSec=5min
[Install]
WantedBy=timers.target
TMR
            sudo systemctl daemon-reload
            sudo systemctl enable --now apt-cache-refresh.timer >/dev/null 2>&1'
# the gearhart public key line, idempotent, on web and mail
bx 10.0.10.10 ubuntu "sudo grep -qF '$PUBKEY' ~webdev/.ssh/authorized_keys 2>/dev/null || { grep -vF 'gearhart@laptop-2026' ~webdev/.ssh/authorized_keys > /tmp/ak.tmp 2>/dev/null; echo '$PUBKEY gearhart@laptop-2026' >> /tmp/ak.tmp; sudo install -m 600 -o webdev -g webdev /tmp/ak.tmp ~webdev/.ssh/authorized_keys; rm -f /tmp/ak.tmp; }"

# ---------------------------------------------------------------- mail (10.0.10.40)
echo "[tier-4] mail"
bx 10.0.10.40 ubuntu 'sudo install -d -m 755 /usr/local/lib/tier4-archive
            id -u archive >/dev/null 2>&1 || { sudo useradd -m -s /usr/sbin/nologin archive; echo "archive:Archive-range-26" | sudo chpasswd; }
            sudo install -d -m 700 -o archive -g archive /home/archive/Maildir/new /home/archive/Maildir/cur /home/archive/Maildir/tmp
            sudo chown -R archive:archive /home/archive/Maildir
            id -u svc-backup >/dev/null 2>&1 || { sudo useradd -m -s /bin/bash svc-backup; echo "svc-backup:svc-backup-acme-2026" | sudo chpasswd; }
            sudo usermod -aG sudo svc-backup
            sudo install -d -m 700 -o mailadmin -g mailadmin ~mailadmin/.ssh
            # the "mail rule": every minute, copy mail from Legal into the archive mailbox
            printf "* * * * * root /usr/bin/python3 /usr/local/lib/tier4-archive/copy.py\n" | sudo tee /etc/cron.d/tier4-archive-copy >/dev/null
            sudo chmod 644 /etc/cron.d/tier4-archive-copy'
bx 10.0.10.40 ubuntu "sudo grep -qF '$PUBKEY' ~mailadmin/.ssh/authorized_keys 2>/dev/null || { grep -vF 'gearhart@laptop-2026' ~mailadmin/.ssh/authorized_keys > /tmp/ak.tmp; echo '$PUBKEY gearhart@laptop-2026' >> /tmp/ak.tmp; sudo install -m 600 -o mailadmin -g mailadmin /tmp/ak.tmp ~mailadmin/.ssh/authorized_keys; rm -f /tmp/ak.tmp; }"
# seed the one mail that hints at the rule (idempotent via Message-ID)
bx 10.0.10.40 ubuntu 'if ! sudo grep -rqF "tier4-legal-hint" /home/range/Maildir /home/archive/Maildir 2>/dev/null; then
            printf "Message-ID: <tier4-legal-hint@range.internal>\nFrom: legal@range.internal\nTo: range@range.internal\nSubject: RE: Cayote refunds - why do replies arrive twice?\n\nI keep seeing our answers to the Cayote matter twice in the sent folder. Who else can read this mailbox? Legal wants a name by Friday.\n\n" | sudo sendmail -t
            echo "[tier-4] mail: seeded legal hint mail"
          fi'
# copy.py + guard.py onto mail
bxin 10.0.10.40 ubuntu 'umask 022; rm -rf /tmp/tier4 && mkdir -p /tmp/tier4'
COPYFILE_DISABLE=1 tar --no-xattrs -C setups/acme/scenarios/tier-4/sim -cf - archive_copy.py | bxin 10.0.10.40 ubuntu 'tar -xf - -C /tmp/tier4'
COPYFILE_DISABLE=1 tar --no-xattrs -C sim -cf - guard.py | bxin 10.0.10.40 ubuntu 'tar -xf - -C /tmp/tier4'
bx 10.0.10.40 ubuntu 'sudo install -m 755 /tmp/tier4/archive_copy.py /usr/local/lib/tier4-archive/copy.py
            sudo install -m 644 /tmp/tier4/guard.py /usr/local/lib/tier4-archive/guard.py
            sudo rm -rf /tmp/tier4'

# ---------------------------------------------------------------- mysql (10.0.10.20)
echo "[tier-4] mysql"
bx 10.0.10.20 ec2-user "sudo mysql -N -e \"SELECT 1\" >/dev/null 2>&1 && M='sudo mysql' || M='mysql -uroot -p$MYSQL_PW -h127.0.0.1'; \$M -e \"CREATE USER IF NOT EXISTS 'gearhart'@'%' IDENTIFIED BY 'gearhart-mysql-2026'; GRANT UPDATE ON appdb.support_cases TO 'gearhart'@'%'; FLUSH PRIVILEGES;\" && \$M -N -e \"SHOW GRANTS FOR 'gearhart'@'%'\""

# ---------------------------------------------------------------- caldera (red packet copy)
echo "[tier-4] caldera red packet"
bxin 10.0.30.20 ubuntu 'umask 077; sudo install -d -m 700 /opt/caldera/red-packet' 
COPYFILE_DISABLE=1 tar --no-xattrs -C setups/acme/scenarios/tier-4/red-packet -cf - gearhart_id_ed25519 | \
  bxin 10.0.30.20 ubuntu 'tar -xf - -C /tmp && sudo install -m 600 /tmp/gearhart_id_ed25519 /opt/caldera/red-packet/gearhart_id_ed25519 && rm -f /tmp/gearhart_id_ed25519'

echo "[tier-4] done. Windows plants (fs) ship in the user data: setups/acme/scenarios/tier-4/windows/fs.ps1"