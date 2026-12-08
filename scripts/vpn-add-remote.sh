#!/usr/bin/env bash
# Runs ON THE BASTION as root (scripts/range-vpn-add.sh pipes it over ssh): adds WireGuard peers for one Blue team, or for Red, live.
#   env: TEAM (1..) and DNS (the team's resolver, e.g. 10.0.11.5), or ROLE=red (no TEAM; DNS and routes are copied from the Red configs); COUNT;
#   optional WG_DIR (/etc/wireguard), WG_BIN (wg)
# Red peers take the free addresses of Red's own pool, 10.200.0.65-126 (the /26 at .64 that the firewall holds to Red's reach), as red-late<i>; the
# bastion firewall already treats that whole /26 as Red, so a new Red peer gets exactly what Red configs get and nothing more.
# Each new peer gets a fresh key pair and preshared key, the next free address in the team's own pool (10.200.<k>.2-62, team 1 is
# 10.200.0.2-62) and is added to the running interface (wg set) and to wg0.conf, so existing peers are not touched and a restart keeps it.
# The bastion firewall (range-vpn-rules.sh) already holds that whole pool to the team's own subnet, so nothing else is needed for it.
# Prints "@@CONF <name>", the client config, "@@END" for each peer; nothing else on stdout. Exits 1 with a plain message on stderr.
set -euo pipefail
WG_DIR="${WG_DIR:-/etc/wireguard}"; WG="${WG_BIN:-wg}"
ROLE="${ROLE:-blue}"; COUNT="${COUNT:?COUNT}"
case "$ROLE" in blue) TEAM="${TEAM:?TEAM}"; DNS="${DNS:?DNS}";; red) TEAM=0; DNS="${DNS:-}";; *) echo "range-vpn-add: role must be blue or red" >&2; exit 1;; esac
die() { echo "range-vpn-add: $*" >&2; exit 1; }
case "$TEAM$COUNT" in *[!0-9]*) die "team and count must be numbers";; esac
TEAM=$((10#$TEAM)); COUNT=$((10#$COUNT))      # 01 is team 1
[ "$COUNT" -ge 1 ] && { [ "$ROLE" = red ] || [ "$TEAM" -ge 1 ]; } || die "team and count must be at least 1"
[ "$COUNT" -le 60 ] || die "at most 60 at a time"
cd "$WG_DIR" 2>/dev/null || die "no $WG_DIR: the VPN is not set up on this range (ENABLE_VPN=0?)"
[ -f wg0.conf ] || die "no wg0.conf: the VPN is not set up on this range (ENABLE_VPN=0?)"
umask 077
if command -v flock >/dev/null 2>&1; then exec 9>.vpn-add.lock; flock 9; fi      # one add at a time
# the same pool formula as provision/vpn.sh: team 1 is 10.200.0.0/26, team k >= 2 the (k-2)th /26 of 10.208.0.0/12
LO=2; HI=62
if [ "$ROLE" = red ]; then POOL=10.200.0.0; LO=65; HI=126
elif [ "$TEAM" = 1 ]; then POOL=10.200.0.0; else off=$(( (TEAM - 2) * 64 )); POOL="10.$((208 + off / 65536)).$((off / 256 % 256)).$((off % 256))"; fi
BASE="${POOL%.*}"; LAST0="${POOL##*.}"
# the pool is .2 to .62 (a /26 without its network and gateway-like first address): 61 addresses per team
used=" $(grep -oE '^AllowedIPs = [0-9.]+/32' wg0.conf | sed 's/AllowedIPs = //; s#/32##' | tr '\n' ' ')"
free=(); for o in $(seq "$LO" "$HI"); do case "$used" in *" $BASE.$((LAST0 + o)) "*) ;; *) free+=("$o");; esac; done
WHO="team $TEAM's"; [ "$ROLE" = red ] && WHO="Red's"
[ "${#free[@]}" -ge "$COUNT" ] || die "$WHO pool ($BASE.$((LAST0 + LO))-$BASE.$((LAST0 + HI)), $((HI - LO + 1)) addresses) has ${#free[@]} free and you asked for $COUNT; it cannot hold more peers, so nobody was added"
ENDPOINT="$(grep -hm1 '^Endpoint' clients/*.conf 2>/dev/null | head -1 | sed 's/^Endpoint = //')"
[ -n "$ENDPOINT" ] || die "no existing client config to take the endpoint from (clients/*.conf)"
"$WG" show wg0 >/dev/null 2>&1 || die "the wg0 interface is not up on the bastion"
SERVER_PUB="$(cat server.pub)"
# the range blocks a player tunnel routes: whatever the build gave team 1 (the VPC, and past 10 teams the blue supernet too)
# a Red peer takes its routes and resolver from an existing Red config, so it is what Red configs are today
REF=clients/blue1.conf; [ "$ROLE" = red ] && [ -f clients/red1.conf ] && REF=clients/red1.conf
ALLOWED="$(sed -n 's/^AllowedIPs = //p' "$REF" 2>/dev/null | head -1)"; [ -n "$ALLOWED" ] || ALLOWED="10.0.0.0/16"
[ -n "$DNS" ] || DNS="$(sed -n 's/^DNS = //p' "$REF" 2>/dev/null | head -1)"; [ -n "$DNS" ] || DNS=10.0.0.2
n=0
for o in "${free[@]:0:$COUNT}"; do
  PFX="t${TEAM}late"; [ "$ROLE" = red ] && PFX="red-late"
  i=1; while [ -e "clients/$PFX$i.conf" ]; do i=$((i + 1)); done
  name="$PFX$i"; addr="$BASE.$((LAST0 + o))"
  "$WG" genkey > "clients/$name.key"; "$WG" pubkey < "clients/$name.key" > "clients/$name.pub"; "$WG" genpsk > "clients/$name.psk"
  cat > "clients/$name.conf" <<CONF
[Interface]
PrivateKey = $(cat "clients/$name.key")
Address = $addr/32
DNS = $DNS

[Peer]
PublicKey = $SERVER_PUB
PresharedKey = $(cat "clients/$name.psk")
Endpoint = $ENDPOINT
# the whole range VPC; the bastion firewall limits what this role can actually reach
AllowedIPs = $ALLOWED
PersistentKeepalive = 25
CONF
  # live first, then the file: if the live add fails nothing is left half-written in wg0.conf
  "$WG" set wg0 peer "$(cat "clients/$name.pub")" preshared-key "clients/$name.psk" allowed-ips "$addr/32" || { rm -f "clients/$name".{key,pub,psk,conf}; die "wg set failed for $name; stopped (peers already added stay)"; }
  { echo; echo "[Peer]  # $name"; echo "PublicKey = $(cat "clients/$name.pub")"; echo "PresharedKey = $(cat "clients/$name.psk")"; echo "AllowedIPs = $addr/32"; } >> wg0.conf
  echo "@@CONF $name"; cat "clients/$name.conf"; echo "@@END"
  used="$used $addr "
done
