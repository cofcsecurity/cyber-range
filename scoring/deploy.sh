#!/usr/bin/env bash
# scoring/deploy.sh -- one-shot ScoringEngine bring-up on the scoring box.
# Run by scripts/range-up.sh after `terraform apply`; safe to re-run by hand.
#
#   1. wait for the scoring box (SSH via the bastion + cloud-init/docker ready)
#   2. copy scoring/ to /opt/scoring (an existing .env and TLS cert are kept)
#   3. first run only: generate random secrets into .env and a self-signed cert
#   4. docker compose up, wait until the web container is healthy
#   5. seed the injects portal (non-fatal)
#
# The range is ephemeral, so secrets are generated on the box and live only
# there; a rebuild gets fresh ones. Override: SSH_KEY, BASTION_USER, SCORING_USER.
#
#   scoring/deploy.sh             normal run
#   scoring/deploy.sh --reset-db  also wipe + rebuild the scoreboard DB from
#                                 competition.yaml.tmpl (new teams/services/logins;
#                                 the injects are re-seeded). Use after editing it.
set -euo pipefail
RESET_DB=0; [ "${1:-}" = "--reset-db" ] && RESET_DB=1
export AWS_PAGER=""

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_DIR"

BASTION_HOST="${BASTION_HOST:-$(terraform output -raw bastion_public_ip)}"
SCORING_HOST="${SCORING_HOST:-$(terraform output -raw scoring_private_ip)}"
SCORING_EIP="$(terraform output -raw scoring_public_ip 2>/dev/null || true)"
BASTION_USER="${BASTION_USER:-ubuntu}"
SCORING_USER="${SCORING_USER:-ubuntu}"
ENABLE_WIN_LIFELINE="${ENABLE_WIN_LIFELINE:-0}"; ENABLE_RECOVERY="${ENABLE_RECOVERY:-0}"
ENABLE_SPECTATOR="${ENABLE_SPECTATOR:-1}"; SPECTATOR_DELAY_SEC="${SPECTATOR_DELAY_SEC:-300}"
ENABLE_COACH="${ENABLE_COACH:-0}"; ENABLE_COACH_INTERACTIVE="${ENABLE_COACH_INTERACTIVE:-0}"; COACH_DELAY_SEC="${COACH_DELAY_SEC:-$SPECTATOR_DELAY_SEC}"   # docs/coach-view.md
# the traffic view's flow log group (spectator-traffic.tf); empty when ENABLE_SPECTATOR_TRAFFIC is off
TRAFFIC_LOG_GROUP="$(terraform output -raw spectator_traffic_log_group 2>/dev/null || true)"
case "$TRAFFIC_LOG_GROUP" in /cyber-range/*) ;; *) TRAFFIC_LOG_GROUP="";; esac
SSH_KEY="${SSH_KEY:-$HOME/Documents/range.pem}"
[ -f "$SSH_KEY" ] || { echo "[scoring] SSH key not found: $SSH_KEY (set SSH_KEY)" >&2; exit 1; }

. "$REPO_DIR/scripts/lib-teams.sh"
JUMP="${BASTION_USER}@${BASTION_HOST}"
BASE=(-i "$SSH_KEY" -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o ConnectTimeout=10 -o LogLevel=ERROR)
PROXY="ssh -i $SSH_KEY -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o LogLevel=ERROR -W %h:%p $JUMP"
box() { ssh "${BASE[@]}" -o "ProxyCommand=$PROXY" "${SCORING_USER}@${SCORING_HOST}" "$@"; }

log() { echo "[scoring] $*"; }

log "waiting for the scoring box ($SCORING_HOST via $JUMP)..."
for _ in $(seq 1 60); do box true 2>/dev/null && break; sleep 5; done
box true 2>/dev/null || { echo "[scoring] box unreachable after 5 min" >&2; exit 1; }
box 'cloud-init status --wait >/dev/null 2>&1 || true; command -v docker >/dev/null' \
  || { echo "[scoring] docker is not installed on the box (cloud-init failed?)" >&2; exit 1; }

# The SSH lifeline key for Help Desk access recovery: recover.py (run by a
# timer) uses it to reach the blue boxes. Copied from the organizer key at
# deploy time; if it is absent recover.py leaves the ticket open for Gold.
log "provisioning the recovery key..."
box 'sudo install -d -m 755 /etc/helpdesk'
cat "$SSH_KEY" | box 'sudo tee /etc/helpdesk/recover.pem >/dev/null && sudo chmod 600 /etc/helpdesk/recover.pem'

log "copying scoring/ to /opt/scoring..."
box 'sudo mkdir -p /opt/scoring && sudo chown -R '"$SCORING_USER"' /opt/scoring'
COPYFILE_DISABLE=1 tar --no-xattrs -C scoring --exclude=./.env -cf - . | box 'tar -xf - -C /opt/scoring'
# Blue teams (docs/multi-team.md): one Blue team per entry of BLUE_TEAMS, each with its own services and passwords.
# .teams/team-<k> (k >= 2) is made by range-teams.py; make sure it exists so a stand-alone or re-run deploy works.
[ "$(team_count)" -gt 1 ] && python3 "$REPO_DIR/scripts/range-teams.py" "$BLUE_TEAMS" >/dev/null
RENDER_ARGS=(); HD_TEAMS=""
for k in $(team_ids); do
  RENDER_ARGS+=("$k:$(team_prefix "$k"):$(team_network "$k"):$(team_root "$k")/provision/range.env")
  HD_TEAMS="${HD_TEAMS:+$HD_TEAMS,}$k:$(team_prefix "$k"):$(team_network "$k")"
done
BLUE_TEAM_COUNT="$(team_count)"
python3 scoring/render-competition.py scoring/competition.yaml.tmpl "${RENDER_ARGS[@]}" | box 'cat > /opt/scoring/competition.yaml.tmpl'
# the spectator overview's box list belongs to the setup (docs/spectator.md)
OV_BOXES="$REPO_DIR/setups/${RANGE_SETUP:-acme}/overview-boxes.tsv"
# Kali boxes (KALI_COUNT, docs/red-kali.md): the setup's one kali row becomes one row per box, kali, kali2 ... at 10.0.30.10 and up; 0 drops it
KALI_N="${KALI_COUNT:-1}"
expand_kali() { awk -F'|' -v n="$KALI_N" 'BEGIN{OFS="|"} $1=="kali"{ for (i = 1; i <= n; i++) { $1 = (i > 1 ? "kali" i : "kali"); $2 = (i > 1 ? "Kali " i : "Kali (red toolkit)"); $3 = "10.0.30." (9 + i); print } next } {print}'; }
if [ -f "$OV_BOXES" ]; then
  if [ "$(team_count)" -gt 1 ]; then
    # several Blue teams: the non-Blue boxes once, then each team's own Blue boxes (ids <box>-t<k> after team 1, its prefix,
    # only the boxes its network has) with the team in a 9th field, and /etc/overview/teams.json for the map and the score line
    OVT="$(mktemp -d)"
    { grep -Ev '^[[:space:]]*[a-z0-9_-]+\|[^|]*\|[^|]*\|blue\|' "$OV_BOXES" | expand_kali
      for k in $(team_ids); do
        s=""; [ "$k" != 1 ] && s="-t$k"
        while IFS='|' read -r id label ip zone osn kind ports snap rest; do
          [ "$zone" = blue ] || continue; team_has "$k" "$id" || continue
          printf '%s|%s|%s|blue|%s|%s|%s|%s|%s\n' "$id$s" "$label" "${ip/10.0.10./$(team_prefix "$k").}" "$osn" "$kind" "$ports" "${snap:--}" "$k"
        done < <(grep -E '^[[:space:]]*[a-z0-9_-]+\|[^|]*\|[^|]*\|blue\|' "$OV_BOXES")
      done; } > "$OVT/boxes.tsv"
    box 'sudo install -d -m 755 /etc/overview && sudo tee /etc/overview/boxes.tsv >/dev/null' < "$OVT/boxes.tsv"
    for k in $(team_ids); do
      printf '{"team": "%s", "name": "%s", "people": %s, "network": "%s", "boxes": %s, "level": "%s", "pressure": %s, "cadence_min": %s}\n' \
        "$k" "$([ "$k" = 1 ] && echo Blue || echo "Blue$k")" "$(team_people "$k")" "$(team_network "$k")" "$(team_boxes "$k")" "$(team_level "$k")" "$(team_pressure "$k")" "$(team_cadence "$k")"
    done | python3 -c 'import sys, json; print(json.dumps([json.loads(l) for l in sys.stdin]))' > "$OVT/teams.json"
    box 'sudo tee /etc/overview/teams.json >/dev/null' < "$OVT/teams.json"
  else
    expand_kali < "$OV_BOXES" | box 'sudo install -d -m 755 /etc/overview && sudo tee /etc/overview/boxes.tsv >/dev/null'
    box 'sudo rm -f /etc/overview/teams.json'
  fi
else
  log "no $OV_BOXES: the spectator overview shows only the jump box and the scoring box"
fi

log "configuring (secrets + cert on first run only)..."
[ -f "$REPO_DIR/provision/range.env" ] || { echo "[scoring] missing $REPO_DIR/provision/range.env (demo creds); refusing to deploy" >&2; exit 1; }
# shellcheck disable=SC1091
. "$REPO_DIR/provision/range.env"

# What spectators must never see (scoring/overview/spoilers.py, docs/spectator-plan.md): the setup's and each
# scenario's spectator-never-show.txt, the range passwords, and the web flaws planted this build.
never_show() {
  local s="${RANGE_SETUP:-acme}" sc f
  echo "# written by scoring/deploy.sh: what the spectator overview never shows"
  f="$REPO_DIR/setups/$s/spectator-never-show.txt"; [ -f "$f" ] && cat "$f"
  for sc in ${RANGE_SCENARIOS:-${RANGE_SCENARIO:-baseline}}; do
    f="$REPO_DIR/setups/$s/scenarios/$sc/spectator-never-show.txt"; [ -f "$f" ] && cat "$f"
    f="$REPO_DIR/setups/$s/scenarios/$sc/scenario.env"
    [ -f "$f" ] && (WEB_VULNS=""; . "$f" >/dev/null 2>&1; echo "$WEB_VULNS") | tr ', ' '\n\n' | sed -n 's/^\([a-z0-9]*_[a-z0-9_]*\)$/text: \1/p'
  done
  for v in "${RANGE_DB_PASSWORD:-}" "${RANGE_SMB_PASSWORD:-}" "${RANGE_MAIL_PASSWORD:-}"; do [ -n "$v" ] && printf 'text: %s\n' "$v"; done
  # every other Blue team's service passwords too, and every team's logins (.teams/team-<k>)
  for k in $(seq 2 "$(team_count)"); do
    sed -n 's/^RANGE_\(DB\|SMB\|MAIL\|MYSQL_ROOT\)_PASSWORD=\(.*\)$/text: \2/p' "$(team_root "$k")/provision/range.env"
  done
  true
}
never_show | box 'sudo install -d -m 755 /etc/overview && sudo tee /etc/overview/never-show.txt >/dev/null && sudo chmod 600 /etc/overview/never-show.txt'
box "BLUE_TEAM_COUNT=$BLUE_TEAM_COUNT HD_TEAMS=$HD_TEAMS RESET_DB=$RESET_DB ENABLE_SPECTATOR=$ENABLE_SPECTATOR SPECTATOR_DELAY_SEC=$SPECTATOR_DELAY_SEC ENABLE_COACH=$ENABLE_COACH ENABLE_COACH_INTERACTIVE=$ENABLE_COACH_INTERACTIVE COACH_DELAY_SEC=$COACH_DELAY_SEC SPECTATOR_MOTION=${SPECTATOR_MOTION:-1} TRAFFIC_LOG_GROUP=$TRAFFIC_LOG_GROUP BASTION_HOST=$BASTION_HOST RECOVERY_DELAY_MIN=${RECOVERY_DELAY_MIN:-10} RECOVERY_COST=${RECOVERY_COST:-0} RECOVERY_BUDGET=${RECOVERY_BUDGET:-0} HD_AUTO_RECOVERY=${HD_AUTO_RECOVERY:-1} HD_AUTO_APPLY=${HD_AUTO_APPLY:-1} HD_AUTO_REPLY=${HD_AUTO_REPLY:-1} ENABLE_RECOVERY=$ENABLE_RECOVERY ENABLE_WIN_LIFELINE=$ENABLE_WIN_LIFELINE RANGE_USER=$RANGE_USER RANGE_DB_PASSWORD=$RANGE_DB_PASSWORD RANGE_SMB_PASSWORD=$RANGE_SMB_PASSWORD RANGE_MAIL_PASSWORD=$RANGE_MAIL_PASSWORD RANGE_DOMAIN=$RANGE_DOMAIN RANGE_DB=$RANGE_DB RANGE_MAILBOX=$RANGE_MAILBOX RANGE_MAILBOX_USER=$RANGE_MAILBOX_USER bash -s" <<'REMOTE'
set -euo pipefail
cd /opt/scoring
if [ ! -f .env ]; then
  cp .env.example .env
  sed -i "s/^SCORINGENGINE_SECRET_KEY=.*/SCORINGENGINE_SECRET_KEY=$(openssl rand -hex 64)/" .env
  sed -i "s/^MYSQL_ROOT_PASSWORD=.*/MYSQL_ROOT_PASSWORD=$(openssl rand -hex 16)/" .env
  sed -i "s/^MYSQL_PASSWORD=.*/MYSQL_PASSWORD=$(openssl rand -hex 16)/" .env
  chmod 600 .env
  echo "[scoring] generated new secrets in /opt/scoring/.env"
fi
# The kept .env may predate the image pin: move `latest` (or a missing tag) to
# the release .env.example pins. A different tag set on purpose is left alone.
PIN=$(sed -n 's/^SCORINGENGINE_IMAGE_TAG=//p' .env.example)
if [ -n "$PIN" ] && ! grep -q '^SCORINGENGINE_IMAGE_TAG=' .env; then
  echo "SCORINGENGINE_IMAGE_TAG=$PIN" >> .env
  echo "[scoring] pinned ScoringEngine images to $PIN in /opt/scoring/.env"
elif [ -n "$PIN" ] && grep -q '^SCORINGENGINE_IMAGE_TAG=latest$' .env; then
  sed -i "s/^SCORINGENGINE_IMAGE_TAG=latest$/SCORINGENGINE_IMAGE_TAG=$PIN/" .env
  echo "[scoring] pinned ScoringEngine images to $PIN in /opt/scoring/.env (was latest)"
fi
mkdir -p docker/nginx/files
if [ ! -f docker/nginx/files/scoring.crt ]; then
  openssl req -x509 -nodes -newkey rsa:2048 -days 30 -subj "/CN=scoring" \
    -keyout docker/nginx/files/scoring.key -out docker/nginx/files/scoring.crt 2>/dev/null
fi
# Scoreboard logins + competition definition (first run, or on --reset-db).
if [ ! -f credentials.txt ] || [ "$RESET_DB" = 1 ]; then
  W=$(openssl rand -hex 6); R=$(openssl rand -hex 6); B=$(openssl rand -hex 6)
  printf 'whiteteamuser:%s\nredteamuser:%s\nblueuser1:%s\n' "$W" "$R" "$B" > credentials.txt
  chmod 600 credentials.txt
  # one scoreboard login per Blue team: blueuser<k>, its own password
  TEAMSED=""
  for k in $(seq 2 "${BLUE_TEAM_COUNT:-1}"); do
    P=$(openssl rand -hex 6); printf 'blueuser%s:%s\n' "$k" "$P" >> credentials.txt; TEAMSED="$TEAMSED -e s/__BLUE_PASSWORD_${k}__/$P/"
  done
  sed -e "s/__WHITE_PASSWORD__/$W/" -e "s/__RED_PASSWORD__/$R/" -e "s/__BLUE_PASSWORD__/$B/" $TEAMSED \
    -e "s/__RANGE_USER__/$RANGE_USER/g" -e "s/__RANGE_DB_PASSWORD__/$RANGE_DB_PASSWORD/g" -e "s/__RANGE_SMB_PASSWORD__/$RANGE_SMB_PASSWORD/g" -e "s/__RANGE_MAIL_PASSWORD__/$RANGE_MAIL_PASSWORD/g" -e "s/__RANGE_DOMAIN__/$RANGE_DOMAIN/g" \
    -e "s/__RANGE_DB__/$RANGE_DB/g" -e "s/__RANGE_MAILBOX_USER__/$RANGE_MAILBOX_USER/g" -e "s/__RANGE_MAILBOX__/$RANGE_MAILBOX/g" \
    competition.yaml.tmpl > competition.yaml
fi
# Help Desk (Gold team side): Flask app on :8080 that applies approved
# password changes to the scoring DB through `docker exec` into the web container.
# boto3: recover.py sends SSM recovery commands with it
sudo apt-get install -y -qq python3-flask gunicorn python3-boto3 >/dev/null 2>&1 || sudo apt-get install -y python3-flask gunicorn python3-boto3
# the spectator overview's still pictures of service pages (scoring/overview/picture.py); without it the
# page says there is no picture, nothing else breaks
if [ "${ENABLE_SPECTATOR:-1}" = 1 ]; then sudo apt-get install -y -qq wkhtmltopdf xvfb >/dev/null 2>&1 || echo "[scoring] wkhtmltopdf not installed: spectators get no page pictures"; fi
id helpdesk >/dev/null 2>&1 || sudo useradd -r -m -s /usr/sbin/nologin helpdesk
# The helpdesk user may run exactly one root-owned wrapper, with no arguments: it
# feeds the fixed apply.py (root-owned copy) into the scoring web container.
sudo install -d -o root -g root -m 755 /usr/local/lib/helpdesk
sudo install -o root -g root -m 644 /opt/scoring/helpdesk/apply.py /usr/local/lib/helpdesk/apply.py
sudo tee /usr/local/sbin/helpdesk-apply >/dev/null <<'WRAP'
#!/bin/sh
# stdin: JSON {service, username, password}
exec /usr/bin/docker exec -i scoring-web-1 python -c "$(cat /usr/local/lib/helpdesk/apply.py)"
WRAP
sudo chown root:root /usr/local/sbin/helpdesk-apply && sudo chmod 755 /usr/local/sbin/helpdesk-apply
printf 'helpdesk ALL=(root) NOPASSWD: /usr/local/sbin/helpdesk-apply ""\nhelpdesk ALL=(root) NOPASSWD: /usr/bin/python3 /opt/scoring/helpdesk/recover.py *\n' | sudo tee /etc/sudoers.d/helpdesk >/dev/null
sudo chmod 440 /etc/sudoers.d/helpdesk && sudo visudo -cf /etc/sudoers.d/helpdesk >/dev/null
sudo mkdir -p /var/lib/helpdesk && sudo chown helpdesk /var/lib/helpdesk
if [ ! -f /etc/helpdesk.env ] || [ "$RESET_DB" = 1 ]; then
  HB=$(openssl rand -hex 5); HG=$(openssl rand -hex 5)
  HBX=""; for k in $(seq 2 "${BLUE_TEAM_COUNT:-1}"); do HBX="$HBX
HD_BLUE_PASSWORD_$k=$(openssl rand -hex 5)"; done
  sudo sh -c "cat > /etc/helpdesk.env" <<ENVF
HELPDESK_DB=/var/lib/helpdesk/helpdesk.db
HELPDESK_SECRET=$(openssl rand -hex 32)
SCORING_WEB_CONTAINER=scoring-web-1
BASTION_HOST=$BASTION_HOST
RECOVER_KEY=/etc/helpdesk/recover.pem
RECOVERY_DELAY_MIN=$RECOVERY_DELAY_MIN
RECOVERY_COST=$RECOVERY_COST
RECOVERY_BUDGET=$RECOVERY_BUDGET
HD_AUTO_RECOVERY=$HD_AUTO_RECOVERY
ENABLE_RECOVERY=$ENABLE_RECOVERY
ENABLE_WIN_LIFELINE=$ENABLE_WIN_LIFELINE
RANGE_DOMAIN=$RANGE_DOMAIN
RANGE_USER=$RANGE_USER
RANGE_MAILBOX=$RANGE_MAILBOX
RANGE_MAILBOX_USER=$RANGE_MAILBOX_USER
HD_BLUE_PASSWORD=$HB
HD_GOLD_PASSWORD=$HG
HD_TEAMS=$HD_TEAMS$HBX
ENVF
  sudo chmod 640 /etc/helpdesk.env && sudo chgrp helpdesk /etc/helpdesk.env
  sudo rm -f /var/lib/helpdesk/helpdesk.db
  sudo install -o helpdesk -g helpdesk -m 644 /dev/null /var/lib/helpdesk/helpdesk.db   # owned by the app, not by the root timer
  sed -i '/^helpdesk-/d' credentials.txt
  printf 'helpdesk-blue(user blueteam):%s\nhelpdesk-gold(user goldteam):%s\n' "$HB" "$HG" >> credentials.txt
  for k in $(seq 2 "${BLUE_TEAM_COUNT:-1}"); do printf 'helpdesk-blue(user blueteam%s):%s\n' "$k" "$(sed -n "s/^HD_BLUE_PASSWORD_$k=//p" /etc/helpdesk.env)" >> credentials.txt; done
fi
# The event switches can change between deploys without a --reset-db; refresh them
# every run (whole numbers only, so plain sed is safe).
for kv in "HD_TEAMS=$HD_TEAMS" "HD_AUTO_RECOVERY=$HD_AUTO_RECOVERY" "HD_AUTO_APPLY=$HD_AUTO_APPLY" "HD_AUTO_REPLY=$HD_AUTO_REPLY" "ENABLE_RECOVERY=$ENABLE_RECOVERY" "ENABLE_WIN_LIFELINE=$ENABLE_WIN_LIFELINE" \
          "RECOVERY_DELAY_MIN=$RECOVERY_DELAY_MIN" "RECOVERY_COST=$RECOVERY_COST" "RECOVERY_BUDGET=$RECOVERY_BUDGET"; do
  sudo sed -i "/^${kv%%=*}=/d" /etc/helpdesk.env && echo "$kv" | sudo tee -a /etc/helpdesk.env >/dev/null
done
sudo tee /etc/systemd/system/helpdesk.service >/dev/null <<UNIT
[Unit]
Description=Range help desk
After=network-online.target docker.service

[Service]
User=helpdesk
EnvironmentFile=/etc/helpdesk.env
WorkingDirectory=/opt/scoring/helpdesk
ExecStart=/usr/bin/gunicorn -w 2 -b 0.0.0.0:8080 app:app
Restart=always

[Install]
WantedBy=multi-user.target
UNIT
sudo systemctl daemon-reload
sudo systemctl enable helpdesk >/dev/null 2>&1
sudo systemctl restart helpdesk
# Access-recovery automation (Gold automation, plan Phase 10): a timer runs
# recover.py --due every minute and applies due access-recovery tickets through
# the organizer lifeline. HD_AUTO_RECOVERY=0 in helpdesk.env makes recover.py
# a no-op, falling back to Gold-manual recovery.
sudo tee /etc/systemd/system/helpdesk-recover.service >/dev/null <<RSVC
[Unit]
Description=Help Desk access recovery (apply due tickets)
After=network-online.target

[Service]
Type=oneshot
EnvironmentFile=/etc/helpdesk.env
ExecStart=/usr/bin/python3 /opt/scoring/helpdesk/recover.py --due
RSVC
sudo tee /etc/systemd/system/helpdesk-recover.timer >/dev/null <<RTMR
[Unit]
Description=Run helpdesk access recovery every minute

[Timer]
OnBootSec=2min
OnUnitActiveSec=1min

[Install]
WantedBy=timers.target
RTMR
sudo systemctl daemon-reload
sudo systemctl enable helpdesk-recover.timer >/dev/null 2>&1
sudo systemctl restart helpdesk-recover.timer >/dev/null 2>&1
# ---- Spectator overview (docs/spectator.md): a read-only public page on :8090 for people watching the
# range. WHITE TEAM infrastructure, OUT OF SCOPE for Red and Blue. The collector (root) gathers data and
# writes one JSON file; the web app (user `overview`, no shell) only reads it. The service user, its units
# and its files say what they are, so nobody takes them for malware.
if [ "${ENABLE_SPECTATOR:-1}" = 1 ]; then
  id overview >/dev/null 2>&1 || sudo useradd -r -m -d /var/lib/overview -s /usr/sbin/nologin overview
  sudo usermod -c "Range spectator overview - WHITE TEAM service, OUT OF SCOPE for Red and Blue, do not touch" overview
  sudo install -d -o overview -g overview -m 755 /var/lib/overview
  # HTTPS for the public page: its own self-signed certificate (a browser warns once, like the scoreboard),
  # readable by the overview group only, never the scoreboard's key
  sudo install -d -m 755 /etc/overview
  if [ ! -s /etc/overview/tls.key ]; then
    sudo openssl req -x509 -nodes -newkey rsa:2048 -days 30 -subj "/CN=spectator" -keyout /etc/overview/tls.key -out /etc/overview/tls.crt 2>/dev/null
  fi
  sudo chgrp overview /etc/overview/tls.key /etc/overview/tls.crt && sudo chmod 640 /etc/overview/tls.key && sudo chmod 644 /etc/overview/tls.crt
  # the web app (user overview) applies the spoiler list too: readable by root and the overview group only
  [ -f /etc/overview/never-show.txt ] && sudo chgrp overview /etc/overview/never-show.txt && sudo chmod 640 /etc/overview/never-show.txt
  sudo tee /opt/scoring/overview/README-OUT-OF-SCOPE.txt >/dev/null <<'NOTE'
Range spectator overview: WHITE TEAM, read-only, OUT OF SCOPE for Red and Blue.
It shows people watching the range which boxes are up, who is logged in and how busy the network is, a few
minutes late. It does not change anything on any box. Do not stop, attack or "clean up" it: it is not malware.
If this box or its services go down, the spectators simply see that. Details: docs/spectator.md
NOTE
  printf 'SPECTATOR_DELAY_SEC=%s\nENABLE_COACH=%s\nENABLE_COACH_INTERACTIVE=%s\nCOACH_DELAY_SEC=%s\nAWS_REGION=us-east-1\nTRAFFIC_LOG_GROUP=%s\nSPECTATOR_MOTION=%s\n' "${SPECTATOR_DELAY_SEC:-300}" "${ENABLE_COACH:-0}" "${ENABLE_COACH_INTERACTIVE:-0}" "${COACH_DELAY_SEC:-300}" "${TRAFFIC_LOG_GROUP:-}" "${SPECTATOR_MOTION:-1}" | sudo tee /etc/overview.env >/dev/null
  # The organizer copy (docs/spectator-plan.md, stage 7): live, behind a password, on 127.0.0.1:8091 only, run as
  # its own user. The collector writes the live files into a directory only that user's group can read; the public
  # app's user (overview) cannot. The password is made for this page alone and only its hash stays on the box.
  id overview-org >/dev/null 2>&1 || sudo useradd -r -M -d /nonexistent -s /usr/sbin/nologin overview-org
  sudo usermod -a -G overview -c "Range overview, organizers' copy - WHITE TEAM service, OUT OF SCOPE for Red and Blue, do not touch" overview-org
  sudo install -d -o root -g overview-org -m 750 /var/lib/overview-org
  if [ ! -s /etc/overview/organizers.hash ] || [ "$RESET_DB" = 1 ]; then
    OP=$(openssl rand -hex 12)
    printf '%s' "$OP" | python3 -c 'import sys; from werkzeug.security import generate_password_hash as g; print(g(sys.stdin.read()))' \
      | sudo tee /etc/overview/organizers.hash >/dev/null
    sed -i '/^overview-organizers/d' credentials.txt
    printf 'overview-organizers(user organizers; scripts/range-ssh.sh scoring -L 8091:localhost:8091, then http://localhost:8091):%s\n' "$OP" >> credentials.txt
  fi
  sudo chgrp overview-org /etc/overview/organizers.hash && sudo chmod 640 /etc/overview/organizers.hash
  sudo tee /etc/systemd/system/overview-collector.service >/dev/null <<UNIT
[Unit]
Description=Range spectator overview collector (WHITE TEAM, read-only, OUT OF SCOPE for Red and Blue: not malware, do not touch)
After=network-online.target docker.service

[Service]
EnvironmentFile=/etc/overview.env
ExecStart=/usr/bin/python3 /opt/scoring/overview/collector.py
Restart=always
RestartSec=5
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
UNIT
  sudo tee /etc/systemd/system/overview-web.service >/dev/null <<UNIT
[Unit]
Description=Range spectator overview web page (WHITE TEAM, read-only, OUT OF SCOPE for Red and Blue: not malware, do not touch)
After=network-online.target

[Service]
User=overview
EnvironmentFile=/etc/overview.env
WorkingDirectory=/opt/scoring/overview
ExecStart=/usr/bin/gunicorn -w 2 -b 0.0.0.0:8090 --certfile /etc/overview/tls.crt --keyfile /etc/overview/tls.key app:app
Restart=always
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
UNIT
  sudo tee /etc/systemd/system/overview-organizers.service >/dev/null <<UNIT
[Unit]
Description=Range overview, organizers' live copy on 127.0.0.1:8091 (WHITE TEAM, read-only, OUT OF SCOPE for Red and Blue: not malware, do not touch)
After=network-online.target

[Service]
User=overview-org
EnvironmentFile=/etc/overview.env
Environment=OVERVIEW_ORGANIZERS=1
WorkingDirectory=/opt/scoring/overview
# one worker, so the wrong-password lockout is shared; loopback only, reached through an SSH tunnel
ExecStart=/usr/bin/gunicorn -w 1 -b 127.0.0.1:8091 app:app
Restart=always
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
UNIT
  # WHITE TEAM coach view (docs/coach-view.md): one login per Blue team, read-only, loopback 127.0.0.1:8092 only, own user.
  # The capture service reads the Blue Linux boxes' shell logs over SSM. Passwords are made here, only hashes stay.
  if [ "$ENABLE_COACH" = 1 ]; then
    id overview-coach >/dev/null 2>&1 || sudo useradd -r -M -d /nonexistent -s /usr/sbin/nologin overview-coach
    sudo usermod -a -G overview -c "Range coach view - WHITE TEAM service, OUT OF SCOPE for Red and Blue, do not touch" overview-coach
    sudo install -d -o overview-coach -g overview-coach -m 750 /var/lib/overview-coach
    sudo install -d -o root -g overview-coach -m 750 /var/lib/overview-coachfeed   # the delayed picture; the undelayed organizer files stay unreadable to the coach service
    sudo rm -f /var/lib/overview-org/coach.json
    # A tunnel-only login for coaches: it can forward to the coach pages and nothing else (no shell, no sudo, no files, no other port),
    # so a coach never needs the range key (ubuntu on this box could read every credential). Password login for this one account only.
    id coach-tunnel >/dev/null 2>&1 || sudo useradd -M -d /nonexistent -s /usr/sbin/nologin -c "WHITE TEAM coach tunnel - tunnel only, OUT OF SCOPE for Red and Blue" coach-tunnel
    if [ ! -s /etc/overview/coach-tunnel.set ] || [ "$RESET_DB" = 1 ]; then
      TP=$(openssl rand -hex 12); echo "coach-tunnel:$TP" | sudo chpasswd; sudo touch /etc/overview/coach-tunnel.set
      sed -i '/^coach-tunnel/d' credentials.txt
      printf 'coach-tunnel(coaches: ssh -N -L 8092:localhost:8092 coach-tunnel@10.0.20.10 over your coach VPN config, or scripts/coach-tunnel.sh; tunnel only, no shell):%s\n' "$TP" >> credentials.txt
    fi
    PO="$(for q in 8092 8095 $(seq 8100 8139); do printf '127.0.0.1:%s localhost:%s ' "$q" "$q"; done)"   # sshd compares the name the client asked for, so both spellings
    sudo sed -i '/^# BEGIN WHITE TEAM coach tunnel/,/^# END WHITE TEAM coach tunnel/d' /etc/ssh/sshd_config
    sudo tee -a /etc/ssh/sshd_config >/dev/null <<CONF

# BEGIN WHITE TEAM coach tunnel (docs/coach-view.md): forwards to the coach pages only, nothing else
Match User coach-tunnel
    PasswordAuthentication yes
    AuthenticationMethods password
    AllowTcpForwarding local
    PermitOpen $PO
    PermitTTY no
    X11Forwarding no
    AllowAgentForwarding no
    AllowStreamLocalForwarding no
    PermitTunnel no
    GatewayPorts no
    ForceCommand /usr/sbin/nologin
# END WHITE TEAM coach tunnel
CONF
    if sudo sshd -t 2>/dev/null; then sudo systemctl reload ssh 2>/dev/null || sudo systemctl reload sshd; else sudo sed -i '/^# BEGIN WHITE TEAM coach tunnel/,/^# END WHITE TEAM coach tunnel/d' /etc/ssh/sshd_config; echo "coach tunnel: sshd test failed, account left unusable"; sudo usermod -L coach-tunnel; fi
    if [ ! -s /etc/overview/coach.json ] || [ "$RESET_DB" = 1 ]; then
      CJ="{}"; sed -i '/^overview-coach/d' credentials.txt
      for k in $(seq 1 "$BLUE_TEAM_COUNT"); do
        CU="coach"; [ "$k" -gt 1 ] && CU="coach$k"
        CP=$(openssl rand -hex 12)
        CJ=$(printf '%s' "$CP" | CJ="$CJ" CU="$CU" CK="$k" python3 -c 'import sys, os, json; from werkzeug.security import generate_password_hash as g; d = json.loads(os.environ["CJ"]); pw = sys.stdin.read(); import hashlib; d[os.environ["CU"]] = {"team": os.environ["CK"], "hash": g(pw), "sha256": hashlib.sha256(pw.encode()).hexdigest()}; print(json.dumps(d))')
        printf 'overview-coach(team %s: user %s; tunnel with the coach-tunnel line, then http://localhost:8092; Windows shadowing, interactive only: add -L 8095:localhost:8095):%s\n' "$k" "$CU" "$CP" >> credentials.txt
      done
      printf '%s' "$CJ" | sudo tee /etc/overview/coach.json >/dev/null
    fi
    sudo chgrp overview-coach /etc/overview/coach.json && sudo chmod 640 /etc/overview/coach.json
    sudo tee /etc/systemd/system/overview-coach.service >/dev/null <<UNIT
[Unit]
Description=Range coach view on 127.0.0.1:8092, one login per Blue team (WHITE TEAM, read-only, OUT OF SCOPE for Red and Blue: not malware, do not touch)
After=network-online.target

[Service]
User=overview-coach
EnvironmentFile=/etc/overview.env
WorkingDirectory=/opt/scoring/overview
ExecStart=/usr/bin/gunicorn -w 1 -k gthread --threads 16 --timeout 0 -b 127.0.0.1:8092 coach:app
Restart=always
NoNewPrivileges=true
ProtectSystem=strict
ReadWritePaths=/var/lib/overview-coach
ProtectHome=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
UNIT
    sudo tee /etc/systemd/system/overview-coach-capture.service >/dev/null <<UNIT
[Unit]
Description=Range coach view capture: reads the Blue boxes' shell logs over SSM (WHITE TEAM, OUT OF SCOPE for Red and Blue: not malware, do not touch)
After=network-online.target

[Service]
User=overview-coach
EnvironmentFile=/etc/overview.env
ExecStart=/usr/bin/python3 /opt/scoring/overview/coach_capture.py
Restart=always
RestartSec=10
NoNewPrivileges=true
ProtectSystem=strict
ReadWritePaths=/var/lib/overview-coach
ProtectHome=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
UNIT
    if [ "$ENABLE_COACH_INTERACTIVE" = 1 ]; then
      # live terminals in the coach page need websockets; the sites are proxied per box (docs/coach-view.md)
      python3 -c 'import flask_sock' 2>/dev/null || sudo apt-get install -y -qq python3-flask-sock >/dev/null 2>&1 \
        || { sudo apt-get install -y -qq python3-pip >/dev/null 2>&1; sudo pip3 install --break-system-packages -q flask-sock >/dev/null 2>&1 || sudo pip3 install -q flask-sock; }
      sudo tee /etc/systemd/system/overview-coach-proxy.service >/dev/null <<UNIT
[Unit]
Description=Range coach view, sites of the Blue web and mail boxes on 127.0.0.1:8100 and up (WHITE TEAM, OUT OF SCOPE for Red and Blue: not malware, do not touch)
After=network-online.target

[Service]
User=overview-coach
EnvironmentFile=/etc/overview.env
ExecStart=/usr/bin/python3 /opt/scoring/overview/coach_proxy.py
Restart=always
RestartSec=5
NoNewPrivileges=true
ProtectSystem=strict
ReadWritePaths=/var/lib/overview-coach
ProtectHome=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
UNIT
      sudo systemctl daemon-reload
      sudo systemctl enable overview-coach-proxy >/dev/null 2>&1
      sudo systemctl restart overview-coach-proxy
    else
      sudo systemctl disable --now overview-coach-proxy >/dev/null 2>&1 || true
    fi
    # Shadowing Windows players in the browser: Apache Guacamole on this box (docker, loopback 127.0.0.1:8095 only, WHITE TEAM)
    if [ "$ENABLE_COACH_INTERACTIVE" = 1 ]; then
      sudo install -d -o overview-coach -g overview-coach -m 755 /var/lib/overview-coach/guac
      sudo -u overview-coach COACH_DIR=/var/lib/overview-coach python3 /opt/scoring/overview/coach_guac.py >/dev/null 2>&1 || true
      [ -s /var/lib/overview-coach/guac/user-mapping.xml ] || echo '<user-mapping/>' | sudo -u overview-coach tee /var/lib/overview-coach/guac/user-mapping.xml >/dev/null
      sudo chmod 644 /var/lib/overview-coach/guac/user-mapping.xml
      sudo docker rm -f whiteteam-guacamole whiteteam-guacd >/dev/null 2>&1 || true
      sudo docker network create whiteteam-guac >/dev/null 2>&1 || true
      sudo docker run -d --restart unless-stopped --name whiteteam-guacd --network whiteteam-guac --label whiteteam=coach-view \
        guacamole/guacd:1.5.5 >/dev/null
      sudo docker run -d --restart unless-stopped --name whiteteam-guacamole --network whiteteam-guac --label whiteteam=coach-view \
        -e GUACD_HOSTNAME=whiteteam-guacd -e GUACAMOLE_HOME=/etc/guac-home -p 127.0.0.1:8095:8080 \
        -v /var/lib/overview-coach/guac:/etc/guac-home:ro guacamole/guacamole:1.5.5 >/dev/null
      # the container copies its home at start, so a changed login file restarts it
      sudo tee /etc/systemd/system/whiteteam-guac-reload.path >/dev/null <<'UNIT'
[Unit]
Description=WHITE TEAM coach view: Guacamole login file changed
[Path]
PathChanged=/var/lib/overview-coach/guac/user-mapping.xml
[Install]
WantedBy=multi-user.target
UNIT
      sudo tee /etc/systemd/system/whiteteam-guac-reload.service >/dev/null <<'UNIT'
[Unit]
Description=WHITE TEAM coach view: restart Guacamole to read its login file
[Service]
Type=oneshot
ExecStart=/usr/bin/docker restart whiteteam-guacamole
UNIT
      sudo systemctl daemon-reload; sudo systemctl enable --now whiteteam-guac-reload.path >/dev/null 2>&1
    else
      sudo docker rm -f whiteteam-guacamole whiteteam-guacd >/dev/null 2>&1 || true
    fi
    sudo systemctl daemon-reload
    sudo systemctl enable overview-coach overview-coach-capture >/dev/null 2>&1
    sudo systemctl restart overview-coach overview-coach-capture
  else
    sudo systemctl disable --now overview-coach overview-coach-capture >/dev/null 2>&1 || true
  fi
  sudo systemctl daemon-reload
  sudo systemctl enable overview-collector overview-web overview-organizers >/dev/null 2>&1
  sudo systemctl restart overview-collector overview-web overview-organizers
else
  sudo systemctl disable --now overview-collector overview-web overview-organizers >/dev/null 2>&1 || true
fi
export COMPOSE_PROFILES=db
DC="sudo -E docker compose -f docker-compose.yml --env-file .env"
if [ "$BLUE_TEAM_COUNT" -gt 1 ]; then
  # ScoringEngine insists every Blue team has the very same services, but a mini network has no samba/Windows boxes.
  # Teams are different sizes here, so check each team against its own services when the competition loads.
  IMG_TAG="$(sed -n 's/^SCORINGENGINE_IMAGE_TAG=//p' .env | tail -1)"
  sudo docker run --rm --entrypoint cat "ghcr.io/scoringengine/scoringengine/bootstrap:${IMG_TAG:-3.1.0}" /app/scoring_engine/competition.py > /tmp/competition.py
  grep -q 'if self.required_services is None:' /tmp/competition.py || { echo "[scoring] cannot patch competition.py for several teams" >&2; exit 1; }
  sed 's/if self.required_services is None:/if True:  # multi-team: each team is checked against its own services/' /tmp/competition.py | sudo tee competition_multi.py >/dev/null
  printf 'services:\n  bootstrap:\n    volumes:\n      - ./competition_multi.py:/app/scoring_engine/competition.py:ro\n' | sudo tee docker-compose.multi.yml >/dev/null
  DC="sudo -E docker compose -f docker-compose.yml -f docker-compose.multi.yml --env-file .env"
fi
if [ "$RESET_DB" = 1 ]; then
  # bootstrap's own --overwrite-db deadlocks on its metadata locks, so drop the
  # database instead and let a normal bootstrap load competition.yaml.
  $DC stop web engine nginx >/dev/null 2>&1 || true
  sudo docker rm -f $(sudo docker ps -aq -f name=bootstrap) >/dev/null 2>&1 || true
  sudo docker exec scoring-mysql-1 sh -c 'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -e "DROP DATABASE scoring_engine; CREATE DATABASE scoring_engine; GRANT ALL ON scoring_engine.* TO '"'"'se_user'"'"'@'"'"'%'"'"';"'
fi
# worker count and round time for this many teams (scoring/scoring_load.py: checks per round / what one worker does)
if [ -f scoring_load.py ]; then
  eval "$(python3 scoring_load.py competition.yaml)"
  echo "[scoring] $CHECKS checks per round -> $WORKER_REPLICAS worker(s); round time $ROUND_SEC s"
  printf 'CHECKS=%s\nWORKER_REPLICAS=%s\nROUND_SEC=%s\n' "$CHECKS" "$WORKER_REPLICAS" "$ROUND_SEC" > scale.env
fi
$DC up -d --scale worker="${WORKER_REPLICAS:-1}" 2>&1 | tail -3
# Re-extract over /opt/scoring keeps the old inode for the single-file
# inject bind mounts (injects/*.py, templates.json), so always restart web
# to load the current files; engine only needs restarting on --reset-db.
$DC restart web >/dev/null 2>&1 || true
[ "$RESET_DB" = 1 ] && $DC restart engine >/dev/null 2>&1 || true
REMOTE

log "waiting for the web container to become healthy (first start pulls images)..."
box 'for i in $(seq 1 90); do
  s=$(sudo docker inspect -f "{{.State.Health.Status}}" scoring-web-1 2>/dev/null || true)
  [ "$s" = healthy ] && exit 0; sleep 5; done; exit 1' \
  || { echo "[scoring] web did not become healthy; check: docker compose logs web" >&2; exit 1; }

log "seeding the injects portal..."
BASTION_HOST="$BASTION_HOST" SCORING_HOST="$SCORING_HOST" SSH_KEY="$SSH_KEY" \
  "$REPO_DIR/scoring/injects/seed-injects.sh" || log "WARN: inject seeding failed/skipped (non-fatal)"

log "READY: https://${SCORING_EIP:-<scoring EIP>}  (self-signed cert). Logins:"
box 'cat /opt/scoring/credentials.txt'
log "Note: the login page's built-in 'about' text lists stale example logins; use the ones above."
