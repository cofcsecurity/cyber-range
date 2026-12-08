#!/usr/bin/env bash
# Dead-man's switch for a live range test: destroys the range if the session that built it cannot (usage ran out, crash, laptop sleep ended).
# Runs on its own, with no other process needed. The laptop must stay on and online while it runs (it holds the Mac awake with caffeinate -s).
#
#   scripts/range-watchdog.sh [--minutes 150] [--dry-run]      run in the foreground; start it detached:
#       nohup caffeinate -s scripts/range-watchdog.sh > /dev/null 2>&1 &
#   files in the worktree root (all git-ignored):
#       .range-watchdog.pid / .range-watchdog.log / .range-watchdog.lock
#       .range-watchdog.deadline    epoch seconds; write a later one to extend
#       .range-watchdog.done        normal finish: the session destroyed and leak-checked itself; the watchdog exits quietly
#       .range-watchdog.fire        fire now
#       .range-live-progress.md     the session's list of checks verified so far (read for the note)
# On firing: account check (126301120351 only), scripts/range-down.sh (3 tries, back-off), scripts/check-leaks.sh --expect-down, delete
# .range-selection.env, write INCOMPLETE-LIVE-TEST.md, append a marked entry to docs/scale-plan.md (uncommitted), notify with osascript.
# It only runs the repo's own destroy path; nothing outside the range is touched. The session stops it LAST in a normal finish:
# touch .range-watchdog.done, then confirm the PID in .range-watchdog.pid is gone.
# Dry run (tests): no AWS, no destroy; the steps are only logged. RW_ACCOUNT overrides the account lookup, RW_POLL the poll seconds.
set -u
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
REPO="$(cd "$(dirname "$0")/.." && pwd)"; cd "$REPO"
MIN=150; DRY=0
while [ $# -gt 0 ]; do case "$1" in --minutes) MIN="$2"; shift;; --dry-run) DRY=1;; *) echo "unknown: $1" >&2; exit 2;; esac; shift; done
EXPECTED=126301120351; POLL="${RW_POLL:-20}"
LOG=.range-watchdog.log; LOCK=.range-watchdog.lock; DL=.range-watchdog.deadline; DONE=.range-watchdog.done; FIRE=.range-watchdog.fire
log() { echo "$(date '+%F %T') $*" >> "$LOG"; }
if ! mkdir "$LOCK" 2>/dev/null; then echo "watchdog already running (lock $LOCK)" >&2; exit 3; fi
trap 'rmdir "$LOCK" 2>/dev/null; rm -f .range-watchdog.pid' EXIT
echo $$ > .range-watchdog.pid
rm -f "$DONE" "$FIRE"
echo $(( $(date +%s) + MIN * 60 )) > "$DL"
log "armed: pid $$, deadline $(date -r "$(cat "$DL")" '+%F %T') ($MIN min)$([ "$DRY" = 1 ] && echo ', DRY RUN')"
reason=""
while :; do
  [ -f "$DONE" ] && { log "done sentinel seen: exiting quietly"; exit 0; }
  [ -f "$FIRE" ] && { reason="fire file"; break; }
  [ "$(date +%s)" -ge "$(cat "$DL" 2>/dev/null || echo 0)" ] && { reason="deadline"; break; }
  sleep "$POLL"
done
log "FIRING ($reason)"
status="range destroyed by the watchdog"; leak="not run"
acct="${RW_ACCOUNT:-}"; [ -n "$acct" ] || acct="$([ "$DRY" = 1 ] && echo "$EXPECTED" || AWS_PROFILE=mcguiretl aws sts get-caller-identity --query Account --output text 2>&1)"
if [ "$acct" != "$EXPECTED" ]; then
  status="REFUSED: AWS account is not $EXPECTED; the range was NOT destroyed, destroy it by hand (scripts/range-down.sh)"; log "$status"
else
  export AWS_PROFILE=mcguiretl; ok=0
  for t in 1 2 3; do
    log "destroy try $t"
    if [ "$DRY" = 1 ]; then log "dry run: would run scripts/range-down.sh"; ok=1; break; fi
    scripts/range-down.sh >> "$LOG" 2>&1 && { ok=1; break; }
    sleep $(( 60 * t ))
  done
  [ "$ok" = 1 ] || status="DESTROY FAILED after 3 tries: destroy it by hand (scripts/range-down.sh)"
  if [ "$DRY" = 1 ]; then log "dry run: would run scripts/check-leaks.sh --expect-down"; leak="dry run"
  else scripts/check-leaks.sh --expect-down >> "$LOG" 2>&1 && leak="clean (No leaks found)" || leak="LEAKS REPORTED: see $LOG"; fi
  [ "$DRY" = 1 ] || rm -f .range-selection.env
  log "$status; leak check: $leak"
fi
prog="(no progress file)"; [ -f .range-live-progress.md ] && prog="$(cat .range-live-progress.md)"
{ echo "# LIVE TEST DID NOT FINISH"; echo; echo "- when: $(date '+%F %T'), reason: $reason"; echo "- result: $status"; echo "- final leak check: $leak"
  echo "- the checks were not all run; whatever is not listed as verified below is still owed"; echo; echo "## Progress when it stopped"; echo; echo "$prog"; } > INCOMPLETE-LIVE-TEST.md
{ echo; echo "### LIVE TEST DID NOT FINISH ($(date '+%F'))"; echo; echo "The watchdog stopped the range ($reason). $status. Final leak check: $leak. Verified before it stopped, and what is still owed:"; echo; echo "$prog"; } >> docs/scale-plan.md
[ "$DRY" = 1 ] || osascript -e "display notification \"Live test did not finish: $status. Leak check: $leak\" with title \"Cyber Range watchdog\" sound name \"Basso\"" 2>/dev/null
log "finished"
exit 0
