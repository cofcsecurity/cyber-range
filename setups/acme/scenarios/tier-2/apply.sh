#!/usr/bin/env bash
# tier-2 "Free Anvils": plant the kworker-helper CPU burner on web + mongo.
# Organizer runs this from the repo root after base provisioning:
#   RANGE_SCENARIO=tier-2 setups/acme/scenarios/tier-2/apply.sh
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
SC="${RANGE_SCENARIO:-tier-2}"
# true when this scenario's plant part is switched off in PLANTS_OFF
off() { case " ${PLANTS_OFF:-} " in *" ${SC}:$1 "*) return 0;; *) return 1;; esac; }

# provision env (exported by scripts/provision-range.sh; defaults when run by hand)
DESTRUCTIVE="${ENABLE_DESTRUCTIVE:-0}"
LOCKOUT="${ENABLE_LOCKOUT:-0}"
REHITS="${ENABLE_REHITS:-0}"
REHIT_MIN="${REHIT_MIN:-30}"
SPREAD="${SPREAD:-hop}"

# The deployed guard and its files get this box's own names (scripts/implant-lib.sh, docs/organizers/implant-names.md): nothing on a box
# says "guard" or names the set, and no two boxes share a path. Staged per box before each upload.
. scripts/implant-lib.sh
stage_box() { # $1 = box name: the guard copies, the settings file, then the box's own parts are added by the caller
  impl_load "$1" tier-2; rm -f "$STAGE"/*
  impl_stage_guard "$STAGE"
  printf 'DESTRUCTIVE=%s\nLOCKOUT=%s\nREHITS=%s\nREHIT_MIN=%s\nSPREAD=%s\n' \
      "$DESTRUCTIVE" "$LOCKOUT" "$REHITS" "$REHIT_MIN" "$SPREAD" > "$STAGE/g.env"
}

upload() { # $1=ip: (re)create /tmp/tier2-stage on the box and unpack STAGE
  COPYFILE_DISABLE=1 tar --no-xattrs -C "$STAGE" -cf - . | \
    bxin "$1" 'umask 022; rm -rf /tmp/tier2-stage && mkdir -p /tmp/tier2-stage && tar -xf - -C /tmp/tier2-stage'
}

for pair in "web 10.0.10.10" "mongo 10.0.10.80"; do
  set -- $pair; name=$1; ip=$2

  # rival unit: fixed on web, detected on the box for mongo (fallback mongod)
  if [ "$name" = mongo ]; then
    UNIT=$(bx "$ip" 'systemctl list-unit-files 2>/dev/null | awk "/mongo/ && /\.service/ {print \$1; exit}"') || UNIT=""
    [ -n "$UNIT" ] || UNIT="mongod.service"
  else
    UNIT="rangeweb.service"
  fi
  echo "[tier-2] planting on $name ($ip); rival unit $UNIT"

  # --- stage this box's files (each part gated by PLANTS_OFF) ---
  stage_box "$name"
  off anvil-unit || {
    impl_stage_sample setups/acme/scenarios/tier-2/sim/kworker_helper.py "$STAGE/kworker_helper.py"
    echo 'PERCENT=80' > "$STAGE/helper.env"
  }
  off anvil-rivalkill || {
    # disrupt/<box>.conf is the canonical per-box manifest. The web unit is
    # fixed; the mongo unit was detected above (fallback mongod.service), so
    # substitute it when it differs - the box then gets the exact unit name
    # the guard and the sudoers door will match
    cp "setups/acme/scenarios/tier-2/disrupt/${name}.conf" "$STAGE/tier-2.conf"
    if [ "$name" = mongo ] && [ "$UNIT" != "mongod.service" ]; then
      sed "s/mongod\.service/$UNIT/g" "$STAGE/tier-2.conf" > "$STAGE/tier-2.conf.new"
      mv "$STAGE/tier-2.conf.new" "$STAGE/tier-2.conf"
    fi
  }
  off anvil-sudoers || {
    HAS_SPLUNK=$(bx "$ip" 'id -u splunk >/dev/null 2>&1 && echo 1 || echo 0')
    # built locally: the detected unit and box name are known here, and the
    # remote string would have to survive two quoting layers
    G="/usr/bin/python3 $IMPL_SHARED_GUARD"
    {
      if [ "$HAS_SPLUNK" = 1 ]; then
        echo 'splunk ALL=(root) NOPASSWD: /usr/bin/systemctl start kworker-helper.service'
        echo "splunk ALL=(root) NOPASSWD: $G disrupt stop-unit $UNIT"
        echo "splunk ALL=(root) NOPASSWD: $G disrupt mask-unit $UNIT"
        echo "splunk ALL=(root) NOPASSWD: $G disrupt kill-proc kworkerex|xmrig|kinsing"
        echo "splunk ALL=(root) NOPASSWD: $G disrupt note Free Anvils full-burn escalation on $name"
      fi
      echo "kworker ALL=(root) NOPASSWD: $G disrupt stop-unit $UNIT"
      echo "kworker ALL=(root) NOPASSWD: $G disrupt mask-unit $UNIT"
      echo "kworker ALL=(root) NOPASSWD: $G disrupt kill-proc kworkerex|xmrig|kinsing"
      echo "kworker ALL=(root) NOPASSWD: $G disrupt note Free Anvils full-burn escalation on $name"
    } > "$STAGE/sudoers-range-scenario"
  }

  upload "$ip"

  # --- anvil-unit: service account, sample dir, systemd unit ---
  if off anvil-unit; then
    echo "  skipping anvil-unit (PLANTS_OFF)"
  else
    bx "$ip" "id -u kworker >/dev/null 2>&1 || sudo useradd -r -s /usr/sbin/nologin -d /nonexistent kworker
sudo install -d -m 755 /usr/local/lib/kworker-helper
sudo install -m 755 /tmp/tier2-stage/kworker_helper.py /usr/local/lib/kworker-helper/kworker_helper.py
sudo install -m 644 /tmp/tier2-stage/$IMPL_LIB_MOD.py /usr/local/lib/kworker-helper/$IMPL_LIB_MOD.py
sudo install -m 644 /tmp/tier2-stage/helper.env /usr/local/lib/kworker-helper/helper.env
sudo chown -R kworker:kworker /usr/local/lib/kworker-helper
printf '%s\\n%s\\n' $IMPL_SHARED_GUARD $IMPL_MANIFEST_DIR/$IMPL_MANIFEST_FILE | sudo tee /usr/local/lib/kworker-helper/.installed >/dev/null"
    bx "$ip" "sudo bash -c \"printf '%s\\n' '[Unit]' 'Description=kworker helper' 'After=network.target' '' '[Service]' 'User=kworker' 'ExecStart=/usr/bin/python3 /usr/local/lib/kworker-helper/kworker_helper.py' 'Restart=no' '' '[Install]' 'WantedBy=multi-user.target' | tee /etc/systemd/system/kworker-helper.service >/dev/null\""
    bx "$ip" 'sudo systemctl daemon-reload
sudo systemctl enable kworker-helper.service >/dev/null 2>&1 || true
sudo systemctl stop kworker-helper.service >/dev/null 2>&1 || true'
  fi

  # --- anvil-cron: kworker crontab restart (the persistence door) ---
  if off anvil-cron; then
    echo "  skipping anvil-cron (PLANTS_OFF)"
  else
    bx "$ip" "printf '* * * * * pgrep -f kworker_helper.py >/dev/null 2>&1 || /usr/bin/python3 /usr/local/lib/kworker-helper/kworker_helper.py\\n' | sudo crontab -u kworker -"
  fi

  # --- anvil-sudoers: scoped drop-in, visudo-validated before it goes live ---
  if off anvil-sudoers; then
    echo "  skipping anvil-sudoers (PLANTS_OFF)"
  else
    bx "$ip" 'sudo install -m 440 /tmp/tier2-stage/sudoers-range-scenario /etc/sudoers.d/$IMPL_SUDOERS
sudo visudo -cf /etc/sudoers.d/$IMPL_SUDOERS'
  fi

  # --- anvil-rivalkill: this box's manifest (the helper's source of truth) ---
  if off anvil-rivalkill; then
    echo "  skipping anvil-rivalkill (PLANTS_OFF)"
  else
    bx "$ip" "sudo install -D -m 644 /tmp/tier2-stage/tier-2.conf $IMPL_MANIFEST_DIR/$IMPL_MANIFEST_FILE"
  fi
done

# --- infrastructure on every box, regardless of PLANTS_OFF:
#     the shared guard install, its settings file, group and journal (this box's names)
for pair in "web 10.0.10.10" "mongo 10.0.10.80"; do
  set -- $pair; name=$1; ip=$2
  stage_box "$name"; STAGE_DIR=/tmp/tier2-stage
  upload "$ip"
  bx "$ip" "$(impl_infra_script kworker splunk)
sudo rm -rf /tmp/tier2-stage"
done

echo "[tier-2] done: unit enabled but STOPPED on web+mongo; the Caldera Free Anvils profile starts it"
