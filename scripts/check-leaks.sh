#!/usr/bin/env bash
# Read-only check for billable leftovers in the range account/region.
#   ./scripts/check-leaks.sh                 orphans + range resources running longer than MAX_RANGE_HOURS
#   ./scripts/check-leaks.sh --expect-down   additionally fail if ANY range resource still exists (use after destroy)
# Exits 1 if anything is found, 2 if AWS could not be queried. Changes nothing.
# AWS_PROFILE comes from the environment, or from scripts/range.env.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -z "${AWS_PROFILE:-}" ] && [ -f "$SCRIPT_DIR/range.env" ]; then source "$SCRIPT_DIR/range.env"; export AWS_PROFILE; fi

export AWS_PAGER=""
REGION="${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}"
MAX_RANGE_HOURS="${MAX_RANGE_HOURS:-12}"
EXPECT_DOWN=0
[ "${1:-}" = "--expect-down" ] && EXPECT_DOWN=1

ERRF="$(mktemp)"; trap 'rm -f "$ERRF"' EXIT
# a failed query must not read as "ok": note it and fail at the end
q() { aws --region "$REGION" "$@" --output text || echo "$2" >> "$ERRF"; }
aws --region "$REGION" sts get-caller-identity >/dev/null || { echo "ERROR cannot reach AWS (check AWS_PROFILE / credentials); nothing was checked" >&2; exit 2; }
CUTOFF="$(python3 -c "import datetime;d=datetime;print((d.datetime.now(datetime.timezone.utc)-d.timedelta(hours=$MAX_RANGE_HOURS)).strftime('%Y-%m-%dT%H:%M:%S'))")"
if [ "$EXPECT_DOWN" -eq 1 ]; then CUTOFF="9999-01-01T00:00:00"; fi

FOUND=0
report() { # $1 = label, $2 = ids (empty = ok)
  if [ -n "$2" ]; then FOUND=1; echo "LEAK  $1: $2"; else echo "ok    $1"; fi
}

report "unattached EBS volumes (billed while idle)" \
  "$(q ec2 describe-volumes --filters Name=status,Values=available --query 'Volumes[].VolumeId')"
report "unassociated Elastic IPs" \
  "$(q ec2 describe-addresses --query 'Addresses[?AssociationId==`null`].PublicIp')"
report "orphaned network interfaces" \
  "$(q ec2 describe-network-interfaces --filters Name=status,Values=available --query 'NetworkInterfaces[].NetworkInterfaceId')"
report "NAT gateways older than ${MAX_RANGE_HOURS}h" \
  "$(q ec2 describe-nat-gateways --filter Name=state,Values=available,pending --query "NatGateways[?CreateTime<='$CUTOFF'].NatGatewayId")"
report "running instances older than ${MAX_RANGE_HOURS}h" \
  "$(q ec2 describe-instances --filters Name=instance-state-name,Values=running,pending --query "Reservations[].Instances[?LaunchTime<='$CUTOFF'].InstanceId")"

if [ "$EXPECT_DOWN" -eq 1 ]; then
  report "range VPC still present" \
    "$(q ec2 describe-vpcs --filters Name=tag:Name,Values=range_vpc --query 'Vpcs[].VpcId')"
  report "S3 plant bucket still present (range-down.sh should empty+destroy it)" \
    "$(q s3api list-buckets --query "Buckets[?starts_with(Name,'range-plants-')].Name")"
fi

if [ -s "$ERRF" ]; then echo "ERROR these queries failed, results incomplete: $(tr '\n' ' ' < "$ERRF")" >&2; exit 2; fi
[ "$FOUND" -eq 0 ] && echo "No leaks found." || echo "Leaks found - see above."
exit "$FOUND"
