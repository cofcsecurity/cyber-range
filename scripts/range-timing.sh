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

# team_interval BASE PRESSURE N_TEAMS [OP_MIN] [PARALLEL] [IDX] -> minutes between one team's attacks
#   Per-team pressure as before (1/pressure as often, pressure clamped 0.5-2, never under 5 minutes), then a
#   GLOBAL cap: N teams each run an operation of about OP_MIN minutes on PARALLEL Caldera workers, so no team
#   is attacked more often than ceil(N * OP_MIN / PARALLEL) minutes. At few teams the cap is under the 5 minute
#   floor and changes nothing; at hundreds "less often" follows by itself. No team count is hard-coded.
team_interval() {
  awk -v iv="$1" -v p="$2" -v n="$3" -v op="${4:-2}" -v par="${5:-4}" 'BEGIN{
    if (p < 0.5) p = 0.5; if (p > 2) p = 2; v = int(iv / p + 0.5); if (v < 5) v = 5
    if (par < 1) par = 1; cap = n * op / par; c = int(cap); if (c < cap) c++
    if (v < c) v = c; print v }'
}
# team_offset INTERVAL N_TEAMS IDX(0-based) -> minutes to delay this team's first attack, spreading teams over one interval
team_offset() { awk -v iv="$1" -v n="$2" -v i="$3" 'BEGIN{ if (n < 1) n = 1; print int(i * iv / n) }'; }
