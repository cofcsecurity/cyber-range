#!/usr/bin/env bash
# Is the range working? One command for a solo check after a build:
#   scripts/range-smoke.sh
# 1. every box answers over SSM (the lifeline Gold uses; also proves the agents are up)
# 2. network paths between the subnets (scripts/check-connectivity.sh)
# 3. each selected scenario's own checks (scripts/event-verify.sh)
# Read-only. Exits non-zero if anything failed. To watch a hit land, fire it by hand:
#   scripts/event-start.sh --fire <trigger>   and   --show to see the clock.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"; cd "$REPO"
FAIL=0
[ -f .range-selection.env ] && { set -a; . ./.range-selection.env; set +a; }
echo "=== SSM reachability ==="
boxes="web mail mysql samba dns mongo"; [ "${ENABLE_WINDOWS:-1}" != 0 ] && boxes="$boxes dc fs ws1 ws2"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
for b in $boxes; do   # in parallel: each check waits on its own SSM round trip
  ( out="$(scripts/gold-revive.sh "$b" --check 2>&1)" && echo "  ok   $b" > "$tmp/$b" || echo "  FAIL $b: $(echo "$out" | tail -1)" > "$tmp/$b" ) &
done
wait
for b in $boxes; do cat "$tmp/$b"; grep -q FAIL "$tmp/$b" && FAIL=1; done
echo "=== connectivity ==="
scripts/check-connectivity.sh || FAIL=1
echo "=== scenario checks ==="
scripts/event-verify.sh || FAIL=1
[ "$FAIL" = 0 ] && echo "smoke test: all good" || echo "smoke test: something failed (see FAIL lines above)"
exit "$FAIL"
