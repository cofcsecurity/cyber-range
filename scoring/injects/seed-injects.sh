#!/usr/bin/env zsh
# scoring/injects/seed-injects.sh -- seed the ScoringEngine injects portal with
# the range's curated graded-inject catalog (scoring/injects/templates.json).
#
# Reached the same way as export-preserve.sh: over the bastion (ProxyJump) to
# the scoring box, then `docker exec` into the SE web container. The seeder
# (scoring/injects/seed_injects.py) writes Template + RubricItem rows directly
# into the DB via app context -- NOT the HTTP admin API, because that
# authenticates via Flask-Login sessions (no API tokens), so a headless HTTP
# seed on a fresh stack is unreliable.
#
# Idempotent: the seeder skips any template whose title already exists, so this
# is safe to re-run. Run it during stack bring-up, after the web
# container is healthy. Override the connection the same way as
# export-preserve.sh (BASTION_HOST / SCORING_HOST / BASTION_USER / SCORING_USER
# / SSH_KEY / SE_WEB_CONTAINER).

set -uo pipefail

REPO_DIR="$(cd "$(dirname "$0")/../../" && pwd)"
cd "$REPO_DIR"

BASTION_HOST="${BASTION_HOST:-$(terraform output -raw bastion_public_ip 2>/dev/null || true)}"
SCORING_HOST="${SCORING_HOST:-$(terraform output -raw scoring_private_ip 2>/dev/null || true)}"
BASTION_USER="${BASTION_USER:-ubuntu}"
SCORING_USER="${SCORING_USER:-ubuntu}"
SSH_KEY="${SSH_KEY:-$([ -f "$HOME/Documents/range.pem" ] && echo "$HOME/Documents/range.pem")}"
SE_WEB_CONTAINER="${SE_WEB_CONTAINER:-}"

die() { echo "[seed-injects] $*" >&2; exit 1; }

[ -z "$BASTION_HOST" ] && die "no bastion_public_ip (terraform state unavailable). Set BASTION_HOST."
[ -z "$SCORING_HOST" ] && die "no scoring_private_ip (terraform state unavailable). Set SCORING_HOST."

SSH_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=10 -o BatchMode=yes)
if [ -n "$SSH_KEY" ]; then
  [ -f "$SSH_KEY" ] || die "SSH_KEY set but not found at $SSH_KEY"
  SSH_OPTS=(-i "$SSH_KEY" "${SSH_OPTS[@]}")
fi

JUMP="${BASTION_USER}@${BASTION_HOST}"
PROXY=(-o "ProxyCommand=ssh ${SSH_KEY:+-i $SSH_KEY -o IdentitiesOnly=yes} -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o BatchMode=yes -W %h:%p $JUMP")
TARGET="${SCORING_USER}@${SCORING_HOST}"
ssh_box() { ssh "${SSH_OPTS[@]}" "${PROXY[@]}" "$TARGET" "$@"; }

ssh_box 'command -v docker >/dev/null' >/dev/null 2>&1 \
  || die "scoring box ${SCORING_HOST} (via ${JUMP}) unreachable, or no docker, or SSH auth failed."

WEB="${SE_WEB_CONTAINER:-$(ssh_box "sudo docker ps --format '{{.Names}}' | grep -iE 'web' | head -1" 2>/dev/null || true)}"
[ -z "$WEB" ] && die "no ScoringEngine web container found on ${SCORING_HOST} (is the stack up?)."

echo "[seed-injects] Seeding the injects portal in container ${WEB} ..."
# INJECT_START (ISO 8601, e.g. 2026-12-12T14:00:00-05:00) is the event start;
# each inject is released start_offset_min after it. Default: now.
# PRACTICE_MIN (minutes, from the selection's practice length): injects that
# release after T+PRACTICE_MIN are never released in a short practice, so they
# are not seeded (competition-mode plan 5A). 0 or unset = seed everything.
PM_OPT=""
# SCHEDULE_FIT=fit squeezes them into the practice instead (seed_injects.py --fit).
[ "${PRACTICE_MIN:-0}" -gt 0 ] 2>/dev/null && PM_OPT="--max-offset $PRACTICE_MIN"
[ -n "$PM_OPT" ] && [ "${SCHEDULE_FIT:-fit}" = fit ] && PM_OPT="$PM_OPT --fit"
ssh_box "sudo docker exec ${WEB} python /opt/injects/seed_injects.py /opt/injects/templates.json ${INJECT_START:+--start '$INJECT_START'} $PM_OPT" \
  || die "seeding failed -- see output above."

echo "[seed-injects] Done. The reviewer/submitter portal now has the range's graded injects."
