#!/usr/bin/env bash
# Caldera box (10.0.30.20, Ubuntu 22.04): MITRE Caldera in Docker + a systemd
# timer that launches automated attack operations against the sandcat agents
# on the blue boxes. Idempotent. Logins land in /opt/caldera/credentials.txt.
set -euo pipefail
. /tmp/range.env
: "${CALDERA_VERSION:?}" "${CALDERA_IP:?}"
# The scenario's own adversary profiles override the range.env default
# (provision-range.sh exports SCENARIO_ADVERSARIES from the scenario's
# scenario.env; empty keeps the default).
if [ -n "${SCENARIO_ADVERSARIES:-}" ]; then
  CALDERA_ADVERSARIES="$SCENARIO_ADVERSARIES"
  export CALDERA_ADVERSARIES
fi
export DEBIAN_FRONTEND=noninteractive

# user_data tries to install these at first boot, but it can lose a race with the
# range DNS box coming up (the VPC resolver points at it), so install here too.
for _ in $(seq 1 20); do
  command -v docker >/dev/null && command -v git >/dev/null && break
  apt-get update -qq >/dev/null 2>&1 && apt-get install -y -qq docker.io git python3 >/dev/null 2>&1 || sleep 10
done
command -v docker >/dev/null || { echo "caldera: could not install docker" >&2; exit 1; }
systemctl enable --now docker >/dev/null 2>&1

mkdir -p /opt/caldera && cd /opt/caldera
if [ ! -d src/.git ] || [ "$(cat src.version 2>/dev/null)" != "$CALDERA_VERSION" ]; then
  rm -rf src
  git clone --quiet --depth 1 --branch "$CALDERA_VERSION" --recursive https://github.com/mitre/caldera.git src
  echo "$CALDERA_VERSION" > src.version
fi

# Credentials + keys: generated once, kept across re-runs.
if [ ! -f credentials.txt ]; then
  rnd() { head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 20; }
  umask 077
  { echo "RED_USER=red";   echo "RED_PASSWORD=$(rnd)";  echo "BLUE_USER=blue"; echo "BLUE_PASSWORD=$(rnd)"
    echo "API_KEY_RED=$(rnd)"; echo "API_KEY_BLUE=$(rnd)"; echo "CRYPT_SALT=$(rnd)"; echo "ENCRYPTION_KEY=$(rnd)"
    echo "UI=http://${CALDERA_IP}:8888"; } > credentials.txt
  umask 022
fi
set -a; . ./credentials.txt; set +a

# local.yml = upstream default.yml with our secrets and contact address.
cp src/conf/default.yml local.yml
sed -i -E \
  -e "s|^(api_key_red:).*|\1 ${API_KEY_RED}|" \
  -e "s|^(api_key_blue:).*|\1 ${API_KEY_BLUE}|" \
  -e "s|^(crypt_salt:).*|\1 ${CRYPT_SALT}|" \
  -e "s|^(encryption_key:).*|\1 ${ENCRYPTION_KEY}|" \
  -e "s|^(app.contact.http:).*|\1 http://${CALDERA_IP}:8888|" \
  -e "s|^([[:space:]]+)red: admin[[:space:]]*$|\1red: ${RED_PASSWORD}|" \
  -e "s|^([[:space:]]+)admin: admin[[:space:]]*$|\1admin: ${RED_PASSWORD}|" \
  -e "s|^([[:space:]]+)blue: admin[[:space:]]*$|\1blue: ${BLUE_PASSWORD}|" local.yml
grep -q "${API_KEY_RED}" local.yml && grep -q "${RED_PASSWORD}" local.yml || { echo "caldera: local.yml rewrite failed" >&2; exit 1; }
chmod 600 local.yml

# Build once per version (UI build + plugin fetch takes several minutes).
# WIN_BUILD=true cross-compiles the Windows sandcat agent, so the scenarios
# that put a stock agent on a Windows box (tier-7 encryptor on fs, tier-8
# payload on ws1) have one to download. The tag carries a -win suffix so an
# image cached before this flag existed is not silently reused.
CALDERA_IMAGE="caldera:${CALDERA_VERSION}-win"
if ! docker image inspect "$CALDERA_IMAGE" >/dev/null 2>&1; then
  docker build --quiet --build-arg TZ=UTC --build-arg WIN_BUILD=true -t "$CALDERA_IMAGE" src >/dev/null
fi
docker rm -f caldera >/dev/null 2>&1 || true

# Scenario content (abilities + adversary profiles): provision-range.sh ships
# the selected scenario's caldera/ directory here before this script runs.
# Bind-mounted into the stockpile data dir below; Caldera scans
# <plugin data>/abilities/**/*.yml and .../adversaries/**/*.yml at startup,
# so the scenario's profiles are present at boot without an image rebuild.
rm -rf /opt/caldera/scenario-content
mkdir -p /opt/caldera/scenario-content/abilities /opt/caldera/scenario-content/adversaries
if [ -d /tmp/scenario-caldera ]; then
  if [ -d /tmp/scenario-caldera/abilities ]; then
    cp -a /tmp/scenario-caldera/abilities/. /opt/caldera/scenario-content/abilities/
  fi
  if [ -d /tmp/scenario-caldera/adversaries ]; then
    cp -a /tmp/scenario-caldera/adversaries/. /opt/caldera/scenario-content/adversaries/
  fi
fi
rm -rf /tmp/scenario-caldera
SCEN_AB="$(find /opt/caldera/scenario-content/abilities -name '*.yml' 2>/dev/null | wc -l | tr -d ' ')"
SCEN_AD="$(find /opt/caldera/scenario-content/adversaries -name '*.yml' 2>/dev/null | wc -l | tr -d ' ')"

docker run -d --name caldera --restart unless-stopped -p 8888:8888 \
  -v /opt/caldera/local.yml:/usr/src/app/conf/local.yml:ro \
  -v /opt/caldera/scenario-content/abilities:/usr/src/app/plugins/stockpile/data/abilities/scenario:ro \
  -v /opt/caldera/scenario-content/adversaries:/usr/src/app/plugins/stockpile/data/adversaries/scenario:ro \
  "$CALDERA_IMAGE" >/dev/null   # no --insecure: that flag would load default.yml instead of local.yml

for _ in $(seq 1 120); do
  curl -s -o /dev/null -H "KEY: ${API_KEY_RED}" http://127.0.0.1:8888/api/v2/health && break; sleep 5
done
curl -sf -H "KEY: ${API_KEY_RED}" http://127.0.0.1:8888/api/v2/health >/dev/null \
  || { echo "caldera: server did not become healthy (docker logs caldera)" >&2; exit 1; }

# Attack scheduler.
install -m 755 /tmp/provision/caldera-attack.py /opt/caldera/attack.py
cat > /etc/caldera-attack.env <<ENV
CALDERA_URL=http://127.0.0.1:8888
CALDERA_API_KEY=${API_KEY_RED}
CALDERA_AGENT_GROUP=${CALDERA_AGENT_GROUP}
CALDERA_ADVERSARIES=${CALDERA_ADVERSARIES}
ENV
chmod 600 /etc/caldera-attack.env
cat > /etc/systemd/system/caldera-attack.service <<'UNIT'
[Unit]
Description=Launch the next Caldera attack operation
After=docker.service
[Service]
Type=oneshot
EnvironmentFile=/etc/caldera-attack.env
ExecStart=/usr/bin/python3 /opt/caldera/attack.py --wait 10 --next
UNIT
[ "${ENABLE_ATTACKS:-1}" = 0 ] && CALDERA_ATTACK_INTERVAL_MIN=0
[ -n "${GRACE_MIN:-}" ] && CALDERA_ATTACK_DELAY_MIN="$GRACE_MIN"   # grace period before the first scheduled attack
# Adaptive interval: the range.env value is only the default, used when no
# practice length is set. With one, space the rotation so every adversary runs
# about once inside the practice after the grace period. Either way it is scaled
# by TEMPO_PCT (the scenarios' difficulty: harder = shorter) and is never under
# 5 min. scripts/event-start.sh uses the same formula when it re-arms the timer.
if [ "${CALDERA_ATTACK_INTERVAL_MIN:-0}" -gt 0 ]; then
  TEMPO="${TEMPO_PCT:-100}"
  N_ADV="$(echo "${CALDERA_ADVERSARIES:-Discovery}" | tr ',' '\n' | grep -c '[^[:space:]]' || true)"
  SPAN=$(( ${PRACTICE_MIN:-0} - ${CALDERA_ATTACK_DELAY_MIN:-10} ))
  if [ "${PRACTICE_MIN:-0}" -gt 0 ] && [ "${N_ADV:-0}" -gt 0 ] && [ "$SPAN" -gt 0 ]; then
    IV=$(( SPAN * TEMPO / (N_ADV * 100) ))
  else
    IV=$(( CALDERA_ATTACK_INTERVAL_MIN * TEMPO / 100 ))
  fi
  [ "$IV" -lt 5 ] && IV=5
  CALDERA_ATTACK_INTERVAL_MIN="$IV"
fi
# Several Blue teams (docs/multi-team.md): TEAM_PRESSURES is "1:1.00 2:2.00" (boxes per player against a full 8-player team).
# Each team's rotation runs on its own timer and group, every 1/pressure as often (never under 5 min); with one team there is a
# single timer and nothing changes. Named operations (runsheet, by hand) take every group.
BASE_IV="$CALDERA_ATTACK_INTERVAL_MIN"
# global cap: N teams x CALDERA_OP_MIN minutes per operation on CALDERA_PARALLEL_OPS workers (same formula as scripts/range-timing.sh team_interval)
iv_for() { awk -v iv="$BASE_IV" -v p="$1" -v n="${#TP[@]}" -v op="${CALDERA_OP_MIN:-2}" -v par="${CALDERA_PARALLEL_OPS:-4}" 'BEGIN{ if (p < 0.5) p = 0.5; if (p > 2) p = 2; v = int(iv / p + 0.5); if (v < 5) v = 5; if (par < 1) par = 1; cap = n * op / par; c = int(cap); if (c < cap) c++; if (v < c) v = c; print v }'; }
# first attack of team index i is spread over one interval so teams do not all fire at once
off_for() { awk -v iv="$1" -v n="${#TP[@]}" -v i="$2" 'BEGIN{ if (n < 1) n = 1; print int(i * iv / n) }'; }
read -r -a TP <<<"${TEAM_PRESSURES:-}"
if [ "${#TP[@]}" -gt 1 ] && [ "${BASE_IV:-0}" -gt 0 ]; then
  echo "CALDERA_ALL_TEAMS=1" >> /etc/caldera-attack.env
  rm -f /etc/systemd/system/caldera-attack-t*.service /etc/systemd/system/caldera-attack-t*.timer
  IDX=-1
  for e in "${TP[@]}"; do
    IDX=$((IDX+1))
    k="${e%%:*}"; pr="${e#*:}"; g=prod; [ "$k" != 1 ] && g="prod-t$k"
    printf 'CALDERA_AGENT_GROUP=%s\nCALDERA_ALL_TEAMS=0\n' "$g" > "/etc/caldera-attack-t$k.env"; chmod 600 "/etc/caldera-attack-t$k.env"
    [ "$k" = 1 ] && { CALDERA_ATTACK_INTERVAL_MIN="$(iv_for "$pr")"; continue; }
    cat > "/etc/systemd/system/caldera-attack-t$k.service" <<UNIT
[Unit]
Description=Launch the next Caldera attack operation (Blue team $k)
After=docker.service
[Service]
Type=oneshot
EnvironmentFile=/etc/caldera-attack.env
EnvironmentFile=/etc/caldera-attack-t$k.env
ExecStart=/usr/bin/python3 /opt/caldera/attack.py --wait 10 --next
UNIT
    cat > "/etc/systemd/system/caldera-attack-t$k.timer" <<TIMER
[Unit]
Description=Scheduled Caldera attacks (Blue team $k, pressure $pr)
[Timer]
AccuracySec=1s
OnActiveSec=$(( ${CALDERA_ATTACK_DELAY_MIN:-10} + $(off_for "$(iv_for "$pr")" "$IDX") ))min
OnUnitActiveSec=$(iv_for "$pr")min
[Install]
WantedBy=timers.target
TIMER
  done
  # team 1's rotation is pinned to its own group too
  sed -i 's|^EnvironmentFile=/etc/caldera-attack.env$|EnvironmentFile=/etc/caldera-attack.env\nEnvironmentFile=/etc/caldera-attack-t1.env|' /etc/systemd/system/caldera-attack.service
fi
if [ "${CALDERA_ATTACK_INTERVAL_MIN:-0}" -gt 0 ]; then
  cat > /etc/systemd/system/caldera-attack.timer <<TIMER
[Unit]
Description=Scheduled Caldera attacks
[Timer]
AccuracySec=1s
OnActiveSec=${CALDERA_ATTACK_DELAY_MIN:-10}min
OnUnitActiveSec=${CALDERA_ATTACK_INTERVAL_MIN}min
[Install]
WantedBy=timers.target
TIMER
  systemctl daemon-reload
  if [ -n "${RUNSHEET:-}" ]; then
    # Runsheet build: the grace period counts from handover (T0), not from this
    # build. Install the timer but leave it stopped; scripts/event-start.sh
    # starts it (or replaces it with the runsheet's own Caldera schedule).
    systemctl disable --now 'caldera-attack*.timer' >/dev/null 2>&1 || true
    SCHED="attacks held for event-start.sh (runsheet ${RUNSHEET}; every ${CALDERA_ATTACK_INTERVAL_MIN} min, first ${CALDERA_ATTACK_DELAY_MIN:-10} min after T0)"
  else
    systemctl enable 'caldera-attack.timer' >/dev/null 2>&1; systemctl restart caldera-attack.timer
    for f in /etc/systemd/system/caldera-attack-t*.timer; do [ -f "$f" ] && { systemctl enable "$(basename "$f")" >/dev/null 2>&1; systemctl restart "$(basename "$f")"; }; done
    SCHED="attacks every ${CALDERA_ATTACK_INTERVAL_MIN} min (first in ${CALDERA_ATTACK_DELAY_MIN:-10})$([ "${#TP[@]}" -gt 1 ] && echo "; per-team cadence: $(for e in "${TP[@]}"; do printf 't%s=%smin ' "${e%%:*}" "$(iv_for "${e#*:}")"; done)")"
  fi
else
  systemctl daemon-reload
  systemctl disable --now caldera-attack.timer >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/caldera-attack.timer
  SCHED="scheduled attacks disabled (run scripts/caldera-attack.sh by hand)"
fi
echo "caldera: server healthy at http://${CALDERA_IP}:8888; ${SCHED}; scenario content: ${SCEN_AB} abilities, ${SCEN_AD} adversaries"
