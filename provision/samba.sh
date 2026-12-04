#!/usr/bin/env bash
# Samba box (10.0.10.30, CentOS): share [shared_folder] already defined for
# group sambauser; set a known password for the existing sambauser account and
# drop a readable file in the share (used by the scoreboard SMB check).
set -euo pipefail
. /tmp/range.env
printf '%s\n%s\n' "$RANGE_SMB_PASSWORD" "$RANGE_SMB_PASSWORD" | smbpasswd -s -a sambauser >/dev/null
# share login only: no shell for the unix side of the account
usermod -s /sbin/nologin sambauser 2>/dev/null || true
mkdir -p /srv/samba/shared_folder
echo "range shared file" > /srv/samba/shared_folder/flag.txt
chown -R sambauser:sambauser /srv/samba/shared_folder 2>/dev/null || true
chmod 664 /srv/samba/shared_folder/flag.txt
# SELinux (CentOS) blocks smbd from reading files without the samba_share_t label.
chcon -R -t samba_share_t /srv/samba 2>/dev/null || true
setsebool -P samba_export_all_rw on 2>/dev/null || true
systemctl restart smb nmb
echo "samba: sha256 $(sha256sum /srv/samba/shared_folder/flag.txt | cut -c1-16)... smb $(systemctl is-active smb)"
