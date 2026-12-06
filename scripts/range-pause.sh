#!/usr/bin/env bash
# Stop or start every range instance without destroying the range: overnight, or between two
# days of an event. Stopped instances cost only their disks, the NAT gateway and the public
# addresses (about a fifth of the running price; scripts/range-cost.sh shows both).
#
#   scripts/range-pause.sh stop      stop everything (state and disks are kept)
#   scripts/range-pause.sh start     start everything again (private and public addresses are kept)
#   scripts/range-pause.sh status
# After `start`, give the Windows boxes a few minutes; hits' clocks keep their wall-clock times,
# so run scripts/event-start.sh again (or --show) if a pause fell inside the event.
# The cheapest option is still scripts/range-down.sh when you will not use the range again.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"; cd "$SCRIPT_DIR/.."
[ -f scripts/range.env ] && . scripts/range.env
: "${AWS_PROFILE:?Set AWS_PROFILE (env or scripts/range.env)}"; export AWS_PROFILE AWS_PAGER=""
VPC="$(terraform state show -no-color aws_vpc.range 2>/dev/null | awk '$1=="id"{print $3}')"
[ -n "$VPC" ] || { echo "no range in terraform state (nothing to pause)" >&2; exit 1; }
ids() { aws ec2 describe-instances --filters "Name=vpc-id,Values=$VPC" "Name=instance-state-name,Values=$1" --query 'Reservations[].Instances[].InstanceId' --output text; }
case "${1:-status}" in
  stop)  i="$(ids running,pending)"; [ -n "$i" ] || { echo "nothing running"; exit 0; }
         aws ec2 stop-instances --instance-ids $i >/dev/null; echo "stopping $(echo $i | wc -w | tr -d ' ') instances. Start again with: scripts/range-pause.sh start";;
  start) i="$(ids stopped,stopping)"; [ -n "$i" ] || { echo "nothing stopped"; exit 0; }
         aws ec2 wait instance-stopped --instance-ids $i; aws ec2 start-instances --instance-ids $i >/dev/null
         echo "starting $(echo $i | wc -w | tr -d ' ') instances; Windows boxes need a few minutes";;
  status) for s in running stopped; do echo "$s: $(ids $s | wc -w | tr -d ' ')"; done;;
  *) sed -n 2,12p "$0"; exit 2;;
esac
