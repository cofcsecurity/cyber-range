#!/bin/bash
# WHITE TEAM / range firewall for the jump box's player logins. A player has a shell on the jump box (ssh, ssh -L), and the jump
# box's own subnet may reach every Blue subnet, so without this a team-1 player could scan or ssh into team 2 from the jump box.
# Each login may only open connections to its own part of the range (the same split as PermitOpen and the VPN roles).
#   player-jail.sh add <user> <cidr>[,<cidr>...] <tcp-ports-on-scoring>   remember a login and its allowed networks, apply
#   player-jail.sh apply                                                    (re)build the rules from /etc/range-player-jail.conf
#   player-jail.sh print                                                    show the iptables commands instead of running them
# Rules go in the OUTPUT chain matched on the user id, so root, ubuntu, gold, the VPN and scoring are not affected.
CONF=${JAIL_CONF:-/etc/range-player-jail.conf}
DEST=${JAIL_DEST:-iptables}
rules() {
  [ -f "$CONF" ] || return 0
  while read -r user cidrs ports; do
    [ -z "${user:-}" ] && continue
    uid=$(id -u "$user" 2>/dev/null) || continue
    ch="RANGE_OUT_$user"
    echo "-N $ch"; echo "-F $ch"
    echo "-A $ch -o lo -j ACCEPT"
    for c in ${cidrs//,/ }; do echo "-A $ch -d $c -j ACCEPT"; done
    echo "-A $ch -d 10.0.20.10 -p tcp -m multiport --dports ${ports:-80,443,8080} -j ACCEPT"
    echo "-A $ch -d 10.0.0.2 -p udp --dport 53 -j ACCEPT"
    echo "-A $ch -d 10.0.0.2 -p tcp --dport 53 -j ACCEPT"
    echo "-A $ch -j REJECT --reject-with icmp-admin-prohibited"
    echo "-D OUTPUT -m owner --uid-owner $uid -j $ch"
    echo "-I OUTPUT 1 -m owner --uid-owner $uid -j $ch"
  done < "$CONF"
}
run() { rules | while read -r line; do
  if [ "$1" = print ]; then echo "$DEST $line"; else $DEST $line 2>/dev/null || true; fi
done; }
case "${1:-}" in
  add)
    user="$2"; cidrs="$3"; ports="${4:-80,443,8080}"
    touch "$CONF"; sed -i "/^$user /d" "$CONF"; echo "$user $cidrs $ports" >> "$CONF"
    run apply;;
  apply) run apply;;
  print) run print;;
  *) echo "usage: $0 add <user> <cidrs> [ports] | apply | print" >&2; exit 2;;
esac
