#!/usr/bin/env bash
# Bastion (Ubuntu): WireGuard VPN so team laptops reach the whole range
# (10.0.0.0/16: blue boxes, Kali, scoring) directly, no per-service tunnels.
# Laptop traffic is NAT-ed (masqueraded) behind the bastion, so no VPC route or
# source/dest-check changes are needed. UDP 51820 is already open via the
# default SG. Needs ENDPOINT (bastion public IP) from the caller.
#
# Creates NUM_CLIENTS client configs (blueN, redN, goldN; VPN_RED_CLIENTS and VPN_GOLD_CLIENTS
# set the split) in /etc/wireguard/clients/ (fetch with scripts/vpn-configs.sh). Idempotent: keys/
# configs are created once; the role firewall is rewritten every run.
set -euo pipefail
. /tmp/range.env
# ENABLE_VPN=0: the VPN is optional. Turn it off (and keep it off) so a quick
# practice session uses SSH through the bastion only (scripts/range-ssh.sh).
if [ "${ENABLE_VPN:-1}" = 0 ]; then
  systemctl disable --now wg-quick@wg0 >/dev/null 2>&1 || true
  echo "vpn: disabled (ENABLE_VPN=0); reach boxes with scripts/range-ssh.sh"
  exit 0
fi
: "${ENDPOINT:?ENDPOINT (bastion public IP) required}"
NUM_CLIENTS="${NUM_CLIENTS:-10}"
# Each config belongs to a role, and the bastion firewall holds it to that role's part of the range
# (rules in /etc/wireguard/range-vpn-rules.sh). All VPN traffic is masqueraded behind the bastion,
# so the security groups cannot tell people apart; the bastion can, by the VPN address:
#   blue  10.200.0.2-62     blue boxes, the scoreboard and the help desk. NOT Kali, Caldera or SSH to white.
#   red   10.200.0.65-126   red boxes and blue boxes, the scoreboard. NOT the help desk or the white subnet.
#   gold  10.200.0.129-190  the whole range.
#   coach 10.200.0.193-252  ONLY ssh (tcp 22) to the scoring box, for the restricted coach-tunnel login (docs/coach-view.md). Nothing else:
#                           no Blue or Red box, no other team, no Kali. One config per coach (coach<i>), so two coaches never knock each other off.
VPN_RED_CLIENTS="${VPN_RED_CLIENTS:-3}"; VPN_GOLD_CLIENTS="${VPN_GOLD_CLIENTS:-1}"
VPN_BLUE_CLIENTS=$(( NUM_CLIENTS - VPN_RED_CLIENTS - VPN_GOLD_CLIENTS )); [ "$VPN_BLUE_CLIENTS" -lt 1 ] && VPN_BLUE_CLIENTS=1
[ "$VPN_BLUE_CLIENTS" -gt 60 ] || [ "$VPN_RED_CLIENTS" -gt 60 ] || [ "$VPN_GOLD_CLIENTS" -gt 60 ] && { echo "vpn: at most 60 configs per role" >&2; exit 1; }
# Several Blue teams (docs/multi-team.md): VPN_TEAM_SIZES is the players per team ("4 4"), ALL_BLUE_PREFIXES the teams' /24 prefixes.
# Team 1 keeps its pool (10.200.0.2-62, configs blueN); team k >= 2 has a /26 of its own, packed four to a /24 from 10.208.0.0 (team 2 is
# 10.208.0.0/26, team 3 10.208.0.64/26, ... team 300 10.208.74.128/26; the block 10.208.0.0/12 holds 16384 teams), configs t<k>blueN, and may
# reach only its own subnet. The same formula is pool_base() below, scripts/addrplan.py and scoring/overview/collector.py. With one team nothing here changes.
# pool_base K -> the first address of team K's /26; host_ip K N -> its Nth address
pool_base() { local k=$1 off; if [ "$k" -le 1 ]; then echo 10.200.0.0; else off=$(( (k - 2) * 64 )); echo "10.$((208 + off / 65536)).$((off / 256 % 256)).$((off % 256))"; fi; }
host_ip() { local b; b="$(pool_base "$1")"; echo "${b%.*}.$(( ${b##*.} + $2 ))"; }
read -r -a TEAM_SIZES <<<"${VPN_TEAM_SIZES:-}"
read -r -a PREFIXES <<<"${ALL_BLUE_PREFIXES:-10.0.10}"
NTEAMS=${#PREFIXES[@]}
VPN_COACH_CLIENTS="${VPN_COACH_CLIENTS:-$NTEAMS}"
case "$VPN_COACH_CLIENTS" in ''|*[!0-9]*) echo "vpn: VPN_COACH_CLIENTS must be a number" >&2; exit 1;; esac
[ "$VPN_COACH_CLIENTS" -gt 60 ] && { echo "vpn: at most 60 coach configs" >&2; exit 1; }
if [ "$NTEAMS" -gt 1 ]; then
  VPN_BLUE_CLIENTS="${TEAM_SIZES[0]:-4}"
  for n in "${TEAM_SIZES[@]}"; do [ "$n" -gt 60 ] && { echo "vpn: at most 60 configs per team" >&2; exit 1; }; done
fi
# Spare configs (VPN_SPARES per Blue team, docs/vpn.md): real peers made at build and kept back by the organizer for late arrivals
# (t<k>spare<i>.conf). A team's pool is its /26, .2 to .62: players and spares together must fit, and anything more is added later with
# scripts/range-vpn-add.sh.
VPN_SPARES="${VPN_SPARES:-0}"
case "$VPN_SPARES" in ''|*[!0-9]*) echo "vpn: VPN_SPARES must be a number" >&2; exit 1;; esac
[ $((VPN_BLUE_CLIENTS + VPN_SPARES)) -gt 61 ] && { echo "vpn: team 1 needs $((VPN_BLUE_CLIENTS + VPN_SPARES)) addresses (players plus spares) but a team's pool holds 61: lower VPN_SPARES or the team size" >&2; exit 1; }
if [ "$NTEAMS" -gt 1 ]; then
  for n in "${TEAM_SIZES[@]}"; do [ $((n + VPN_SPARES)) -gt 61 ] && { echo "vpn: a team of $n plus $VPN_SPARES spares needs $((n + VPN_SPARES)) addresses but a team's pool holds 61: lower VPN_SPARES or the team size" >&2; exit 1; }; done
fi
export DEBIAN_FRONTEND=noninteractive
dpkg -s wireguard >/dev/null 2>&1 || { apt-get update -qq; apt-get install -y -qq wireguard; }

umask 077
mkdir -p /etc/wireguard/clients
cd /etc/wireguard
[ -f server.key ] || { wg genkey > server.key; wg pubkey < server.key > server.pub; }
IFACE=$(ip -o -4 route show to default | awk '{print $5}' | head -1)

TUNNEL_NET=10.200.0.0/24; [ "$NTEAMS" -gt 1 ] && TUNNEL_NET=10.200.0.0/16
# what the tunnel may reach: the VPC, and past 10 teams the blue supernet (docs/scale-plan.md)
CLIENT_ALLOWED="10.0.0.0/16"; [ "$NTEAMS" -gt 10 ] && CLIENT_ALLOWED="10.0.0.0/16, 10.16.0.0/12"
SUPER_IN=""; SUPER_OUT=""; [ "$NTEAMS" -gt 10 ] && { SUPER_IN="  T -I FORWARD 1 -i wg0 -d 10.16.0.0/12 -j RANGE_VPN"; SUPER_OUT="  T -D FORWARD -i wg0 -d 10.16.0.0/12 -j RANGE_VPN"; }
# masquerade each tunnel source block towards each range block (the pools of teams 2 up are in 10.208.0.0/12)
SRCS=("$TUNNEL_NET"); [ "$NTEAMS" -gt 1 ] && SRCS+=(10.208.0.0/12)
DSTS=(10.0.0.0/16); [ "$NTEAMS" -gt 10 ] && DSTS+=(10.16.0.0/12)
MASQ=""; MASQD=""
for sn in "${SRCS[@]}"; do for dn in "${DSTS[@]}"; do
  MASQ="$MASQ
  T -t nat -A POSTROUTING -s $sn -d $dn -o \$IFACE -j MASQUERADE"
  MASQD="$MASQD
  T -t nat -D POSTROUTING -s $sn -d $dn -o \$IFACE -j MASQUERADE"
done; done
TEAM1_RULES="  T -A RANGE_VPN -s 10.200.0.0/26 -d ${PREFIXES[0]}.0/24 -j ACCEPT"; TEAM_REST=""
RED_RULES="  T -A RANGE_VPN -s 10.200.0.64/26 -d ${PREFIXES[0]}.0/24 -j ACCEPT"
for i in $(seq 1 $((NTEAMS - 1))); do
  k=$((i + 1))
  TEAM_REST="$TEAM_REST
  T -A RANGE_VPN -s $(pool_base "$k")/26 -d ${PREFIXES[$i]}.0/24 -j ACCEPT
  T -A RANGE_VPN -s $(pool_base "$k")/26 -d 10.0.20.10 -p tcp -m multiport --dports 80,443,8080 -j ACCEPT
  T -A RANGE_VPN -s $(pool_base "$k")/26 -j DROP"
  RED_RULES="$RED_RULES
  T -A RANGE_VPN -s 10.200.0.64/26 -d ${PREFIXES[$i]}.0/24 -j ACCEPT"
done
cat > range-vpn-rules.sh <<RULES
#!/bin/bash
# \$1 = up | down. Called by wg-quick (PostUp / PostDown). Holds each VPN role to its part of the range.
IFACE=${IFACE}
T() { iptables "\$@"; }
if [ "\$1" = up ]; then
  sysctl -w net.ipv4.ip_forward=1 >/dev/null
${MASQ}
  T -N RANGE_VPN 2>/dev/null; T -F RANGE_VPN
  # blue: blue boxes; scoreboard (80/443) and help desk (8080) on the scoring box
${TEAM1_RULES}
  T -A RANGE_VPN -s 10.200.0.0/26 -d 10.0.20.10 -p tcp -m multiport --dports 80,443,8080 -j ACCEPT
  T -A RANGE_VPN -s 10.200.0.0/26 -j DROP${TEAM_REST}
  # red: red boxes, blue boxes, the scoreboard only (never the help desk)
  T -A RANGE_VPN -s 10.200.0.64/26 -d 10.0.30.0/24 -j ACCEPT
${RED_RULES}
  T -A RANGE_VPN -s 10.200.0.64/26 -d 10.0.20.10 -p tcp -m multiport --dports 80,443 -j ACCEPT
  T -A RANGE_VPN -s 10.200.0.64/26 -j DROP
  # gold: everything in the range
  T -A RANGE_VPN -s 10.200.0.128/26 -d 10.0.0.0/16 -j ACCEPT
  # coach: ssh to the scoring box only (the coach-tunnel login there forwards to the coach pages and nothing else)
  T -A RANGE_VPN -s 10.200.0.192/26 -d 10.0.20.10 -p tcp --dport 22 -j ACCEPT
  T -A RANGE_VPN -s 10.200.0.192/26 -j DROP
  T -A RANGE_VPN -j DROP
${SUPER_IN}
  T -I FORWARD 2 -i wg0 ! -d 10.0.0.0/16 -j DROP
  T -I FORWARD 3 -i wg0 -j RANGE_VPN
  T -A FORWARD -o wg0 -j ACCEPT
else
${MASQD}
${SUPER_OUT}
  T -D FORWARD -i wg0 ! -d 10.0.0.0/16 -j DROP; T -D FORWARD -i wg0 -j RANGE_VPN; T -D FORWARD -o wg0 -j ACCEPT
  T -F RANGE_VPN; T -X RANGE_VPN
fi
RULES
chmod 700 range-vpn-rules.sh
# rules are rewritten on every run, so an older bastion picks up the role firewall too; the
# peers/keys below are created once
if [ ! -f wg0.conf ] || ! grep -q range-vpn-rules wg0.conf; then
  rm -f wg0.conf clients/*   # an old flat config has no roles: start the peers over (hand out the new files)
  {
    echo "[Interface]"
    echo "Address = 10.200.0.1/$([ "$NTEAMS" -gt 1 ] && echo 16 || echo 24)"
    echo "ListenPort = 51820"
    echo "PrivateKey = $(cat server.key)"
    echo "PostUp = /etc/wireguard/range-vpn-rules.sh up"
    echo "PostDown = /etc/wireguard/range-vpn-rules.sh down"
  } > wg0.conf
  mkclient() { # name address [dns|none] [allowed-ips]
    n="$1"; addr="$2"; dns="${3:-10.0.10.5}"; allowed="${4:-$CLIENT_ALLOWED}"
    wg genkey > clients/$n.key; wg pubkey < clients/$n.key > clients/$n.pub; wg genpsk > clients/$n.psk
    { echo; echo "[Peer]  # $n"; echo "PublicKey = $(cat clients/$n.pub)"; echo "PresharedKey = $(cat clients/$n.psk)"; echo "AllowedIPs = $addr/32"; } >> wg0.conf
    cat > clients/$n.conf <<CONF
[Interface]
PrivateKey = $(cat clients/$n.key)
Address = $addr/32
$([ "$dns" = none ] || echo "DNS = $dns")

[Peer]
PublicKey = $(cat server.pub)
PresharedKey = $(cat clients/$n.psk)
Endpoint = ${ENDPOINT}:51820
# the whole range VPC; the bastion firewall limits what this role can actually reach
AllowedIPs = ${allowed}
PersistentKeepalive = 25
CONF
  }
  for i in $(seq 1 "$VPN_BLUE_CLIENTS"); do mkclient "blue$i" "10.200.0.$((i+1))" "${PREFIXES[0]}.5"; done
  for i in $(seq 1 "$VPN_SPARES"); do [ "$i" -ge 1 ] && mkclient "t1spare$i" "10.200.0.$((VPN_BLUE_CLIENTS+i+1))" "${PREFIXES[0]}.5"; done
  for t in $(seq 2 "$NTEAMS"); do
    sz="${TEAM_SIZES[$((t-1))]:-4}"
    for i in $(seq 1 "$sz"); do mkclient "t${t}blue$i" "$(host_ip "$t" $((i+1)))" "${PREFIXES[$((t-1))]}.5"; done
    for i in $(seq 1 "$VPN_SPARES"); do [ "$i" -ge 1 ] && mkclient "t${t}spare$i" "$(host_ip "$t" $((sz+i+1)))" "${PREFIXES[$((t-1))]}.5"; done
  done
  for i in $(seq 1 "$VPN_RED_CLIENTS");  do mkclient "red$i"  "10.200.0.$((64+i))"; done
  for i in $(seq 1 "$VPN_GOLD_CLIENTS"); do mkclient "gold$i" "10.200.0.$((128+i))"; done
  for i in $(seq 1 "$VPN_COACH_CLIENTS"); do [ "$i" -ge 1 ] && mkclient "coach$i" "10.200.0.$((192+i))" none 10.0.20.10/32; done
fi
systemctl enable wg-quick@wg0 >/dev/null 2>&1
systemctl restart wg-quick@wg0
echo "vpn: wg0 $(systemctl is-active wg-quick@wg0), $(ls clients/*.conf | wc -l) client configs, forwarding=$(sysctl -n net.ipv4.ip_forward)"
