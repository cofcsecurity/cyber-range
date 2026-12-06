# shellcheck shell=bash
# Shared timing maths (sourced by range-select.sh and event-start.sh; the same
# formula is repeated in provision/caldera.sh, which runs on the Caldera box).
#
# range_interval PRACTICE GRACE N_ADV TEMPO_PCT BASE -> minutes between rotation attacks
#   With a practice length: spread the adversaries over what is left after the
#   grace period, so each runs about once. Without: the base interval. Either way
#   scaled by the difficulty tempo (harder = shorter), never under 5 minutes.
range_interval() {
  local p="$1" g="$2" n="$3" t="$4" base="$5" span iv
  span=$(( p - g ))
  if [ "$p" -gt 0 ] && [ "$n" -gt 0 ] && [ "$span" -gt 0 ]; then
    iv=$(( span * t / (n * 100) ))
  else
    iv=$(( base * t / 100 ))
  fi
  [ "$iv" -lt 5 ] && iv=5
  echo "$iv"
}
