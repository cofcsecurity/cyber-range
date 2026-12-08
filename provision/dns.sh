#!/usr/bin/env bash
# DNS box (10.0.10.5, Debian): authoritative dnsmasq for the range names.
# Fixes: dnsmasq could not start because systemd-resolved held port 53.
set -euo pipefail
. /tmp/range.env
P="${TEAM_PREFIX:-10.0.10}"   # this team's subnet (team 1: 10.0.10)
export DEBIAN_FRONTEND=noninteractive

# Free port 53 and stop resolved from owning /etc/resolv.conf.
mkdir -p /etc/systemd/resolved.conf.d
printf '[Resolve]\nDNSStubListener=no\n' > /etc/systemd/resolved.conf.d/range.conf
systemctl restart systemd-resolved
rm -f /etc/resolv.conf
printf 'nameserver 10.0.0.2\n' > /etc/resolv.conf   # VPC resolver for the box itself

dpkg -s dnsmasq >/dev/null 2>&1 || { apt-get update -qq; apt-get install -y -qq dnsmasq; }

# the image ships a dnsmasq.conf bound to team 1's addresses; point it at this team's subnet
[ "$P" = 10.0.10 ] || sed -i "s/10\.0\.10\./${P}./g" /etc/dnsmasq.conf

cat > /etc/dnsmasq.d/range.conf <<CONF
listen-address=${P}.5
bind-interfaces
no-resolv
server=10.0.0.2
domain=${RANGE_DOMAIN}
local=/${RANGE_DOMAIN}/
expand-hosts
# the Active Directory domain on the AD box (10.0.10.60) lives there, not here
server=/CyberSecurity.Club/${P}.60
# name -> IP (long names are what the range docs use, short ones are aliases)
host-record=dns.${RANGE_DOMAIN},dns,blue_dns,${P}.5
host-record=web.${RANGE_DOMAIN},web,blue_web,${P}.10
host-record=db.${RANGE_DOMAIN},db,blue_CODB,blue_codb,mysql,${P}.20
host-record=samba.${RANGE_DOMAIN},samba,blue_samba,blue_centos_samba,blue_COS,${P}.30
host-record=mail.${RANGE_DOMAIN},mail,blue_mail,blue_ubuntu_mail,${P}.40
host-record=fs.${RANGE_DOMAIN},fs,blue_mssql,blue_windows_db,mssql,files,${P}.50
host-record=ad.${RANGE_DOMAIN},ad,blue_ad,blue_windows_ad,dc,${P}.60
host-record=mongo.${RANGE_DOMAIN},mongo,blue_mongo,blue_ubuntu,${P}.80
host-record=helpdesk,helpdesk.${RANGE_DOMAIN},scoring,10.0.20.10
host-record=ws1.${RANGE_DOMAIN},ws1,win1,windows-server-1,${P}.15
host-record=ws2.${RANGE_DOMAIN},ws2,win2,windows-server-2,${P}.25
mx-host=${RANGE_DOMAIN},mail.${RANGE_DOMAIN},10
CONF
systemctl enable dnsmasq >/dev/null 2>&1
systemctl restart dnsmasq
sleep 1
getent hosts blue_web >/dev/null 2>&1 || true
echo "dns: dnsmasq $(systemctl is-active dnsmasq)"
