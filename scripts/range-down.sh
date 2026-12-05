#!/usr/bin/env zsh
# Tear down the cyber-range: terraform destroy -auto-approve
set -euo pipefail

# Shortcuts run with a minimal PATH; make sure aws/terraform are found.
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

# AWS_PROFILE comes from the environment, or from scripts/range.env (untracked,
# local to your machine: `AWS_PROFILE=<your-profile-name>`). See README.md.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
[ -f "$SCRIPT_DIR/range.env" ] && source "$SCRIPT_DIR/range.env"
AWS_PROFILE="${AWS_PROFILE:?Set AWS_PROFILE (env or scripts/range.env) to your AWS CLI profile for the range account (see README.md)}"
export AWS_PROFILE
EXPECTED_ACCOUNT="126301120351"

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_DIR"

LOG_DIR="$HOME/Library/Logs/cyber-range"
mkdir -p "$LOG_DIR"
LOG_FILE="$LOG_DIR/range-down-$(date +%Y%m%d-%H%M%S).log"

ACTUAL_ACCOUNT="$(aws sts get-caller-identity --query Account --output text 2>&1)" || {
  osascript -e "display notification \"AWS_PROFILE=$AWS_PROFILE failed to authenticate\" with title \"Cyber Range\" sound name \"Basso\""
  echo "Failed to resolve AWS identity for profile $AWS_PROFILE: $ACTUAL_ACCOUNT" | tee "$LOG_FILE"
  exit 1
}
if [ "$ACTUAL_ACCOUNT" != "$EXPECTED_ACCOUNT" ]; then
  osascript -e "display notification \"Wrong AWS account: got $ACTUAL_ACCOUNT, expected $EXPECTED_ACCOUNT\" with title \"Cyber Range\" sound name \"Basso\""
  echo "Refusing to run: AWS_PROFILE=$AWS_PROFILE resolved to account $ACTUAL_ACCOUNT, expected $EXPECTED_ACCOUNT" | tee "$LOG_FILE"
  exit 1
fi

osascript -e "display notification \"Destroying range under $AWS_PROFILE (account $ACTUAL_ACCOUNT) - this takes a few minutes, watch for the completion notification.\" with title \"Cyber Range\" subtitle \"Destroy started\""

# Durable inject-board export: pull the ScoringEngine inject board off the
# range BEFORE destroy so the competition-level artifact survives the ephemeral
# teardown. Live-gated + non-fatal: the hook always exits 0, so it never blocks
# the destroy (see scoring/injects/README.md).
if [ -x "$REPO_DIR/scoring/injects/export-preserve.sh" ]; then
  echo "Preserving inject board before destroy..." | tee -a "$LOG_FILE"
  "$REPO_DIR/scoring/injects/export-preserve.sh" 2>&1 | tee -a "$LOG_FILE" || \
    echo "WARN: inject export-preserve failed/skipped (live-gated); continuing destroy" | tee -a "$LOG_FILE"
fi

# Per-range S3 plant buckets (decision 2026-12-05): empty them before destroy
# so the staged plant objects do not outlive the range. The bucket resources
# themselves go with terraform destroy (force_destroy covers stragglers).
for b in $(aws s3api list-buckets --query "Buckets[?starts_with(Name,'range-plants-')].Name" --output text 2>/dev/null); do
  echo "Emptying S3 plant bucket $b..." | tee -a "$LOG_FILE"
  aws s3 rm "s3://$b" --recursive >/dev/null 2>&1 || \
    echo "WARN: could not empty $b; continuing destroy" | tee -a "$LOG_FILE"
done

STATUS=0
{
  echo "=== Range destroy started: $(date) ==="
  echo "AWS profile: $AWS_PROFILE (account $ACTUAL_ACCOUNT)"
  terraform destroy -input=false -auto-approve
  echo "=== Range destroy finished: $(date) ==="
} 2>&1 | tee -a "$LOG_FILE" || STATUS=$?

if [ "$STATUS" -eq 0 ]; then
  find "$REPO_DIR/vpn-configs" -name "*.conf" -delete 2>/dev/null || true   # keys for a range that no longer exists
  # Destroy can succeed while billable leftovers remain (e.g. volumes kept on termination)
  if "$REPO_DIR/scripts/check-leaks.sh" --expect-down 2>&1 | tee -a "$LOG_FILE"; then
    osascript -e 'display notification "Range destroyed, no leftovers found" with title "Cyber Range" sound name "Glass"'
  else
    osascript -e "display notification \"Range destroyed BUT leftover billable resources remain - see $LOG_FILE\" with title \"Cyber Range\" sound name \"Basso\""
    STATUS=2
  fi
else
  osascript -e "display notification \"Range destroy FAILED - see $LOG_FILE\" with title \"Cyber Range\" sound name \"Basso\""
fi

exit "$STATUS"
