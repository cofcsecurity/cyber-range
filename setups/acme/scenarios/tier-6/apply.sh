#!/usr/bin/env bash
# tier-6 "The Leaver": plant everything R. Gearhart left behind.
# Organizer runs this from the repo root after base provisioning:
#   RANGE_SCENARIO=tier-6 setups/acme/scenarios/tier-6/apply.sh
# Idempotent; safe to re-run (the logic-bomb data folder is regenerated).
# Boxes are reached over the bastion, the same way scripts/range-ssh.sh does.
# Each plant part honours PLANTS_OFF (--plants tier-6:-<id>), the same way
# tier-2/apply.sh does; the shared guard / guard.env / manifest / journal are
# installed on every box regardless (they are the containment infra).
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
PUBKEY="$(cat setups/acme/scenarios/tier-6/red-packet/gearhart_id_ed25519.pub)"
MYSQL_PW="$(grep -E '^RANGE_MYSQL_ROOT_PASSWORD=' provision/range.env | cut -d= -f2)"
GEARHART_PW="gearhart-mysql-2026"
SC="${RANGE_SCENARIO:-tier-6}"
# true when this scenario's plant part is switched off in PLANTS_OFF
off() { case " ${PLANTS_OFF:-} " in *" ${SC}:$1 "*) return 0;; *) return 1;; esac; }

# provision env (exported by scripts/provision-range.sh; defaults when run by hand)
DESTRUCTIVE="${ENABLE_DESTRUCTIVE:-0}"
LOCKOUT="${ENABLE_LOCKOUT:-0}"
REHITS="${ENABLE_REHITS:-0}"
REHIT_MIN="${REHIT_MIN:-30}"
SPREAD="${SPREAD:-hop}"

# shared guard + guard.env are staged once; every box gets them (infra step)
cp sim/guard.py "$STAGE/guard.py"
printf '# tier-6 guard.env - gates from provision (no secrets; world-readable)\nDESTRUCTIVE=%s\nLOCKOUT=%s\nREHITS=%s\nREHIT_MIN=%s\nSPREAD=%s\n' \
    "$DESTRUCTIVE" "$LOCKOUT" "$REHITS" "$REHIT_MIN" "$SPREAD" > "$STAGE/guard.env"

# infra: shared guard, guard.env, this box's manifest, journal, group.
# $3 = the box's manifest already staged as $STAGE/<name>.conf
infra() { # $1=ip $2=user $3=staged-manifest-name
  local ip=$1 u=$2 man=$3
  COPYFILE_DISABLE=1 tar --no-xattrs -C "$STAGE" -cf - guard.py guard.env "$man" | \
    bxin "$ip" "$u" 'umask 022; rm -rf /tmp/tier6-infra && mkdir -p /tmp/tier6-infra && tar -xf - -C /tmp/tier6-infra'
  bx "$ip" "$u" "sudo install -d -m 755 /usr/local/lib/range-implants /etc/range-implants /var/lib/range-implants
sudo install -m 644 /tmp/tier6-infra/guard.py /usr/local/lib/range-implants/guard.py
sudo install -m 644 /tmp/tier6-infra/guard.env /etc/range-implants/guard.env
sudo chown root:root /etc/range-implants/guard.env
sudo install -D -m 644 /tmp/tier6-infra/$man /etc/range-implants/manifest.d/tier-6.conf
id -u range-implants >/dev/null 2>&1 || sudo groupadd -r range-implants
id -u splunk >/dev/null 2>&1 && sudo usermod -aG range-implants splunk || true
sudo touch /var/lib/range-implants/journal
sudo chown root:range-implants /var/lib/range-implants/journal
sudo chmod 620 /var/lib/range-implants/journal
sudo chattr +a /var/lib/range-implants/journal 2>/dev/null || true
sudo rm -rf /tmp/tier6-infra"
}

# Leaver Lockout sudoers door: the svc-backup account is the door. splunk is a
# nologin system user with no password, so its hop to svc-backup must be
# NOPASSWD (the ability's echoed password is then harmless/defensive);
# svc-backup's hop to root is NOPASSWD too, for the guard's non-root re-exec.
# Exact commands only.
lockout_door() { # $1=ip $2=user $3=admin-username
  local ip=$1 u=$2 admin=$3 g="/usr/bin/python3 /usr/local/lib/range-implants/guard.py"
  {
    echo '# tier-6 Leaver Lockout: the svc-backup door (exact-command only)'
    echo "splunk ALL=(svc-backup) NOPASSWD: $g disrupt passwd $admin"
    echo "splunk ALL=(svc-backup) NOPASSWD: $g disrupt deny-ssh $admin"
    echo "splunk ALL=(svc-backup) NOPASSWD: $g disrupt terminate-user $admin"
    # Leaver Spreads collect door: the agent user may read exactly db.env
    # through svc-backup (root-owned 600); close the account and the collect
    # - and the mysql hop that needs it - fail.
    echo "splunk ALL=(svc-backup) NOPASSWD: /bin/cat /opt/rangeweb/db.env"
    echo "svc-backup ALL=(root) NOPASSWD: $g disrupt passwd $admin"
    echo "svc-backup ALL=(root) NOPASSWD: $g disrupt deny-ssh $admin"
    echo "svc-backup ALL=(root) NOPASSWD: $g disrupt terminate-user $admin"
  } > "$STAGE/sudoers-range-scenario"
  COPYFILE_DISABLE=1 tar --no-xattrs -C "$STAGE" -cf - sudoers-range-scenario | \
    bxin "$ip" "$u" 'tar -xf - -C /tmp && sudo install -m 440 /tmp/sudoers-range-scenario /etc/sudoers.d/range-scenario && sudo visudo -cf /etc/sudoers.d/range-scenario && rm -f /tmp/sudoers-range-scenario'
}

# ---------------------------------------------------------------- web (10.0.10.10)
echo "[tier-6] web"
bxin 10.0.10.10 ubuntu 'umask 022; rm -rf /tmp/tier6 && mkdir -p /tmp/tier6'
COPYFILE_DISABLE=1 tar --no-xattrs -C setups/acme/scenarios/tier-6/sim -cf - refresh.py archive_copy.py | \
  bxin 10.0.10.10 ubuntu 'tar -xf - -C /tmp/tier6'
COPYFILE_DISABLE=1 tar --no-xattrs -C sim -cf - guard.py | \
  bxin 10.0.10.10 ubuntu 'tar -xf - -C /tmp/tier6'
cp setups/acme/scenarios/tier-6/disrupt/web.conf "$STAGE/web.conf"
WEB_ADMIN="$(awk '$1=="passwd"{print $2; exit}' setups/acme/scenarios/tier-6/disrupt/web.conf)"

# the archive copier ships to web as well as mail (original plant layout)
bx 10.0.10.10 ubuntu 'sudo install -d -m 755 /usr/local/lib/tier6-archive
  sudo install -m 755 /tmp/tier6/archive_copy.py /usr/local/lib/tier6-archive/copy.py'

if off leaver-svc-backup; then
  echo "  skipping leaver-svc-backup (PLANTS_OFF)"
else
  bx 10.0.10.10 ubuntu 'id -u svc-backup >/dev/null 2>&1 || { sudo useradd -m -s /bin/bash svc-backup; echo "svc-backup:svc-backup-acme-2026" | sudo chpasswd; }
  sudo usermod -aG sudo svc-backup'
fi
if off leaver-bomb; then
  echo "  skipping leaver-bomb (PLANTS_OFF)"
else
  bx 10.0.10.10 ubuntu 'sudo install -d -m 755 /usr/local/lib/apt-refresh
  sudo install -m 755 /tmp/tier6/refresh.py /usr/local/lib/apt-refresh/refresh.py
  printf "#!/bin/sh\nexec /usr/bin/python3 /usr/local/lib/apt-refresh/refresh.py \"\$@\"\n" | sudo tee /usr/local/lib/apt-refresh/refresh >/dev/null
  sudo chmod 755 /usr/local/lib/apt-refresh/refresh
  sudo install -m 644 /tmp/tier6/guard.py /usr/local/lib/apt-refresh/guard.py
  [ -f /usr/local/lib/apt-refresh/helper.env ] || printf "DEADLINE_EPOCH=%s\n" "$(( $(date +%s) + 7200 ))" | sudo tee /usr/local/lib/apt-refresh/helper.env >/dev/null
  sudo rm -rf /usr/local/lib/apt-refresh/data; sudo mkdir -p /usr/local/lib/apt-refresh/data
  for i in $(seq 1 200); do printf "case ACM-26-%04d cache entry\n" "$i" | sudo tee "/usr/local/lib/apt-refresh/data/case-$i.txt" >/dev/null; done'
fi
if off leaver-key; then
  echo "  skipping leaver-key (PLANTS_OFF)"
else
  bx 10.0.10.10 ubuntu 'sudo install -d -m 700 -o webdev -g webdev ~webdev/.ssh'
  bx 10.0.10.10 ubuntu "sudo grep -qF '$PUBKEY' ~webdev/.ssh/authorized_keys 2>/dev/null || { grep -vF 'gearhart@laptop-2026' ~webdev/.ssh/authorized_keys > /tmp/ak.tmp 2>/dev/null; echo '$PUBKEY gearhart@laptop-2026' >> /tmp/ak.tmp; sudo install -m 600 -o webdev -g webdev /tmp/ak.tmp ~webdev/.ssh/authorized_keys; rm -f /tmp/ak.tmp; }"
fi
if off leaver-splunk-key; then
  echo "  skipping leaver-splunk-key (PLANTS_OFF)"
elif [ "${ENABLE_LATERAL:-0}" != 1 ]; then
  echo "  skipping leaver-splunk-key (ENABLE_LATERAL=0: no Caldera move door)"
else
  # Leaver Spreads move door: the gearhart PRIVATE key in the agent user's
  # (splunk) home on web, so the Move to Mail ability can ssh to mail as
  # mailadmin and spawn a second agent there. Gated on ENABLE_LATERAL: with
  # lateral movement off the key has no job and should not be on the box.
  bx 10.0.10.10 ubuntu 'sudo install -d -m 700 -o splunk -g splunk ~splunk/.ssh'
  COPYFILE_DISABLE=1 tar --no-xattrs -C setups/acme/scenarios/tier-6/red-packet -cf - gearhart_id_ed25519 | \
    bxin 10.0.10.10 ubuntu 'tar -xf - -C /tmp && sudo install -m 600 -o splunk -g splunk /tmp/gearhart_id_ed25519 ~splunk/.ssh/id_ed25519 && rm -f /tmp/gearhart_id_ed25519'
fi
if off leaver-cron; then
  echo "  skipping leaver-cron (PLANTS_OFF)"
else
  bx 10.0.10.10 ubuntu '(sudo crontab -l 2>/dev/null | grep -vF "/usr/local/lib/apt-refresh/refresh"; echo "*/5 * * * * /usr/local/lib/apt-refresh/refresh >/dev/null 2>&1") | sudo crontab -'
fi
if off leaver-timer; then
  echo "  skipping leaver-timer (PLANTS_OFF)"
else
  bx 10.0.10.10 ubuntu 'sudo tee /etc/systemd/system/apt-cache-refresh.service >/dev/null <<"SVC"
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
fi
if off leaver-lockout; then
  echo "  skipping leaver-lockout sudoers (PLANTS_OFF)"
else
  lockout_door 10.0.10.10 ubuntu "$WEB_ADMIN"
fi
bx 10.0.10.10 ubuntu 'sudo rm -rf /tmp/tier6'
infra 10.0.10.10 ubuntu web.conf

# ---------------------------------------------------------------- mail (10.0.10.40)
echo "[tier-6] mail"
cp setups/acme/scenarios/tier-6/disrupt/mail.conf "$STAGE/mail.conf"
MAIL_ADMIN="$(awk '$1=="passwd"{print $2; exit}' setups/acme/scenarios/tier-6/disrupt/mail.conf)"
bx 10.0.10.40 ubuntu 'sudo install -d -m 755 /usr/local/lib/tier6-archive
  id -u archive >/dev/null 2>&1 || { sudo useradd -m -s /usr/sbin/nologin archive; echo "archive:Archive-range-26" | sudo chpasswd; }
  sudo install -d -m 700 -o archive -g archive /home/archive/Maildir/new /home/archive/Maildir/cur /home/archive/Maildir/tmp
  sudo chown -R archive:archive /home/archive/Maildir'
if off leaver-svc-backup; then
  echo "  skipping leaver-svc-backup (PLANTS_OFF)"
else
  bx 10.0.10.40 ubuntu 'id -u svc-backup >/dev/null 2>&1 || { sudo useradd -m -s /bin/bash svc-backup; echo "svc-backup:svc-backup-acme-2026" | sudo chpasswd; }
  sudo usermod -aG sudo svc-backup'
fi
if off leaver-archive; then
  echo "  skipping leaver-archive (PLANTS_OFF)"
else
  bx 10.0.10.40 ubuntu 'printf "* * * * * root /usr/bin/python3 /usr/local/lib/tier6-archive/copy.py\n" | sudo tee /etc/cron.d/tier6-archive-copy >/dev/null
  sudo chmod 644 /etc/cron.d/tier6-archive-copy'
fi
if off leaver-key; then
  echo "  skipping leaver-key (PLANTS_OFF)"
else
  bx 10.0.10.40 ubuntu 'sudo install -d -m 700 -o mailadmin -g mailadmin ~mailadmin/.ssh'
  bx 10.0.10.40 ubuntu "sudo grep -qF '$PUBKEY' ~mailadmin/.ssh/authorized_keys 2>/dev/null || { grep -vF 'gearhart@laptop-2026' ~mailadmin/.ssh/authorized_keys > /tmp/ak.tmp; echo '$PUBKEY gearhart@laptop-2026' >> /tmp/ak.tmp; sudo install -m 600 -o mailadmin -g mailadmin /tmp/ak.tmp ~mailadmin/.ssh/authorized_keys; rm -f /tmp/ak.tmp; }"
fi
# seed the one mail that hints at the rule (idempotent via Message-ID)
bx 10.0.10.40 ubuntu 'if ! sudo grep -rqF "tier6-legal-hint" /home/range/Maildir /home/archive/Maildir 2>/dev/null; then
  printf "Message-ID: <tier6-legal-hint@range.internal>\nFrom: legal@range.internal\nTo: range@range.internal\nSubject: RE: Cayote refunds - why do replies arrive twice?\n\nI keep seeing our answers to the Cayote matter twice in the sent folder. Who else can read this mailbox? Legal wants a name by Friday.\n\n" | sudo sendmail -t
  echo "[tier-6] mail: seeded legal hint mail"
fi'
# copy.py + guard.py onto mail (the archive copier's containment)
bxin 10.0.10.40 ubuntu 'umask 022; rm -rf /tmp/tier6 && mkdir -p /tmp/tier6'
COPYFILE_DISABLE=1 tar --no-xattrs -C setups/acme/scenarios/tier-6/sim -cf - archive_copy.py | bxin 10.0.10.40 ubuntu 'tar -xf - -C /tmp/tier6'
COPYFILE_DISABLE=1 tar --no-xattrs -C sim -cf - guard.py | bxin 10.0.10.40 ubuntu 'tar -xf - -C /tmp/tier6'
bx 10.0.10.40 ubuntu 'sudo install -m 755 /tmp/tier6/archive_copy.py /usr/local/lib/tier6-archive/copy.py
  sudo install -m 644 /tmp/tier6/guard.py /usr/local/lib/tier6-archive/guard.py
  sudo rm -rf /tmp/tier6'
if off leaver-lockout; then
  echo "  skipping leaver-lockout sudoers (PLANTS_OFF)"
else
  lockout_door 10.0.10.40 ubuntu "$MAIL_ADMIN"
fi
infra 10.0.10.40 ubuntu mail.conf

# ---------------------------------------------------------------- mysql (10.0.10.20)
echo "[tier-6] mysql"
cp setups/acme/scenarios/tier-6/disrupt/mysql.conf "$STAGE/mysql.conf"
if off leaver-grant; then
  echo "  skipping leaver-grant (PLANTS_OFF)"
else
  bx 10.0.10.20 ec2-user "sudo mysql -N -e \"SELECT 1\" >/dev/null 2>&1 && M='sudo mysql' || M='mysql -uroot -p$MYSQL_PW -h127.0.0.1'; \$M -e \"CREATE USER IF NOT EXISTS 'gearhart'@'%' IDENTIFIED BY '$GEARHART_PW'; GRANT UPDATE ON appdb.support_cases TO 'gearhart'@'%'; FLUSH PRIVILEGES;\" && \$M -N -e \"SHOW GRANTS FOR 'gearhart'@'%'\""
fi
if off leaver-grant-abuse; then
  echo "  skipping leaver-grant-abuse (PLANTS_OFF)"
else
  # the abuse implant: config written from the same source the grant uses,
  # then a per-minute root cron + the .installed marker
  bxin 10.0.10.20 ec2-user 'umask 022; rm -rf /tmp/tier6 && mkdir -p /tmp/tier6'
  COPYFILE_DISABLE=1 tar --no-xattrs -C setups/acme/scenarios/tier-6/sim -cf - mysql_abuse.py | bxin 10.0.10.20 ec2-user 'tar -xf - -C /tmp/tier6'
  COPYFILE_DISABLE=1 tar --no-xattrs -C sim -cf - guard.py | bxin 10.0.10.20 ec2-user 'tar -xf - -C /tmp/tier6'
  bx 10.0.10.20 ec2-user "sudo install -d -m 755 /usr/local/lib/tier6-abuse
  sudo install -m 755 /tmp/tier6/mysql_abuse.py /usr/local/lib/tier6-abuse/mysql_abuse.py
  sudo install -m 644 /tmp/tier6/guard.py /usr/local/lib/tier6-abuse/guard.py
  printf 'user=gearhart\npassword=$GEARHART_PW\nhost=127.0.0.1\ndb=appdb\n' | sudo tee /usr/local/lib/tier6-abuse/abuse.env >/dev/null
  sudo chmod 644 /usr/local/lib/tier6-abuse/abuse.env
  (sudo crontab -l 2>/dev/null | grep -vF 'tier6-abuse/mysql_abuse.py'; echo '*/1 * * * * /usr/bin/python3 /usr/local/lib/tier6-abuse/mysql_abuse.py >/dev/null 2>&1') | sudo crontab -
  sudo touch /usr/local/lib/tier6-abuse/.installed
  sudo rm -rf /tmp/tier6"
fi
infra 10.0.10.20 ec2-user mysql.conf

# ---------------------------------------------------------------- caldera (red packet copy)
echo "[tier-6] caldera red packet"
bxin 10.0.30.20 ubuntu 'umask 077; sudo install -d -m 700 /opt/caldera/red-packet'
COPYFILE_DISABLE=1 tar --no-xattrs -C setups/acme/scenarios/tier-6/red-packet -cf - gearhart_id_ed25519 | \
  bxin 10.0.30.20 ubuntu 'tar -xf - -C /tmp && sudo install -m 600 /tmp/gearhart_id_ed25519 /opt/caldera/red-packet/gearhart_id_ed25519 && rm -f /tmp/gearhart_id_ed25519'

echo "[tier-6] done. fs plants (leaver-fs-hit) ship in the user data: setups/acme/scenarios/tier-6/windows/fs.ps1"