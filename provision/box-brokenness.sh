#!/bin/bash
# Box brokenness: ordinary admin snags on a Blue Linux box, so no box is handed to Blue ready to patch (docs/box-brokenness.md).
# Run last (stage 7) on one box. BOX_BROKENNESS = light | medium | heavy, BREAK_BOX = dns|web|mysql|mail|mongo|samba.
# Rules: every snag is something a Blue admin login (with sudo) can find and fix with the ordinary tools, and none of them
# touches a scored service, SSM, the gold recovery path, the coach/capture services, /opt/whiteteam, Red's tooling or Blue's
# own access (sshd, users, sudo, network). Nothing is fixed, cached or hinted in advance. The chosen snags are printed once, to
# the build log only (the answer key is docs/organizers/answer-keys.md).
set -u
LEVEL="${BOX_BROKENNESS:-off}"; [ "$LEVEL" = off ] && exit 0
BOX="${BREAK_BOX:-}"; TEAM="${TEAM_ID:-1}"

case "$LEVEL" in light) N=1;; medium) N=2;; heavy) N=4;; *) exit 0;; esac
# per-team difficulty: a team with fewer boxes per person than a full network gets one fewer, a loaded team one more
P="$(printf '%s\n' ${TEAM_PRESSURES:-} | awk -F: -v t="$TEAM" '$1==t{print $2}')"
if [ -n "$P" ]; then
  N=$(awk -v n="$N" -v p="$P" 'BEGIN{ if (p < 0.8) n--; else if (p > 1.25) n++; if (n < 1) n = 1; print n }')
fi
case "$BOX" in dns) IDX=0;; web) IDX=1;; mysql) IDX=2;; mail) IDX=3;; mongo) IDX=4;; samba) IDX=5;; *) IDX=0;; esac

APT=0; command -v apt-get >/dev/null 2>&1 && APT=1
CONF=/etc/dnf/dnf.conf; [ -f "$CONF" ] || CONF=/etc/yum.conf

# ---- the snags -----------------------------------------------------------------------------------------------------------
# Each returns 0 when it was applied, 1 when it does not apply to this box (nothing changed).
s_repo_dead() {      # an extra repository whose host does not exist: the update/install fails with an error for it
  if [ $APT = 1 ]; then
    echo "deb http://packages.range-extras.invalid/debian stable main" > /etc/apt/sources.list.d/extras.list
  else
    printf '[extras]\nname=Extras\nbaseurl=http://packages.range-extras.invalid/el/$releasever/$basearch/\nenabled=1\ngpgcheck=0\n' > /etc/yum.repos.d/extras.repo
  fi
}
s_hold() {           # curl and openssl held back / excluded: they stay outdated and an upgrade skips them
  if [ $APT = 1 ]; then
    local p=""; for x in curl openssl; do dpkg -s "$x" >/dev/null 2>&1 && p="$p $x"; done
    [ -n "$p" ] || return 1
    apt-mark hold $p >/dev/null 2>&1
  else
    grep -q '^exclude=' "$CONF" 2>/dev/null && return 1
    echo 'exclude=curl* libcurl* openssl*' >> "$CONF"
  fi
}
s_pip() {            # pip pointed at a package index that is not there
  command -v pip3 >/dev/null 2>&1 || command -v pip >/dev/null 2>&1 || return 1
  printf '[global]\nindex-url = http://127.0.0.1:3141/simple\ntrusted-host = 127.0.0.1\n' > /etc/pip.conf
}
s_hosts() {          # the distribution's mirror name resolves to this machine
  local h
  if [ $APT = 1 ]; then
    h=$(grep -rhoE '^(deb|URIs:)[^#]*https?://[^/ ]+' /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null | grep -v range-extras | grep -oE 'https?://[^/ ]+' | head -1 | sed 's#https\?://##')
  else
    h=$(grep -rhoE '^(baseurl|mirrorlist|metalink)=https?://[^/ ]+' /etc/yum.repos.d/ /etc/dnf/ 2>/dev/null | grep -v range-extras | head -1 | sed 's#.*://##')
  fi
  case "$h" in ''|*'$'*|*range-extras*) return 1;; esac
  echo "127.0.0.1 $h" >> /etc/hosts
}
s_proxy() {          # a package-manager proxy setting that nothing answers on
  if [ $APT = 1 ]; then
    echo 'Acquire::http::Proxy "http://10.255.255.1:3128";' > /etc/apt/apt.conf.d/95proxy
  else
    grep -q '^proxy=' "$CONF" 2>/dev/null && return 1
    echo 'proxy=http://10.255.255.1:3128' >> "$CONF"
  fi
}
s_locale() {         # a locale that is not generated: warnings from perl, apt and friends in every session
  if [ -d /etc/default ] && [ -f /etc/default/locale -o $APT = 1 ]; then echo 'LANG=en_XX.UTF-8' > /etc/default/locale
  else echo 'LANG=en_XX.UTF-8' > /etc/locale.conf; fi
}
s_repo_key() {       # a repository file whose signing key is not there
  if [ $APT = 1 ]; then
    echo "deb [signed-by=/usr/share/keyrings/range-extras.gpg] https://deb.debian.org/debian-extras stable main" > /etc/apt/sources.list.d/extras-backports.list
  else
    printf '[extras-updates]\nname=Extras updates\nbaseurl=https://cdn.amazonlinux.com/extras-updates/$releasever/$basearch/\nenabled=1\ngpgcheck=1\ngpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-extras\n' > /etc/yum.repos.d/extras-updates.repo
  fi
}
s_timezone() {       # the clock shows another zone than the rest of the range
  [ -f /usr/share/zoneinfo/Pacific/Auckland ] || return 1
  ln -sf /usr/share/zoneinfo/Pacific/Auckland /etc/localtime
  [ -f /etc/timezone ] && echo Pacific/Auckland > /etc/timezone
  return 0
}
s_ntp() {            # time sync switched off: timedatectl says the clock is not synchronized
  local u done=1
  for u in systemd-timesyncd chronyd chrony ntp ntpd; do
    systemctl is-enabled "$u" >/dev/null 2>&1 && { systemctl disable --now "$u" >/dev/null 2>&1; done=0; }
  done
  return $done
}
s_dpkg() {           # an interrupted dpkg: apt refuses until dpkg --configure -a has been run
  [ $APT = 1 ] || return 1
  : > /var/lib/dpkg/updates/0000
}
s_aptlists() {       # no package lists: nothing can be installed until apt update has run
  [ $APT = 1 ] || return 1
  rm -rf /var/lib/apt/lists/* 2>/dev/null; return 0
}

POOL="repo_dead hold pip hosts proxy locale repo_key timezone ntp dpkg aptlists"
set -- $POOL; TOTAL=$#
START=$(( (TEAM - 1 + IDX) % TOTAL ))
DONE=""; COUNT=0; i=0
while [ $i -lt $TOTAL ] && [ $COUNT -lt $N ]; do
  n=$(( (START + i) % TOTAL + 1 )); eval "name=\${$n}"; i=$((i + 1))
  "s_$name" 2>/dev/null && { DONE="$DONE $name"; COUNT=$((COUNT + 1)); }
done
echo "[brokenness] $BOX team $TEAM $LEVEL x$N:${DONE:- none}"
exit 0
