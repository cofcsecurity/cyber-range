#!/usr/bin/env bash
# Intended-edge connectivity gate, read-only.
#
# Run it FROM A BOX WITH VPC REACH - the bastion, or the scoring box (the same
# vantage the ScoringEngine worker uses). It TCP-connects to each intended
# service port and confirms each peer name resolves via the range DNS box
# (10.0.10.5). Exits 1 if ANY intended edge or name-resolution check fails;
# 0 if all pass. Changes nothing.
#
# This is the regression gate: after any user_data / AMI / security-group
# change, re-run it. A red edge is the signal that an SG rule or peer config
# broke a path (it is the coarse bastion-vantage twin of the ScoringEngine
# dry-run, which proves scoring-box->service but not source->target).
#
# The edge list is the range's dependency graph:
# web->its DBs, every box->DNS (resolver), windows->AD (domain), and the
# service ports themselves reachable from the vantage. Add/remove edges here
# as the graph changes.
set -uo pipefail
export AWS_PAGER=""
RANGE_DNS="${RANGE_DNS:-${BLUE_PREFIX:-10.0.10}.5}"

port_open() {
  local ip="$1" p="$2"
  if command -v nc >/dev/null 2>&1; then
    nc -z -w 3 "$ip" "$p" >/dev/null 2>&1
    return $?
  fi
  (exec 3<>"/dev/tcp/${ip}/${p}") >/dev/null 2>&1 && { exec 3>&- 3<&-; return 0; }
  return 1
}

resolve_ok() {
  local name="$1"
  if command -v dig >/dev/null 2>&1; then
    dig +short +time=2 +tries=1 @"$RANGE_DNS" "$name" 2>/dev/null | grep -EqE '([0-9]{1,3}\.){3}[0-9]{1,3}'
  elif command -v nslookup >/dev/null 2>&1; then
    nslookup "$name" "$RANGE_DNS" 2>/dev/null | grep -EqE '([0-9]{1,3}\.){3}[0-9]{1,3}'
  else
    getent hosts "$name" >/dev/null 2>&1
  fi
}

FOUND=0
edge() { # $1=label $2=ip $3=port
  if port_open "$2" "$3"; then echo "ok    $1 -> $2:$3"; else FOUND=1; echo "FAIL  $1 -> $2:$3"; fi
}
dedge() { # $1=label $2=name
  if resolve_ok "$2"; then echo "ok    dns $1 ($2 via $RANGE_DNS)"; else FOUND=1; echo "FAIL  dns $1 ($2 via $RANGE_DNS)"; fi
}

echo "=== intended inter-box edges (vantage: $(hostname 2>/dev/null || echo '?')) ==="
# web -> its databases
edge "web->mysql"     ${BLUE_PREFIX:-10.0.10}.20 3306
edge "web->mssql"     ${BLUE_PREFIX:-10.0.10}.50 1433
edge "web->mongo"     ${BLUE_PREFIX:-10.0.10}.80 27017
edge "mail->webmail"  ${BLUE_PREFIX:-10.0.10}.40 80
edge "helpdesk"       10.0.20.10 8080
# every consumer -> the range DNS box (resolver)
edge "web->dns"       ${BLUE_PREFIX:-10.0.10}.5 53
edge "mail->dns"      ${BLUE_PREFIX:-10.0.10}.5 53
edge "mongo->dns"     ${BLUE_PREFIX:-10.0.10}.5 53
edge "samba->dns"     ${BLUE_PREFIX:-10.0.10}.5 53
edge "mysql->dns"     ${BLUE_PREFIX:-10.0.10}.5 53
# windows -> AD (domain join and auth)
edge "win1->ad-ldap"  ${BLUE_PREFIX:-10.0.10}.60 389
edge "win1->ad-dns"   ${BLUE_PREFIX:-10.0.10}.60 53
edge "win2->ad-ldap"  ${BLUE_PREFIX:-10.0.10}.60 389
edge "wdb->ad-ldap"   ${BLUE_PREFIX:-10.0.10}.60 389

echo "=== service ports reachable from the vantage (mirrors the scoring vantage) ==="
edge "dns"            ${BLUE_PREFIX:-10.0.10}.5 53
edge "web-http"       ${BLUE_PREFIX:-10.0.10}.10 80
edge "web-https"      ${BLUE_PREFIX:-10.0.10}.10 443
edge "mysql"          ${BLUE_PREFIX:-10.0.10}.20 3306
edge "smb"            ${BLUE_PREFIX:-10.0.10}.30 445
edge "mail-smtp"      ${BLUE_PREFIX:-10.0.10}.40 25
edge "mail-imap"      ${BLUE_PREFIX:-10.0.10}.40 143
edge "mssql"          ${BLUE_PREFIX:-10.0.10}.50 1433
edge "ad-ldap"        ${BLUE_PREFIX:-10.0.10}.60 389
edge "ad-dns"         ${BLUE_PREFIX:-10.0.10}.60 53
edge "mongo"          ${BLUE_PREFIX:-10.0.10}.80 27017
edge "caldera-c2"     10.0.30.20 8888   # agents beacon here (sandcat)
edge "win1-smb"       ${BLUE_PREFIX:-10.0.10}.15 445
edge "win1-rdp"       ${BLUE_PREFIX:-10.0.10}.15 3389
edge "win2-smb"       ${BLUE_PREFIX:-10.0.10}.25 445
edge "win2-rdp"       ${BLUE_PREFIX:-10.0.10}.25 3389

echo "=== name resolution via $RANGE_DNS ==="
dedge "blue_dns"       blue_dns
dedge "blue_web"       blue_web
dedge "blue_CODB"      blue_CODB
dedge "blue_samba"     blue_centos_samba
dedge "blue_mail"      blue_ubuntu_mail
dedge "blue_mssql"     blue_windows_db
dedge "blue_ad"        blue_windows_ad
dedge "blue_mongo"     blue_ubuntu
dedge "win1"           windows-server-1
dedge "win2"           windows-server-2

if [ "$FOUND" -eq 0 ]; then
  echo "All intended edges + DNS resolution passed."
else
  echo "Some intended edges FAILED - see above (SG rule, peer config, or service down)."
fi
exit "$FOUND"
