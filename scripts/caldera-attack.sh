#!/usr/bin/env bash
# Drive the Caldera red-team automation from your laptop (over SSH via the bastion).
#
#   scripts/caldera-attack.sh creds              print Caldera UI logins + API key
#   scripts/caldera-attack.sh list               adversaries, agents, recent operations
#   scripts/caldera-attack.sh run Discovery      launch an operation now (names from `list`)
#   scripts/caldera-attack.sh next               launch the next one in the rotation
#   scripts/caldera-attack.sh pause | resume     stop / restart the scheduled attacks
#   scripts/caldera-attack.sh status             timer state + last scheduler runs
set -euo pipefail
S="$(cd "$(dirname "$0")" && pwd)/range-ssh.sh"
run() { "$S" caldera "$@"; }
case "${1:-}" in
  creds)  run 'sudo cat /opt/caldera/credentials.txt' ;;
  list)   run 'sudo sh -c ". /etc/caldera-attack.env; export CALDERA_URL CALDERA_API_KEY CALDERA_AGENT_GROUP; python3 /opt/caldera/attack.py --list"' ;;
  run)    shift; [ $# -gt 0 ] || { echo "usage: $0 run <Adversary name>..." >&2; exit 1; }
          args=""; for a in "$@"; do args+=" '$a'"; done
          run "sudo sh -c 'set -a; . /etc/caldera-attack.env; set +a; python3 /opt/caldera/attack.py$args'" ;;
  next)   run 'sudo systemctl start caldera-attack.service; sudo journalctl -u caldera-attack.service -n 5 --no-pager' ;;
  pause)  run 'sudo systemctl stop caldera-attack.timer; echo scheduled attacks paused' ;;
  resume) run 'sudo systemctl start caldera-attack.timer; echo scheduled attacks resumed' ;;
  status) run 'systemctl list-timers caldera-attack.timer --no-pager; sudo journalctl -u caldera-attack.service -n 10 --no-pager' ;;
  *) sed -n 2,11p "$0"; exit 1 ;;
esac
