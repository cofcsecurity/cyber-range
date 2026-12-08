#!/usr/bin/env bash
# Late arrival? Add WireGuard configs for one Blue team on the running range, from the organizer's laptop. No rebuild, and the
# peers already connected are not touched (the new ones are added to the live interface and to wg0.conf on the bastion).
#   scripts/range-vpn-add.sh --team 2 --count 1          one more config for Blue team 2
#   scripts/range-vpn-add.sh --team 1 --count 3 --no-qr   three for team 1, no QR codes
#   scripts/range-vpn-add.sh --role red --count 2         two more Red configs (red-late1, red-late2) from the free addresses of Red's pool
#                                                          (10.200.0.65-126); they get what Red configs get today (the Kali boxes and the range), nothing more
# Each new config is unique (own keys, own address in the team's pool) and is held to that team's own subnet by the bastion firewall
# like the others. It is saved in handout/vpn-late/team-<k>/ as <name>.conf and <name>.png (a QR code the WireGuard phone app scans),
# copied to vpn-configs/, and drawn in the terminal. Send it to the one player by direct message; the spare configs made at build
# (VPN_SPARES) are in handout/vpn-spares/ and are handed out the same way. Never give a config to a different team's player.
# Env: SSH_KEY (default ~/Documents/range.pem), BASTION_HOST (default: terraform output).
set -euo pipefail
cd "$(cd "$(dirname "$0")/.." && pwd)"
[ -f .range-selection.env ] && { set -a; . ./.range-selection.env; set +a; }
. scripts/lib-teams.sh
TEAM=""; COUNT=1; QR=1; ROLE=blue
while [ $# -gt 0 ]; do
  case "$1" in --team) TEAM="$2"; shift;; --role) ROLE="$2"; shift;; --count) COUNT="$2"; shift;; --no-qr) QR=0;;
    -h|--help) sed -n 2,12p "$0" | sed 's/^# \{0,1\}//'; exit 0;; *) echo "unknown option: $1 (see --help)" >&2; exit 2;; esac; shift
done
case "$ROLE" in blue|red) ;; *) echo "--role must be red (or leave it out and use --team N for Blue)" >&2; exit 2;; esac
[ "$ROLE" = red ] && [ -n "$TEAM" ] && { echo "--role red and --team N cannot be used together (Red has one pool for everyone)" >&2; exit 2; }
[ "$ROLE" = red ] && TEAM=0
case "$TEAM" in ''|*[!0-9]*) echo "--team N is required (the Blue team number, 1 to $(team_count))" >&2; exit 2;; esac
case "$COUNT" in ''|*[!0-9]*) echo "--count must be a number of at least 1" >&2; exit 2;; esac
# 01 is team 1 (not octal, not "team 01" with its own pool and config names)
TEAM=$((10#$TEAM)); COUNT=$((10#$COUNT)); [ "$COUNT" -ge 1 ] || { echo "--count must be a number of at least 1" >&2; exit 2; }
[ "$ROLE" = red ] || { [ "$TEAM" -ge 1 ] && [ "$TEAM" -le "$(team_count)" ]; } || { echo "there is no Blue team $TEAM (this range has $(team_count))" >&2; exit 2; }
[ "${ENABLE_VPN:-1}" = 0 ] && { echo "the VPN is off on this range (ENABLE_VPN=0): there is nothing to add peers to" >&2; exit 1; }
KEY="${SSH_KEY:-$HOME/Documents/range.pem}"; [ -f "$KEY" ] || { echo "SSH key not found: $KEY (set SSH_KEY)" >&2; exit 1; }
BASTION="${BASTION_HOST:-$(terraform output -raw bastion_public_ip)}"
DNS=""; [ "$ROLE" = red ] || DNS="$(team_prefix "$TEAM").5"
RAW="$(mktemp)"; trap 'rm -f "$RAW"' EXIT
ssh -i "$KEY" -o IdentitiesOnly=yes -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no -o LogLevel=ERROR "ubuntu@$BASTION" \
  "sudo env ROLE=$ROLE TEAM=$TEAM COUNT=$COUNT DNS=$DNS bash -s" < scripts/vpn-add-remote.sh > "$RAW" && FAILED=0 || FAILED=1
# Peers the bastion added before a failure are LIVE there, so their configs are saved from what came back before the error is reported.
if [ "$FAILED" = 1 ] && ! grep -q '^@@END' "$RAW"; then echo "nothing was added (see the message above)" >&2; exit 1; fi
D="handout/vpn-late/team-$TEAM"; [ "$ROLE" = red ] && D="handout/vpn-late/red"; mkdir -p "$D" vpn-configs; chmod 700 handout "$D" vpn-configs 2>/dev/null || true
python3 - "$RAW" "$D" "$QR" <<'PY'
import os, sys
sys.path.insert(0, os.path.join(os.getcwd(), "scripts"))
import qrmini
raw, d, qr = sys.argv[1], sys.argv[2], sys.argv[3] == "1"
name, body, made = None, [], []
for line in open(raw).read().splitlines():
    if line.startswith("@@CONF "): name, body = line[7:].strip(), []
    elif line == "@@END" and name:
        text = "\n".join(body) + "\n"
        for path in (os.path.join(d, name + ".conf"), os.path.join("vpn-configs", name + ".conf")):
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w") as f: f.write(text)
        m = qrmini.make(text)
        fd = os.open(os.path.join(d, name + ".png"), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "wb") as f: f.write(qrmini.png(m))
        made.append(name)
        print("\n== %s  (%s)" % (name, os.path.join(d, name + ".conf")))
        if qr: print(qrmini.terminal(m))
        name = None
    elif name: body.append(line)
print("\nAdded %d config(s): %s" % (len(made), ", ".join(made)))
print("Send each to ONE player by direct message (the .conf, or the .png to scan with the WireGuard phone app).")
PY
[ "$FAILED" = 0 ] || { echo "PARTIAL: the bastion stopped before all $COUNT were added (see the message above). The configs listed above ARE live and saved; run the command again for the rest." >&2; exit 1; }
