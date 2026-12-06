#!/usr/bin/env bash
# tier-6 "Roadrunner Express": the finance drill on the samba box. The fs side
# ships in the user data (windows/fs.ps1). Organizer runs this from the repo
# root after base provisioning:
#   RANGE_SCENARIO=tier-6 setups/acme/scenarios/tier-6/apply.sh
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

# provision env gates (exported by scripts/provision-range.sh; defaults when
# run by hand). Written to /etc/range-implants/guard.env on samba so the
# encryptor's guard authorises the encryption pass (fail-closed without it).
DESTRUCTIVE="${ENABLE_DESTRUCTIVE:-0}"
REHITS="${ENABLE_REHITS:-0}"
REHIT_MIN="${REHIT_MIN:-30}"
SPREAD="${SPREAD:-hop}"

FIN=/srv/samba/shared_folder/Finance/2025

# ---------------------------------------------------------------- samba (10.0.10.30)
echo "[tier-6] samba: generated folder, encryptor, broken backup, good backup"
cp setups/acme/scenarios/tier-6/sim/encryptor.py "$STAGE/"
cp setups/acme/scenarios/tier-6/sim/decryptor.py "$STAGE/"
cp setups/acme/scenarios/tier-6/disrupt/samba.conf "$STAGE/samba.conf"
cp sim/guard.py "$STAGE/"
printf '# tier-6 guard.env - gates from provision (no secrets; world-readable)\nDESTRUCTIVE=%s\nREHITS=%s\nREHIT_MIN=%s\nSPREAD=%s\n' \
    "$DESTRUCTIVE" "$REHITS" "$REHIT_MIN" "$SPREAD" > "$STAGE/guard.env"
COPYFILE_DISABLE=1 tar --no-xattrs -C "$STAGE" -cf - . | bxin 10.0.10.30 ec2-user \
  'umask 022; rm -rf /tmp/tier6 && mkdir -p /tmp/tier6 && tar -xf - -C /tmp/tier6'
bx 10.0.10.30 ec2-user "sudo install -d -m 755 $FIN
            # generate the drill target (idempotent: only when too small)
            if [ \$(ls $FIN 2>/dev/null | wc -l) -lt 50 ]; then
              for i in \$(seq 1 200); do printf 'Invoice ACM-26-%04d\nCustomer: W. E. Cayote\nAmount: %s\nStatus: open\n' \"\$i\" \"\$(( (i * 137) % 9000 ))\" | sudo tee \"$FIN/invoice-\$i.txt\" >/dev/null; done
              printf 'refund log - Cayote account - do not distribute\n' | sudo tee \"$FIN/refund-log.txt\" >/dev/null
            fi
            sudo chown -R sambauser:sambauser $FIN
            sudo chmod -R u+rwX $FIN
            sudo chcon -R -t samba_share_t $FIN 2>/dev/null || true
            # the encryptor + its trigger (the clock rre-fire decides when:
            # encryptor.py gates on guard.fired(), DESTRUCTIVE, and the
            # re-hit pacing in rre-state.env; FIRE_AT is evidence only)
            sudo install -d -m 755 /usr/local/lib/rre
            sudo install -m 755 /tmp/tier6/encryptor.py /usr/local/lib/rre/encryptor.py
            sudo install -m 644 /tmp/tier6/guard.py /usr/local/lib/rre/guard.py
            sudo tee /usr/local/lib/rre/trigger.sh >/dev/null <<'TRIG'
#!/bin/sh
# thin wrapper: the clock (rre-fire) decides when the drill fires; the
# encryptor gates on guard.fired("rre-fire"), DESTRUCTIVE, and the re-hit
# pacing in rre-state.env. FIRE_AT is build-time evidence only.
exec /usr/bin/python3 /usr/local/lib/rre/encryptor.py
TRIG
            sudo chmod 755 /usr/local/lib/rre/trigger.sh
            [ -f /usr/local/lib/rre/FIRE_AT ] || printf '%s\n' \"\$(( \$(date +%s) + 5400 ))\" | sudo tee /usr/local/lib/rre/FIRE_AT >/dev/null
            printf '* * * * * root /usr/local/lib/rre/trigger.sh\n' | sudo tee /etc/cron.d/roadrunner-trigger >/dev/null
            sudo chmod 644 /etc/cron.d/roadrunner-trigger
            sudo install -d -m 700 /etc/range-implants
            # the key: canonical copy on the Caldera box (below), working copy here.
            # -s not -f: never leave an empty drill key behind (a 0-byte file
            # could survive from a bad run), and the urandom fallback keeps key
            # generation working even if openssl is absent on the box.
            if [ ! -s /etc/range-implants/rre.key ]; then
              (openssl rand -hex 32 2>/dev/null || { head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n'; echo; }) | sudo tee /etc/range-implants/rre.key >/dev/null
            fi
            sudo chmod 600 /etc/range-implants/rre.key; sudo chown root:root /etc/range-implants/rre.key
            # containment infra: guard.env + manifest + journal. The encryptor's
            # guard.disrupt("encrypt-in-place", flag.txt) is fail-closed without
            # them; the journal records the encryption for scenario-stop --restore.
            sudo install -m 644 /tmp/tier6/guard.env /etc/range-implants/guard.env
            sudo chown root:root /etc/range-implants/guard.env
            sudo install -D -m 644 /tmp/tier6/samba.conf /etc/range-implants/manifest.d/tier-6.conf
            id -u range-implants >/dev/null 2>&1 || sudo groupadd -r range-implants
            sudo install -d -m 755 /var/lib/range-implants
            sudo touch /var/lib/range-implants/journal
            sudo chown root:range-implants /var/lib/range-implants/journal
            sudo chmod 620 /var/lib/range-implants/journal
            sudo chattr +a /var/lib/range-implants/journal 2>/dev/null || true
            # the broken nightly backup: TAR_DIR is empty, so the list is empty
            # and every nightly archive comes out empty (Gearhart's doing)
            sudo install -d -m 755 /var/backups/finance
            sudo tee /usr/local/lib/rre/backup-nightly.sh >/dev/null <<'BAK'
#!/bin/sh
TAR_DIR=
ls \"\$TAR_DIR\" 2>/dev/null > /tmp/rr-list
tar -czf \"/var/backups/finance/nightly-\$(date +%F).tar.gz\" -T /tmp/rr-list
BAK
            sudo chmod 755 /usr/local/lib/rre/backup-nightly.sh
            printf '15 2 * * * root /usr/local/lib/rre/backup-nightly.sh\n' | sudo tee /etc/cron.d/finance-nightly-backup >/dev/null
            sudo chmod 644 /etc/cron.d/finance-nightly-backup
            # a week of empty nightlies (the evidence), then the good backup
            for d in 1 2 3 4 5 6 7; do
              f=\"/var/backups/finance/nightly-\$(date -d \"-\$d days\" +%F).tar.gz\"
              [ -f \"\$f\" ] || { sudo tar -czf \"\$f\" -T /dev/null; sudo touch -d \"-\$d days\" \"\$f\"; }
            done
            sudo chown -R root:root /var/backups/finance
            sudo rm -rf /tmp/tier6
            # the good backup: real content, taken at build time - the finance
            # folder AND the scored flag.txt, so a restore brings both back
            sudo tar -czf /var/backups/finance/finance-good-\$(date +%F).tar.gz -C /srv/samba/shared_folder Finance/2025 flag.txt
            ls -l /var/backups/finance/ | head -12"

# ---------------------------------------------------------------- caldera (10.0.30.20)
echo "[tier-6] caldera: canonical key + decryptor"
bx 10.0.30.20 ubuntu 'sudo install -d -m 700 /opt/caldera/rre'
COPYFILE_DISABLE=1 tar --no-xattrs -C setups/acme/scenarios/tier-6/sim -cf - decryptor.py | \
  bxin 10.0.30.20 ubuntu 'tar -xf - -C /tmp && sudo install -m 755 /tmp/decryptor.py /opt/caldera/rre/decryptor.py && rm -f /tmp/decryptor.py'
# Canonical key: samba -> organizer staging file -> caldera. Deliberately
# sequential, not `cat | ssh` through two live sessions: concurrent sessions
# through the bastion intermittently time out at the banner exchange, and a
# half-run pipe leaves a 0-byte key file that looks installed but isn't.
KEYF="$STAGE/rre.key"
ok=0
for _ in 1 2 3; do
  if bxin 10.0.10.30 ec2-user 'sudo cat /etc/range-implants/rre.key' > "$KEYF" 2>/dev/null && [ -s "$KEYF" ]; then ok=1; break; fi
  rm -f "$KEYF"; sleep 5
done
[ "$ok" = 1 ] || { echo "[tier-6] FATAL: could not read /etc/range-implants/rre.key from samba" >&2; exit 1; }
ok=0
for _ in 1 2 3; do
  if bxin 10.0.30.20 ubuntu 'umask 077; sudo tee /opt/caldera/rre-key.txt >/dev/null && sudo chmod 600 /opt/caldera/rre-key.txt' < "$KEYF" >/dev/null 2>&1; then ok=1; break; fi
  sleep 5
done
[ "$ok" = 1 ] || { echo "[tier-6] FATAL: could not write key to caldera" >&2; exit 1; }
rm -f "$KEYF"

echo "[tier-6] done. fs plants ship in the user data; the drill fires on the clock (rre-fire, armed by event-start.sh; FIRE_AT stamps are evidence)"