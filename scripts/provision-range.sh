#!/usr/bin/env bash
# Make the blue Linux boxes real services (DNS, MySQL, web, mail, Samba, Mongo).
# The boxes come from AMIs that are bare OS images, so this configures them over
# SSH via the bastion. Idempotent: safe to re-run. Run by range-up.sh after
# `terraform apply`; run by hand any time.
#
#   scripts/provision-range.sh            all boxes
#   scripts/provision-range.sh web mail   just those
#   scripts/provision-range.sh --batch 8  at most 8 boxes at once (default 5; every ssh goes through the one bastion,
#                                         so this is also the cap on its new connections); --stagger S starts
#                                         each box S seconds after the last (default 1 above 5 at once, else 0)
#
# Windows boxes (ad, fs, ws1, ws2) are not handled here: their EC2 user data
# sets them up (provision/windows-box.ps1.tftpl).
set -uo pipefail
while [ "${1:-}" = --batch ] || [ "${1:-}" = --stagger ]; do
  case "${2:-}" in ''|*[!0-9]*) echo "usage: $1 needs a whole number" >&2; exit 2;; esac
  [ "$1" = --batch ] && { [ "$2" -ge 1 ] || { echo "--batch needs at least 1" >&2; exit 2; }; PROVISION_JOBS="$2"; } || PROVISION_STAGGER="$2"
  shift 2
done
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_DIR"
export AWS_PAGER=""
# run by hand: use the saved build choice, so the scenario's web plugins and options stay as built
if [ -z "${RANGE_SCENARIO:-}" ] && [ -f .range-selection.env ]; then set -a; . ./.range-selection.env; set +a; fi
# one scenario or a stacked list are the same thing here: a list of one keeps old builds working
RANGE_SCENARIOS="${RANGE_SCENARIOS:-${RANGE_SCENARIO:-baseline}}"
RANGE_SCENARIO="${RANGE_SCENARIOS%% *}"
# plant toggles and red-behaviour switches reach each scenario's apply.sh through the environment
export RANGE_SETUP RANGE_SCENARIO RANGE_SCENARIOS PLANTS_OFF
export ENABLE_DESTRUCTIVE ENABLE_LOCKOUT ENABLE_RECOVERY ENABLE_WIN_LIFELINE ENABLE_LATERAL ENABLE_REHITS
export REHIT_MIN RECOVERY_DELAY_MIN RECOVERY_COST RECOVERY_BUDGET HD_AUTO_RECOVERY SPREAD CLOCK_START RUNSHEET PRACTICE_MIN TEMPO_PCT
BASTION="${BASTION_HOST:-$(terraform output -raw bastion_public_ip)}"
KEY="${SSH_KEY:-$HOME/Documents/range.pem}"
[ -f "$KEY" ] || { echo "SSH key not found: $KEY (set SSH_KEY)" >&2; exit 1; }
KH="$(mktemp)"; trap 'rm -f "$KH"' EXIT   # rebuilds reuse IPs, so don't trust/keep host keys
# Keepalives: a box that stops answering mid-session (out of memory, say) drops the connection after
# about a minute instead of holding it open for ever. ConnectTimeout also covers the banner exchange.
ALIVE="-o ServerAliveInterval=15 -o ServerAliveCountMax=4"
OPTS=(-i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=10 $ALIVE -o UserKnownHostsFile="$KH" -o StrictHostKeyChecking=no -o LogLevel=ERROR)
PROXY="ssh -i $KEY -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=10 $ALIVE -o UserKnownHostsFile=$KH -o StrictHostKeyChecking=no -o LogLevel=ERROR -W %h:%p ubuntu@$BASTION"
box() { local ip=$1 user=$2; shift 2; ssh -n "${OPTS[@]}" -o "ProxyCommand=$PROXY" "$user@$ip" "$@"; }
# direct (not via the bastion) when the target is the bastion itself
boxin() { local ip=$1 user=$2; shift 2; ssh "${OPTS[@]}" -o "ProxyCommand=$PROXY" "$user@$ip" "$@"; }

# web plugins: --web-vulns override from the selection, else the union of every
# selected scenario's default set (de-duplicated, order preserved)
if [ -n "${WEB_VULNS:-}" ]; then WEBV="$WEB_VULNS"; else
  WEBV=""
  for SC in $RANGE_SCENARIOS; do
    f="setups/${RANGE_SETUP:-acme}/scenarios/$SC/scenario.env"; [ -f "$f" ] || continue
    for v in $(. "$f"; echo "${WEB_VULNS:-}" | tr ',' ' '); do
      case ",$WEBV," in *",$v,"*) ;; *) WEBV="${WEBV:+$WEBV,}$v";; esac
    done
  done
fi
[ -z "$WEBV" ] && WEBV=none
# Caldera adversaries: the selection's union (range-select.sh), else the union
# of every selected scenario's own profiles. Passed to the caldera box as
# SCENARIO_ADVERSARIES (range.env is sourced after the environment).
CADV="${CALDERA_ADVERSARIES:-}"
if [ -z "$CADV" ]; then
  for SC in $RANGE_SCENARIOS; do
    f="setups/${RANGE_SETUP:-acme}/scenarios/$SC/scenario.env"; [ -f "$f" ] || continue
    a="$(. "$f"; echo "${CALDERA_ADVERSARIES:-}")"
    oldIFS=$IFS; IFS=','; for one in $a; do one="$(echo "$one" | xargs)"; [ -n "$one" ] && case ",$CADV," in *",$one,"*) ;; *) CADV="${CADV:+$CADV,}$one";; esac; done; IFS=$oldIFS
  done
fi

# Blue teams (docs/multi-team.md): the Blue rows below are made once per team, with the team's address prefix. A team's rows
# are named <box>.t<k> (team 1 keeps the plain names), and scripts/range-teams.py has made .teams/team-<k> for k >= 2.
. "$REPO_DIR/scripts/lib-teams.sh"
[ "$(team_count)" -gt 1 ] && python3 "$REPO_DIR/scripts/range-teams.py" "$BLUE_TEAMS" >/dev/null
ALL_BLUE_PREFIXES="$(for k in $(team_ids); do team_prefix "$k"; done | tr '\n' ' ')"
# order matters: dns first (others re-pick it), mysql before web
PLAN=()
for k in $(team_ids); do
  p="$(team_prefix "$k")"; s=""; [ "$k" != 1 ] && s=".t$k"
  PLAN+=("dns$s    $p.5   admin" "mysql$s  $p.20  ec2-user" "web$s    $p.10  ubuntu" "mail$s  $p.40  ubuntu")
  team_has "$k" samba && PLAN+=("samba$s  $p.30  ec2-user")
  PLAN+=("mongo$s  $p.80  ubuntu")
done
# Kali boxes for Red (docs/red-kali.md): kali, kali2 ... at 10.0.30.10 and up, ssh as kali with the range key (no SSM agent by design)
KALI_N="${KALI_COUNT:-1}"; [ "${ENABLE_KALI:-1}" = 0 ] && KALI_N=0
for n in $(awk -v n="$KALI_N" 'BEGIN{for(i=1;i<=n;i++)print i}'); do PLAN+=("kali$([ "$n" -gt 1 ] && echo "$n") 10.0.30.$((9 + n)) kali"); done
PLAN+=("caldera 10.0.30.20 ubuntu")   # red-team automation server (Docker build: several minutes)
for k in $(team_ids); do
  p="$(team_prefix "$k")"; s=""; [ "$k" != 1 ] && s=".t$k"
  PLAN+=("agents-web$s  $p.10 ubuntu" "agents-mail$s $p.40 ubuntu" "agents-mongo$s $p.80 ubuntu")   # Caldera foothold agents on the blue Linux boxes
  # Security Onion clients (no-op unless SO_MANAGER_IP is set; SO itself is on-prem)
  PLAN+=("so-dns$s    $p.5   admin" "so-mysql$s  $p.20  ec2-user" "so-web$s    $p.10  ubuntu" "so-mail$s   $p.40  ubuntu")
  team_has "$k" samba && PLAN+=("so-samba$s  $p.30  ec2-user")
  PLAN+=("so-mongo$s  $p.80  ubuntu")
done
# per-box accounts last, so earlier steps can still use the baked-in users
for k in $(team_ids); do
  p="$(team_prefix "$k")"; s=""; [ "$k" != 1 ] && s=".t$k"
  PLAN+=("users-dns$s    $p.5   admin" "users-web$s    $p.10  ubuntu" "users-mysql$s  $p.20  ec2-user")
  if [ "${ENABLE_COACH:-0}" = 1 ]; then   # WHITE TEAM coach view: staff logins in a labeled shared terminal (docs/coach-view.md)
    PLAN+=("wt-dns$s $p.5 admin" "wt-web$s $p.10 ubuntu" "wt-mysql$s $p.20 ec2-user" "wt-mail$s $p.40 ubuntu" "wt-mongo$s $p.80 ubuntu")
    team_has "$k" samba && PLAN+=("wt-samba$s $p.30 ec2-user")
  fi
  team_has "$k" samba && PLAN+=("users-samba$s  $p.30  ec2-user")
  PLAN+=("users-mail$s   $p.40  ubuntu" "users-mongo$s  $p.80  ubuntu" "users-bastion$s $BASTION   ubuntu")
done
# Box brokenness: a few ordinary admin snags per Blue Linux box (provision/box-brokenness.sh), applied last
if [ "${BOX_BROKENNESS:-off}" != off ]; then
  for k in $(team_ids); do
    p="$(team_prefix "$k")"; s=""; [ "$k" != 1 ] && s=".t$k"
    PLAN+=("brk-dns$s $p.5 admin" "brk-web$s $p.10 ubuntu" "brk-mysql$s $p.20 ec2-user" "brk-mail$s $p.40 ubuntu" "brk-mongo$s $p.80 ubuntu")
    team_has "$k" samba && PLAN+=("brk-samba$s $p.30 ec2-user")
  done
fi
PLAN+=("vpn    $BASTION    ubuntu")   # WireGuard on the bastion itself (skipped/disabled with ENABLE_VPN=0)
WANT=" ${*:-} "; FAIL=0

# One box (one PLAN row). Output goes to stdout, so the caller can run several at once and keep
# each box's lines together.
# One Kali box: its own red<N> login and a random password kept in .range-kali/ (git-ignored); the Red list is built from those files
# after the stage (no box named in it). Re-running keeps a box's password, so a re-run never locks Red out.
prov_kali() {
  local name="$1" ip="$2" user="$3" n pw ok=0
  n="${name#kali}"; n="${n:-1}"
  mkdir -p .range-kali; chmod 700 .range-kali
  [ -s ".range-kali/$name.pw" ] || { umask 077; openssl rand -base64 18 | tr -dc 'A-Za-z0-9' | cut -c1-16 > ".range-kali/$name.pw"; }
  pw="$(cat ".range-kali/$name.pw")"
  echo "[provision] $name ($ip)..."
  for _ in $(seq 1 60); do box "$ip" "$user" true 2>/dev/null && { ok=1; break; }; sleep 5; done
  [ "$ok" = 1 ] || { echo "[provision] $name: unreachable, skipping" >&2; return 1; }
  { printf 'export %q\n' "KALI_N=$n" "KALI_LOGIN=red$n" "KALI_PASSWORD=$pw"; cat provision/kali-red.sh; } | boxin "$ip" "$user" "$(remote_bash)" 2>&1 | grep -v -i "warning\|^$" | tail -2
  [ "${PIPESTATUS[1]}" -eq 0 ]
}
prov_row() {
  local row="$1" name ip user rc=0 ok base team troot
  read -r name ip user <<<"$row"
  case "$name" in kali|kali[0-9]*) prov_kali "$name" "$ip" "$user"; return;; esac
  base="${name%.t[0-9]*}"; team=1; [ "$base" != "$name" ] && team="${name##*.t}"
  troot="$(team_root "$team")"
  echo "[provision] $name ($ip)..."
  ok=0
  for _ in $(seq 1 60); do box "$ip" "$user" true 2>/dev/null && { ok=1; break; }; sleep 5; done
  [ "$ok" = 1 ] || { echo "[provision] $name: unreachable, skipping" >&2; return 1; }
  # SSM lifeline (decision 2026-12-05): idempotent agent check on every Linux box. Amazon Linux and
  # Ubuntu ship it; CentOS and Debian-family images do not, so install AWS's own package for them
  # (https://docs.aws.amazon.com/systems-manager/latest/userguide/manually-install-ssm-agent-linux.html).
  box "$ip" "$user" "R=${AWS_REGION:-us-east-1}; B=https://s3.\$R.amazonaws.com/amazon-ssm-\$R/latest
    if ! command -v amazon-ssm-agent >/dev/null 2>&1 && ! systemctl list-unit-files 2>/dev/null | grep -q ssm-agent; then
      if command -v dnf >/dev/null 2>&1 || command -v yum >/dev/null 2>&1; then
        P=\$(command -v dnf || command -v yum); sudo \$P install -y -q amazon-ssm-agent 2>/dev/null || sudo \$P install -y -q \$B/linux_amd64/amazon-ssm-agent.rpm
      elif command -v dpkg >/dev/null 2>&1; then
        curl -fsSL -o /tmp/ssm.deb \$B/debian_amd64/amazon-ssm-agent.deb && sudo dpkg -i /tmp/ssm.deb; rm -f /tmp/ssm.deb
      fi
    fi
    sudo systemctl enable --now amazon-ssm-agent 2>/dev/null || sudo systemctl enable --now snap.amazon-ssm-agent.amazon-ssm-agent.service 2>/dev/null; true" >/dev/null 2>&1 || true
  EXCL="--exclude=./web/vulns"; [ "$base" = web ] && EXCL=""   # scenario sources only go to the web box
  # ship provision/ (range.env + helper files such as the web app) to the box
  COPYFILE_DISABLE=1 tar -h --no-xattrs -C "$troot/provision" $EXCL --exclude='*.tftpl' --exclude='__pycache__' -cf - . | boxin "$ip" "$user" 'umask 077; rm -rf /tmp/provision && mkdir /tmp/provision && tar -xf - -C /tmp/provision && cp /tmp/provision/range.env /tmp/range.env' >/dev/null
  # the Caldera box also gets the selected scenario's abilities/adversaries
  # (provision/caldera.sh turns them into a bind-mounted stockpile dir)
  if [ "$base" = caldera ]; then
    boxin "$ip" "$user" 'rm -rf /tmp/scenario-caldera && mkdir -p /tmp/scenario-caldera' >/dev/null
    for SC in $RANGE_SCENARIOS; do
      cdir="setups/${RANGE_SETUP:-acme}/scenarios/$SC/caldera"; [ -d "$cdir" ] || continue
      COPYFILE_DISABLE=1 tar --no-xattrs -C "$cdir" -cf - . | boxin "$ip" "$user" 'tar -xf - -C /tmp/scenario-caldera' >/dev/null
    done
  fi
  script="$base"; USERS_BOX=""; USERS_B64=""; BREAK_BOX=""; PLAYER_USERS=""
  case "$base" in agents-*) script=caldera-agent;; so-*) script=so-client;; wt-*) script=whiteteam-shell;; brk-*) script=box-brokenness; BREAK_BOX="${base#brk-}";; users-*) script=users; USERS_BOX="${base#users-}"
    # the jump box gets one login per Blue player of this team (blue1.. / t<k>blue1..): a row for a player the team does not have is not created,
    # and a team larger than the roster is an error (add blue<N> rows to users.csv; teams 2 and up are made by scripts/range-teams.py)
    PLAYER_USERS=" $(team_users "$team") "
    USERS_B64="$(awk -F, -v b="$USERS_BOX" -v keep="$PLAYER_USERS" '$1==b && ($2 !~ /^(t[0-9]+)?blue[0-9]+$/ || index(keep, " " $2 " "))' "$troot/setups/${RANGE_SETUP:-acme}/users.csv" | base64 | tr -d '\n')";;
  esac
  if [ "$USERS_BOX" = bastion ]; then
    for u in $PLAYER_USERS; do
      awk -F, -v u="$u" '$1=="bastion" && $2==u {f=1} END{exit !f}' "$troot/setups/${RANGE_SETUP:-acme}/users.csv" || { echo "error: no jump box login $u in $troot/setups/${RANGE_SETUP:-acme}/users.csv (team $team has $(team_people "$team") players): add blue<N> rows" >&2; exit 1; }
    done
  fi
  # a team's Linux boxes (not its DNS box) are told to use the team's own resolver: the VPC's DHCP option names team 1's
  if [ "$team" != 1 ] && [ "$base" != dns ] && [ "$base" != users-bastion ] && [[ "$base" != so-* ]]; then
    { printf 'export %q\n' "TEAM_DNS=$(team_prefix "$team").5"; cat provision/resolver.sh; } | boxin "$ip" "$user" "$(remote_bash)" 2>&1 | tail -1
  fi
  # Teams past 10 are in the blue supernet 10.16.0.0/12: tell Red's containment guard (sim/guard.py) which /16 blocks this build added, so
  # the planted samples on those boxes may treat them as the range. Root-owned, never for a team within the first 10, and never wider than a /16.
  if [ "$team" -gt 10 ] && [ "$base" != users-bastion ] && [[ "$base" != so-* ]] && [[ "$base" != wt-* ]]; then
    blocks="$(for k in $(team_ids); do [ "$k" -gt 10 ] && echo "$(team_prefix "$k" | cut -d. -f1,2).0.0/16"; done | sort -u)"
    . "$_LIB_REPO/scripts/implant-lib.sh"; TEAM_ID="$team" impl_load "$(impl_box_of_ip "$ip")" shared   # this team's, this box's own marker path (docs/organizers/implant-names.md)
    printf '%s\n' "$blocks" | boxin "$ip" "$user" "sudo install -d -m 755 $IMPL_ETC && sudo tee $IMPL_MARKER >/dev/null && sudo chown root:root $IMPL_MARKER && sudo chmod 644 $IMPL_MARKER" 2>&1 | tail -1
  fi
  # NUM_CLIENTS controls how many WireGuard client configs are generated (consumed by provision/vpn.sh)
  # Default to 10 if not set (backward compatible: same behavior as before)
  NUM_CLIENTS="${NUM_CLIENTS:-10}"
  # Red's VPN configs: at least one per Kali box (default 3 as always); every one past 3 is added to the total so Blue's share stays the same
  . "$_LIB_REPO/scripts/lib-vpn.sh"; RED_VPN="$(red_vpn_count "${KALI_N:-1}" "${VPN_RED_CLIENTS:-}")"; [ "$RED_VPN" -gt 3 ] && NUM_CLIENTS=$(( NUM_CLIENTS + RED_VPN - 3 ))
  # settings go in on stdin, not the command line, so they stay out of the box's sudo log
  if { printf 'export %q\n' "NUM_CLIENTS=$NUM_CLIENTS" "VPN_RED_CLIENTS=$RED_VPN" "VPN_GOLD_CLIENTS=${VPN_GOLD_CLIENTS:-1}" "VPN_SPARES=${VPN_SPARES:-0}" "VPN_COACH_CLIENTS=$([ "${ENABLE_COACH:-0}" = 1 ] && echo "${VPN_COACH_CLIENTS:-$(team_ids | wc -l | tr -d " ")}" || echo 0)" "ENDPOINT=$BASTION" "ENABLE_VPN=${ENABLE_VPN:-1}" \
         "ENABLE_ATTACKS=${ENABLE_ATTACKS:-1}" "GRACE_MIN=${GRACE_MIN:-}" "PRACTICE_MIN=${PRACTICE_MIN:-0}" "TEMPO_PCT=${TEMPO_PCT:-100}" "RUNSHEET=${RUNSHEET:-}" "USERS_BOX=$USERS_BOX" "USERS_B64=$USERS_B64" \
         "WEB_VULNS=$WEBV" "SCENARIO_ADVERSARIES=$CADV" "SO_MANAGER_IP=${SO_MANAGER_IP:-}" "SO_MODE=${SO_MODE:-}" "SO_AGENT_URL=${SO_AGENT_URL:-}" "SO_SYSLOG_PORT=${SO_SYSLOG_PORT:-514}" \
         "KALI_COUNT=${KALI_N:-1}" "ENABLE_COACH_INTERACTIVE=${ENABLE_COACH_INTERACTIVE:-0}" "BOX_BROKENNESS=${BOX_BROKENNESS:-off}" "BREAK_BOX=$BREAK_BOX" "TEAM_ID=$team" "TEAM_PREFIX=$(team_prefix "$team")" "PLAYER_USERS=${PLAYER_USERS# }" "ALL_BLUE_PREFIXES=$ALL_BLUE_PREFIXES" "BLUE_TEAMS=${BLUE_TEAMS:-}" \
         "VPN_TEAM_SIZES=$(for k in $(team_ids); do team_people "$k"; done | tr '\n' ' ')" \
         "TEAM_PRESSURES=$(for k in $(team_ids); do echo "$k:$(team_pressure "$k")"; done | tr '\n' ' ')"
       cat "provision/$script.sh"; } | boxin "$ip" "$user" "$(remote_bash)" 2>&1 | grep -v -i "warning\|^$" | tail -2; then :; fi
  [ "${PIPESTATUS[0]}" -eq 0 ] || rc=1
  box "$ip" "$user" "sudo rm -rf /tmp/provision /tmp/range.env /tmp/scenario-caldera" 2>/dev/null
  return $rc
}

# Which rows run for this selection (the --only list, the option switches)
wanted() { # name ip -> 0 if this row should run
  local name="$1"; name="${name%.t[0-9]*}"; case "$name" in kali[0-9]*) name=kali;; esac   # "kali" means every Kali box
  [ "$WANT" = "  " ] || [[ "$WANT" == *" $name "* || "$WANT" == *" ${name%%-*} "* ]] || return 1
  [ "${ENABLE_CALDERA:-1}" = 0 ] && [ "$name" = caldera ] && return 1
  { [ "${ENABLE_BEACONS:-1}" = 0 ] || [ "${ENABLE_CALDERA:-1}" = 0 ]; } && [[ "$name" == agents-* ]] && return 1
  [ "${ENABLE_SO:-}" = 0 ] && [[ "$name" == so-* ]] && return 1
  [ "${SO_CLIENTS:-install}" = manual ] && [[ "$name" == so-* ]] && return 1   # Blue sets the clients up themselves
  if [[ "$name" == so-* && -z "${SO_MANAGER_IP:-}$(grep -E '^SO_MANAGER_IP=.+' provision/range.env 2>/dev/null)" ]]; then return 1; fi
  return 0
}
# Boxes are independent once the DNS box is up, so they are configured in stages and the rows of one
# stage run at the same time (PROVISION_JOBS at once, default 5; 1 = one at a time like before).
# The long pole is the Caldera image build, which now overlaps everything else in its stage.
#   1 dns   2 mysql mail samba mongo caldera   3 web (needs mysql)   4 agents, Security Onion clients   5 accounts   6 VPN
stage_of() {
  local n="${1%.t[0-9]*}"; set -- "$n"
  case "$1" in dns) echo 1;; mysql|mail|samba|mongo|caldera) echo 2;; web) echo 3;; agents-*|so-*) echo 4;; vpn) echo 6;; kali*) echo 2;; brk-*) echo 7;; *) echo 5;; esac   # vpn and users-bastion share the bastion's package lock
}
JOBS="${PROVISION_JOBS:-5}"; STAGGER="${PROVISION_STAGGER:-$([ "$JOBS" -gt 5 ] && echo 1 || echo 0)}"; OUT="$(mktemp -d)"; trap 'rm -f "$KH"; rm -rf "$OUT"' EXIT
# Progress marks for scripts/range-status.sh, only when range-up.sh asks (RANGE_PROGRESS_MARKS=1):
# "#progress step=<n>/<total> label=..." before each stage and each scenario hook.
STEP=0; STEPS=0
if [ "${RANGE_PROGRESS_MARKS:-0}" = 1 ]; then
  for stage in 1 2 3 4 5 6 7; do
    for row in "${PLAN[@]}"; do read -r name ip user <<<"$row"; if [ "$(stage_of "$name")" = "$stage" ] && wanted "$name"; then STEPS=$((STEPS + 1)); break; fi; done
  done
  if [ -z "${*:-}" ]; then for k in $(team_ids); do for SC in $RANGE_SCENARIOS; do [ -x "$(team_root "$k")/setups/${RANGE_SETUP:-acme}/scenarios/$SC/apply.sh" ] && STEPS=$((STEPS + 1)); done; done; fi
fi
# Time limit per box: a box that is still going after this is stopped (its job and every process it
# started) and counted as failed, so one dead box cannot hold up its stage and the rest of the build.
# Seconds; PROVISION_BOX_TIMEOUT (default 20 min), Caldera PROVISION_CALDERA_TIMEOUT (default 35 min,
# it builds an image).
# The remote half of a row. Killing the local ssh does not stop what it started on the box, so the remote script runs under
# `timeout` (a backstop a little past the row's limit, killing its whole process group) and carries a tag the watchdog can
# name: on a timeout the watchdog asks the box to stop exactly that run, so the next row on that host starts clean.
remote_bash() { echo "sudo timeout -k 15 $(( ${PROV_LIM:-1200} + 30 )) env PROV_TAG=${PROV_TAG:-none} bash -s"; }
limit_of() { case "$1" in caldera) echo "${PROVISION_CALDERA_TIMEOUT:-2100}";; *) echo "${PROVISION_BOX_TIMEOUT:-1200}";; esac; }
tree_of() { local p; echo "$1"; for p in $(pgrep -P "$1"); do tree_of "$p"; done; }
# on a timeout: stop what the row left running on the box (the tag names this run only)
stop_remote() { local r="$1" n="$2" ip user tag; read -r _ ip user <<<"$r"; tag="$(cat "$OUT/$n.tag" 2>/dev/null)"; [ -n "$tag" ] || return 0
  box "$ip" "$user" "sudo pkill -TERM -f 'PROV_TAG=$tag'; sleep 2; sudo pkill -KILL -f 'PROV_TAG=$tag'; true" >/dev/null 2>&1 || true; }
kill_tree() { local all; all="$(tree_of "$1")"; kill -TERM $all 2>/dev/null || true; }   # the whole tree at once, so nothing carries on
running() { local c=0 p; for p in "$@"; do kill -0 "$p" 2>/dev/null && c=$((c + 1)); done; echo "$c"; }
FAILED=()
step_mark() { [ "${RANGE_PROGRESS_MARKS:-0}" = 1 ] || return 0; STEP=$((STEP + 1)); echo "#progress step=$STEP/$STEPS label=\"$1\" t=$(date +%s)"; }
run_stage() {
  local stage="$1"; local names=() rows=() i pids dogs

  for row in "${PLAN[@]}"; do
    read -r name ip user <<<"$row"
    if [ "$(stage_of "$name")" = "$stage" ] && wanted "$name"; then names+=("$name"); rows+=("$row"); fi
  done
  [ ${#names[@]} -gt 0 ] || return 0
  step_mark "stage $stage: ${names[*]}"
  i=0; pids=(); dogs=(); hosts=()
  while [ $i -lt ${#names[@]} ]; do
    n="${names[$i]}"; r="${rows[$i]}"; lim="$(limit_of "$n")"; read -r _ hip _ <<<"$r"
    # one row per host at a time: two rows on one box share /tmp/provision, /tmp/range.env, sshd_config and the jail file
    # wait for a free slot and a free host; the live lists are pruned each poll, so the cost is JOBS per row, not rows
    while :; do
      lp=(); lh=(); busy=0
      for j in "${!pids[@]}"; do
        kill -0 "${pids[$j]}" 2>/dev/null || continue
        lp+=("${pids[$j]}"); lh+=("${hosts[$j]}"); [ "${hosts[$j]}" = "$hip" ] && busy=1
      done
      pids=(${lp[@]+"${lp[@]}"}); hosts=(${lh[@]+"${lh[@]}"})
      [ "$busy" = 0 ] && [ "${#pids[@]}" -lt "$JOBS" ] && break
      sleep 1
    done
    [ "$STAGGER" -gt 0 ] && [ "$i" -gt 0 ] && sleep "$STAGGER"
    ( PROV_TAG="prov-$n-$$-$RANDOM" PROV_LIM="$lim"; export PROV_TAG PROV_LIM; echo "$PROV_TAG" > "$OUT/$n.tag"; prov_row "$r" > "$OUT/$n.log" 2>&1; echo $? > "$OUT/$n.rc" ) &
    p=$!; pids+=("$p"); hosts+=("$hip")
    ( sleep "$lim"; if kill -0 "$p" 2>/dev/null; then echo "$lim" > "$OUT/$n.timeout"; stop_remote "$r" "$n"; kill_tree "$p"; fi ) &
    dogs+=("$!")
    i=$((i+1))
  done
  for p in "${pids[@]}"; do wait "$p" 2>/dev/null; done
  for d in "${dogs[@]}"; do kill_tree "$d"; wait "$d" 2>/dev/null; done
  for n in "${names[@]}"; do
    cat "$OUT/$n.log"
    if [ -f "$OUT/$n.timeout" ]; then
      t="$(cat "$OUT/$n.timeout")"; [ "$t" -ge 60 ] && t="$((t / 60)) min" || t="$t s"
      echo "[provision] $n: timed out after $t and was stopped" >&2
      FAIL=1; FAILED+=("$n (timed out)")
    elif [ "$(cat "$OUT/$n.rc" 2>/dev/null || echo 1)" != 0 ]; then
      FAIL=1; FAILED+=("$n")
    fi
  done
}
for stage in 1 2 3 4 5 6; do run_stage "$stage"; done
# The Red credential list (docs/red-kali.md): login and password, one line each, in no box order and with no box named (give it to Red as
# one list). Built from every Kali box of this build that has a saved password, so a partial re-run still writes the whole list.
if [ "${KALI_N:-0}" -gt 0 ] && [ -z "${*:-}" ] || [[ " ${*:-} " == *" kali "* ]]; then
  mkdir -p handout; chmod 700 handout
  for n in $(awk -v n="${KALI_N:-0}" 'BEGIN{for(i=1;i<=n;i++)print i}'); do f=".range-kali/kali$([ "$n" -gt 1 ] && echo "$n").pw"; [ -s "$f" ] && echo "red$n $(cat "$f")"; done | sort -R > handout/red-credentials.txt
  chmod 600 handout/red-credentials.txt
fi
# scenario hooks: plant every selected scenario's weaknesses, in order
# (setups/<setup>/scenarios/<name>/apply.sh). Each inherits the red-behaviour
# switches and PLANTS_OFF from the environment exported above.
if [ -z "${*:-}" ]; then
  # once per team: a team's hooks run from its own view of the repo (.teams/team-<k>: its prefix and passwords written
  # into a copy of the scenarios), so they plant on that team's boxes only
  for k in $(team_ids); do
    troot="$(team_root "$k")"; tag=""; [ "$k" != 1 ] && tag=" (team $k)"
    for SC in $RANGE_SCENARIOS; do
      HOOK="$troot/setups/${RANGE_SETUP:-acme}/scenarios/$SC/apply.sh"
      [ -x "$HOOK" ] || continue
      step_mark "scenario $SC$tag"
      echo "[provision] scenario ${SC}${tag}..."
      # difficulty per team: re-hits come 1/pressure as often (never under 5 min) and destructive actions stay off for a team
      # whose load is under 0.8 (docs/multi-team.md); with one default team these are the values in the environment
      RH="${REHIT_MIN:-}"; DS="${ENABLE_DESTRUCTIVE:-}"
      if [ "$(team_count)" -gt 1 ] || [ "$(team_pressure "$k")" != 1.00 ]; then
        RH="$(awk -v b="${REHIT_MIN:-30}" -v p="$(team_pressure "$k")" 'BEGIN{ if (p < 0.5) p = 0.5; if (p > 2) p = 2; v = int(b / p + 0.5); if (v < 5) v = 5; print v }')"
        [ "$(awk -v p="$(team_pressure "$k")" 'BEGIN{ print (p < 0.8) }')" = 1 ] && DS=0
      fi
      REHIT_MIN="$RH" ENABLE_DESTRUCTIVE="$DS" RANGE_SCENARIO="$SC" BASTION_HOST="$BASTION" BLUE_PREFIX="$(team_prefix "$k")" TEAM_ID="$k" "$HOOK" || { FAIL=1; FAILED+=("scenario $SC$tag"); }
    done
  done
fi
# box brokenness (docs/box-brokenness.md): last of all, after the scenario hooks, so nothing the build itself needs is broken yet
[ -z "${*:-}" ] && run_stage 7
if [ ${#FAILED[@]} -gt 0 ]; then
  echo "[provision] finished with failures: $(IFS=,; echo "${FAILED[*]}" | sed 's/,/, /g')" >&2
  echo "[provision] re-run just those with: scripts/provision-range.sh <name>..." >&2
else
  echo "[provision] finished: every box is set up"
fi
exit $FAIL
