#!/usr/bin/env bash
# Kill switch for the planted scenario implants. Run from the organizer's
# laptop, against a live range.
#
#   scripts/scenario-stop.sh           stop everything: write the stop flag on
#                                      every Linux blue box and pause the
#                                      Caldera attack timer
#   scripts/scenario-stop.sh --resume  clear the flag and resume the timer
#
# Implants poll the flag (sim/guard.py, sim/Guard.ps1) and exit within a few
# seconds; the Caldera timer pause stops any further scheduled operations.
#
# Windows boxes (fs .50, ws1 .15, ws2 .25) have no SSH channel: pausing the
# timer stops future Caldera triggers, and a Windows implant that is already
# running exits when it next checks its flag. To stop one mid-run, write
# the box's stop flag (printed at the end) over RDP, or run the scenario's stop
# ability through Caldera while its agent is alive. Each scenario's ANSWERS.md
# lists the flag paths.
#
# Env: SSH_KEY (default ~/Documents/range.pem), BASTION_HOST (default: terraform output).
set -uo pipefail
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"; cd "$REPO_DIR"
KEY="${SSH_KEY:-$HOME/Documents/range.pem}"
[ -f "$KEY" ] || { echo "SSH key not found: $KEY (set SSH_KEY)" >&2; exit 1; }
BASTION="${BASTION_HOST:-$(terraform output -raw bastion_public_ip 2>/dev/null)}"
[ -n "$BASTION" ] || { echo "no bastion IP: set BASTION_HOST or run terraform output" >&2; exit 1; }
KH="$(mktemp)"; MUXD="$(mktemp -d)"
trap 'rm -rf "$KH" "$MUXD"' EXIT
OPTS=(-i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=10 -o UserKnownHostsFile="$KH" -o StrictHostKeyChecking=no -o LogLevel=ERROR)
PROXY="ssh -i $KEY -o IdentitiesOnly=yes -o UserKnownHostsFile=$KH -o StrictHostKeyChecking=no -o LogLevel=ERROR -o ControlMaster=auto -o ControlPersist=900 -o ControlPath=$MUXD/mux -W %h:%p ubuntu@$BASTION"
box() { local ip=$1 user=$2; shift 2; ssh -n "${OPTS[@]}" -o "ProxyCommand=$PROXY" "$user@$ip" "$@"; }

MODE=stop; RESTORE_BOX=""
case "${1:-}" in
  --resume) MODE=resume ;;
  --restore) MODE=restore; RESTORE_BOX="${2:-}"; [ -n "$RESTORE_BOX" ] || { echo "usage: $0 --restore <box>  (box = web mail mysql samba dns mongo, or an IP)" >&2; exit 2; } ;;
  "") ;;
  *) echo "usage: $0 [--resume | --restore <box>]" >&2; exit 2 ;;
esac

# Each box has its own names for the flag and the journal (scripts/implant-lib.sh, docs/organizers/implant-names.md): they come from the
# seed kept on this laptop, so this script works out the same path the build put there. TEAM_ID picks the team (default 1).
. "$(dirname "$0")/implant-lib.sh"
box_flag_cmd() { # NAME -> the command that sets or clears this box's flag
  impl_load "$1" stop
  if [ "$MODE" = stop ]; then echo "sudo mkdir -p $(dirname "$IMPL_FLAG") && sudo touch $IMPL_FLAG && echo stop-flag-set"
  else echo "sudo rm -f $IMPL_FLAG && echo stop-flag-cleared"; fi
}
# Linux blue boxes that can host implants (same list provision-range.sh uses)
BOXES=("10.0.10.5 admin dns" "10.0.10.10 ubuntu web" "10.0.10.20 ec2-user mysql" "10.0.10.30 ec2-user samba" "10.0.10.40 ubuntu mail" "10.0.10.80 ubuntu mongo")
FAIL=0

# --restore: reverse the manifest actions a box recorded in its undo journal
# (this box's journal file, named by scripts/implant-lib.sh), newest first. The guard (payload side)
# appends one line per destructive action; this side knows how to undo each
# verb. Format, pipe-separated: epoch|verb|arg1|arg2
#   moved|<from>|<to>          a file the implant moved aside -> move <to> back to <from>
#   stopped|<unit>|            a service it stopped           -> unmask + start <unit>
#   masked|<unit>|             a unit it masked               -> unmask <unit>
#   denied-ssh|<dropin-path>|  an sshd DenyUsers drop-in       -> remove it, reload sshd
#   passwd|<user>|<b64-hash>   a password it changed          -> restore the old shadow hash
#   note|<text>|               anything with no auto-undo      -> printed for the organizer
if [ "$MODE" = restore ]; then
  case "$RESTORE_BOX" in
    web) RIP=10.0.10.10 RU=ubuntu;; mail) RIP=10.0.10.40 RU=ubuntu;; mongo) RIP=10.0.10.80 RU=ubuntu;;
    mysql) RIP=10.0.10.20 RU=ec2-user;; samba) RIP=10.0.10.30 RU=ec2-user;; dns) RIP=10.0.10.5 RU=admin;;
    10.0.10.5) RIP=$RESTORE_BOX RU=admin; RESTORE_BOX=dns;; 10.0.10.10) RIP=$RESTORE_BOX RU=ubuntu; RESTORE_BOX=web;;
    10.0.10.20) RIP=$RESTORE_BOX RU=ec2-user; RESTORE_BOX=mysql;; 10.0.10.30) RIP=$RESTORE_BOX RU=ec2-user; RESTORE_BOX=samba;;
    10.0.10.40) RIP=$RESTORE_BOX RU=ubuntu; RESTORE_BOX=mail;; 10.0.10.80) RIP=$RESTORE_BOX RU=ubuntu; RESTORE_BOX=mongo;;
    *) echo "unknown box $RESTORE_BOX: name it (web mail mysql samba dns mongo) or give its team-1 IP" >&2; exit 2;;
  esac
  impl_load "$RESTORE_BOX" stop
  REMOTE="J=$IMPL_JOURNAL"'
    [ -f "$J" ] || { echo "no journal on this box (nothing to restore)"; exit 0; }
    tac "$J" 2>/dev/null > /tmp/.rrj || tail -r "$J" > /tmp/.rrj
    while IFS="|" read -r epoch verb a b; do
      [ -n "$verb" ] || continue
      case "$verb" in
        moved)      [ -e "$b" ] && mv -f "$b" "$a" && echo "restored file $a" ;;
        stopped)    systemctl unmask "$a" 2>/dev/null; systemctl start "$a" && echo "started $a" ;;
        masked)     systemctl unmask "$a" && echo "unmasked $a" ;;
        denied-ssh) rm -f "$a" && echo "removed ssh deny $a"; systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null || true ;;
        passwd)     echo "$a:$(printf %s "$b" | base64 -d 2>/dev/null)" | chpasswd -e && echo "reset password for $a" ;;
        note)       echo "manual step needed: $a" ;;
        *)          echo "skip unknown verb: $verb" ;;
      esac
    done < /tmp/.rrj
    rm -f /tmp/.rrj
    mv -f "$J" "$J.restored.$(date +%s)" 2>/dev/null || true
    echo "journal replayed and archived"'
  echo "[restore] $RESTORE_BOX ($RIP): replaying undo journal"
  # not box(): that uses ssh -n (stdin from /dev/null); the journal replay needs stdin
  if out="$(ssh "${OPTS[@]}" -o "ProxyCommand=$PROXY" "$RU@$RIP" "sudo bash -s" <<<"$REMOTE" 2>&1)"; then echo "$out" | sed 's/^/  /'
  else echo "[restore] $RIP: FAILED" >&2; echo "$out" | sed 's/^/  /' >&2; exit 1; fi
  exit 0
fi
for row in "${BOXES[@]}"; do
  read -r ip user bname <<<"$row"
  CMD="$(box_flag_cmd "$bname")"
  if out="$(box "$ip" "$user" "$CMD" 2>&1)"; then
    echo "[stop] $ip: $out"
  else
    echo "[stop] $ip: FAILED ($out)" >&2; FAIL=1
  fi
done
# Caldera: pause/resume the scheduled attacks
if [ "$MODE" = stop ]; then
  CCMD="sudo systemctl stop 'caldera-attack*.timer' && echo scheduled-attacks-paused"
else
  CCMD="sudo systemctl start 'caldera-attack*.timer' && echo scheduled-attacks-resumed"
fi
if out="$(box 10.0.30.20 ubuntu "$CCMD" 2>&1)"; then
  echo "[stop] caldera: $out"
else
  echo "[stop] caldera: FAILED ($out)" >&2; FAIL=1
fi
# Caldera-spawned agents (plan 5.2 contract): delete every agent record via
# the API so no operation targets it again, then write STOP on every box an
# agent reported from - a spawned agent is a process on a box that may not be
# in BOXES, and the STOP flag is what makes its implant exit. The API key
# lives on the caldera box in /etc/caldera-attack.env (root-owned, so read it
# there with sudo). Degrades gracefully when the API is unreachable.
if [ "$MODE" = stop ]; then
  AGENT_HOSTS="$(ssh "${OPTS[@]}" -o "ProxyCommand=$PROXY" ubuntu@10.0.30.20 'sudo python3 - <<'"'"'PY'"'"'
import json, urllib.error, urllib.request, urllib.parse
env = {}
for line in open("/etc/caldera-attack.env"):
    line = line.strip()
    if line and not line.startswith("#") and "=" in line:
        k, v = line.split("=", 1); env[k] = v
URL = env.get("CALDERA_URL", "http://127.0.0.1:8888").rstrip("/")
KEY = env.get("CALDERA_API_KEY", "")
def call(method, path):
    req = urllib.request.Request(URL + "/api/v2/" + path, method=method, headers={"KEY": KEY})
    body = urllib.request.urlopen(req, timeout=15).read()
    return json.loads(body) if body.strip() else None   # a successful DELETE has an empty body (204)
hosts = []
for a in call("GET", "agents"):
    hosts.append(a.get("host") or a.get("paw", "?"))
    try:
        call("DELETE", "agents/" + urllib.parse.quote(a["paw"], safe=""))
    except urllib.error.HTTPError as e:
        if e.code != 404:   # 404 = the agent is already gone: nothing to report
            print("  agent %s: delete failed (HTTP %s)" % (a.get("paw"), e.code))
    except Exception as e:
        print("  agent %s: delete failed (%s)" % (a.get("paw"), e))
print(json.dumps(hosts))
PY
' 2>/dev/null)" || AGENT_HOSTS=""
  if [ -n "$AGENT_HOSTS" ]; then
    echo "[stop] caldera agents reported from: $AGENT_HOSTS"
    # Map each reported hostname to a box IP: EC2 Linux hostnames carry the
    # private IP (ip-10-0-10-N...). Anything else is printed for the organizer.
    SEEN_IPS=""
    while read -r h; do
      [ -n "$h" ] || continue
      case "$h" in
        *ip-10-0-10-*)
          oct="${h#*ip-10-0-10-}"; oct="${oct%%[.-]*}"
          ip="10.0.10.$oct"
          case " $SEEN_IPS " in *" $ip "*) continue;; esac
          SEEN_IPS="$SEEN_IPS $ip"
          user=ubuntu; bname=
          case "$ip" in 10.0.10.5) user=admin; bname=dns;; 10.0.10.10) bname=web;; 10.0.10.20) user=ec2-user; bname=mysql;; 10.0.10.30) user=ec2-user; bname=samba;; 10.0.10.40) bname=mail;; 10.0.10.80) bname=mongo;; esac
          [ -n "$bname" ] || { echo "[stop] spawned-agent box $ip ($h): not a box with a known name; stop it by hand"; continue; }
          CMD="$(box_flag_cmd "$bname")"
          if out="$(box "$ip" "$user" "$CMD" 2>&1)"; then
            echo "[stop] spawned-agent box $ip ($h): $out"
          else
            echo "[stop] spawned-agent box $ip ($h): FAILED ($out)" >&2; FAIL=1
          fi
          ;;
        *) echo "[stop] agent host $h: no SSH channel or unknown name - stop it over RDP/serial if needed" ;;
      esac
    done < <(printf '%s' "$AGENT_HOSTS" | python3 -c 'import json,sys; [print(h) for h in json.load(sys.stdin)]' 2>/dev/null)
  else
    echo "[stop] caldera agents: API unreachable or no agents (skipping spawned-agent stops)"
  fi
fi
echo "[stop] windows (fs .50, ws1 .15, ws2 .25): no SSH channel - timer paused;"
echo "       create this file over RDP to stop a running implant (this team's own name on each box):"
for wb in fs ws1 ws2; do impl_load "$wb" stop; echo "         $wb: $IMPL_WIN_FLAG"; done
exit $FAIL
