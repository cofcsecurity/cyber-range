#!/usr/bin/env zsh
# scoring/injects/export-preserve.sh -- pull the ScoringEngine inject board off
# the range BEFORE `terraform destroy`, so the competition-level artifact
# (board in JSON/MD/CSV + the submitted deliverable files) survives.
#
# How it works:
#   1. Reach the scoring box over the bastion (ProxyJump) -- the box's SSH is
#      only open from the VPC, so a direct public-IP SSH is not possible.
#   2. Inside the SE **web** container, run the vendored export
#      (scoring/injects/export_injects.py, bound in at /opt/injects/). It reads
#      the live DB via app context (no HTTP, so no session-auth dependency) and
#      writes the board + a copy of the upload tree to a staging dir.
#   3. `docker cp` the staging dir to the box, then `scp` it to a local
#      persistent dir under $EXPORT_DEST/<timestamp>/.
#
# LIVE-GATED + NON-FATAL: if the box or stack is unreachable, the web container
# is absent, or the image lacks the inject models, this prints a reason and
# exits 0 -- it never blocks range-down's `terraform destroy`. Invoke it from
# range-down.sh BEFORE the destroy.
#
# Override any of these via the environment; defaults resolve from `terraform
# output` and the user's normal SSH setup (agent / ~/.ssh/config).
#   BASTION_HOST   bastion public IP            (default: terraform output)
#   SCORING_HOST   scoring box private IP       (default: terraform output)
#   BASTION_USER   ssh user for the bastion hop (default: ubuntu;
#                       the bastion AMI is an opaque ID, so confirm on first run)
#   SCORING_USER   ssh user for the scoring box (default: ubuntu; Ubuntu Jammy AMI)
#   SSH_KEY        optional explicit private key (default: normal SSH auth)
#   SE_WEB_CONTAINER  web container name        (default: auto-detect via docker ps)
#   EXPORT_DEST    local persistent dir         (default: ~/cyber-range/injects-exports)

set -uo pipefail

REPO_DIR="$(cd "$(dirname "$0")/../../" && pwd)"
cd "$REPO_DIR"

BASTION_HOST="${BASTION_HOST:-$(terraform output -raw bastion_public_ip 2>/dev/null || true)}"
SCORING_HOST="${SCORING_HOST:-$(terraform output -raw scoring_private_ip 2>/dev/null || true)}"
BASTION_USER="${BASTION_USER:-ubuntu}"
SCORING_USER="${SCORING_USER:-ubuntu}"
SSH_KEY="${SSH_KEY:-$([ -f "$HOME/Documents/range.pem" ] && echo "$HOME/Documents/range.pem")}"
SE_WEB_CONTAINER="${SE_WEB_CONTAINER:-}"
EXPORT_DEST="${EXPORT_DEST:-${HOME}/cyber-range/injects-exports}"
TS="$(date +%Y%m%d-%H%M%S)"
STAMP_DIR="${EXPORT_DEST}/${TS}"

log() { echo "[export-preserve] $*"; }

# --- Preconditions (skip, never fail, on any gap) ----------------------------
[ -z "$BASTION_HOST" ] && { log "SKIP: no bastion_public_ip (terraform state unavailable). Set BASTION_HOST to run the export."; exit 0; }
[ -z "$SCORING_HOST" ] && { log "SKIP: no scoring_private_ip (terraform state unavailable). Set SCORING_HOST to run the export."; exit 0; }

SSH_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=10 -o BatchMode=yes)
if [ -n "$SSH_KEY" ]; then
  [ -f "$SSH_KEY" ] || { log "SKIP: SSH_KEY set but not found at $SSH_KEY."; exit 0; }
  SSH_OPTS=(-i "$SSH_KEY" "${SSH_OPTS[@]}")
fi

JUMP="${BASTION_USER}@${BASTION_HOST}"
PROXY=(-o "ProxyCommand=ssh ${SSH_KEY:+-i $SSH_KEY -o IdentitiesOnly=yes} -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o BatchMode=yes -W %h:%p $JUMP")
TARGET="${SCORING_USER}@${SCORING_HOST}"

# Run a command on the scoring box via the bastion jump host.
ssh_box() { ssh "${SSH_OPTS[@]}" "${PROXY[@]}" "$TARGET" "$@"; }

# --- Reachability gate -------------------------------------------------------
if ! ssh_box 'command -v docker >/dev/null' >/dev/null 2>&1; then
  log "SKIP: scoring box ${SCORING_HOST} (via ${JUMP}) unreachable, or no docker, or SSH auth failed. Destroy will proceed."
  exit 0
fi

# --- Locate the SE web container --------------------------------------------
WEB="${SE_WEB_CONTAINER:-$(ssh_box "sudo docker ps --format '{{.Names}}' | grep -iE 'web' | head -1" 2>/dev/null || true)}"
if [ -z "$WEB" ]; then
  log "SKIP: no ScoringEngine web container found on ${SCORING_HOST} (is the scoring stack up?). Destroy will proceed."
  exit 0
fi
log "Exporting the inject board from container ${WEB} on ${SCORING_HOST} ..."

# --- Run the export inside the web container --------------------------------
# Literal staging path (no shell vars) keeps the remote quoting unambiguous.
# --include-files also copies the upload tree (submitted deliverables) out.
ssh_box "sudo docker exec ${WEB} bash -c '
  rm -rf /tmp/se-inject-export
  mkdir -p /tmp/se-inject-export/files
  python /opt/injects/export_injects.py --format json --out /tmp/se-inject-export/injects_board.json --include-files /tmp/se-inject-export/files
  python /opt/injects/export_injects.py --format md   --out /tmp/se-inject-export/injects_board.md
  python /opt/injects/export_injects.py --format csv  --out /tmp/se-inject-export/injects_board.csv
'" 2>&1 | sed 's/^/[export] /'

if ! ssh_box "sudo docker exec ${WEB} test -f /tmp/se-inject-export/injects_board.json" >/dev/null 2>&1; then
  log "SKIP: export produced no injects_board.json in ${WEB} (the image likely lacks the injects portal). Destroy will proceed."
  exit 0
fi

# --- Copy the artifact back to the local persistent dir ---------------------
mkdir -p "${STAMP_DIR}"
if ssh_box "sudo rm -rf /tmp/se-inject-export-host; sudo docker cp ${WEB}:/tmp/se-inject-export /tmp/se-inject-export-host" >/dev/null 2>&1 \
   && scp -rq "${SSH_OPTS[@]}" "${PROXY[@]}" "${TARGET}:/tmp/se-inject-export-host/." "${STAMP_DIR}/" >/dev/null 2>&1; then
  # Scoreboard results (every check of every round) straight from the DB.
  ssh_box "sudo docker exec scoring-mysql-1 sh -c 'mysql -uroot -p\"\$MYSQL_ROOT_PASSWORD\" scoring_engine -B -e \"SELECT r.number AS round, r.round_start, t.name AS team, s.name AS service, s.host, s.port, s.points, c.result, c.reason FROM checks c JOIN rounds r ON r.id=c.round_id JOIN services s ON s.id=c.service_id JOIN teams t ON t.id=s.team_id ORDER BY r.number, s.name\"'" \
    > "${STAMP_DIR}/scoreboard_checks.tsv" 2>/dev/null \
    && log "Preserved scoreboard results to ${STAMP_DIR}/scoreboard_checks.tsv" \
    || log "WARN: scoreboard results export failed (non-fatal)."
  log "Preserved inject board to ${STAMP_DIR} (board json/md/csv + uploaded files)."
  ssh_box "sudo rm -rf /tmp/se-inject-export-host /tmp/se-inject-export" >/dev/null 2>&1 || true
  echo "${STAMP_DIR}"
  exit 0
else
  log "WARN: export ran but could not be copied back to ${STAMP_DIR}. It may still be staged at ${SCORING_HOST}:/tmp/se-inject-export-host. Destroy will proceed."
  exit 0
fi
