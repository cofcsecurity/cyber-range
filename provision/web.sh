#!/usr/bin/env bash
# Web box (10.0.10.10, Ubuntu 20.04): nginx :80/:443 -> gunicorn -> the ACMEE
# Corporation website and staff intranet (provision/web/). Reads the MySQL box
# (products, HR directory) and the Mongo box (news). Returns 503 when MySQL is
# unreachable, so a green check means the whole path works.
# WEB_VULNS (comma list, from the chosen scenario) selects which plugins from
# provision/web/vulns/ are installed; see docs/organizers/web-vulns.md.
set -euo pipefail
. /tmp/range.env
export DEBIAN_FRONTEND=noninteractive
# 1 GB box: the moderation browser needs swap headroom
if ! swapon --show | grep -q .; then
  fallocate -l 1G /swapfile && chmod 600 /swapfile && mkswap /swapfile >/dev/null && swapon /swapfile
  grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi
# Re-pick the range DNS box (resolved sticks to whichever server answered first).
systemctl restart systemd-resolved 2>/dev/null || true
# the blue-ubuntu-django image ships these; older images need them installed.
# First boot can lose a DNS race, so retry the package step.
PKGS="nginx gunicorn python3-flask python3-pymysql python3-pymongo python3-venv"
dpkg -s $PKGS >/dev/null 2>&1 || for _ in 1 2 3 4 5 6; do
  systemctl restart systemd-resolved 2>/dev/null || true
  apt-get update -qq && apt-get install -y -qq $PKGS && break
  sleep 10
done

mkdir -p /opt/rangeweb
# DB settings and session secret (root-only file).
umask 077
{ echo "RANGE_DOMAIN=${RANGE_DOMAIN}"; echo "DB_USER=${RANGE_USER}"; echo "DB_PASSWORD=${RANGE_DB_PASSWORD}"
  echo "DB_NAME=${RANGE_DB}"; } > /opt/rangeweb/db.env
[ -f /opt/rangeweb/secret.key ] || head -c 32 /dev/urandom | base64 > /opt/rangeweb/secret.key
umask 022
rm -rf /opt/rangeweb/templates /opt/rangeweb/static /opt/rangeweb/plugins /opt/rangeweb/vulns /opt/rangeweb/brochures
cp -r /tmp/provision/web/. /opt/rangeweb/
# keep only the plugins this scenario asks for; the rest of vulns/ is not left on the box
mkdir -p /opt/rangeweb/plugins /opt/rangeweb/uploads /opt/rangeweb/static/uploads
for v in $(echo "${WEB_VULNS:-}" | tr ',' ' '); do
  [ "$v" = none ] && continue
  # installed under neutral names so the file list does not describe the flaw
  case "$v" in
    sqli) n=lookups;; xss) n=review_format;; lfi) n=brochure_reader;; upload) n=resume_storage;;
    admin_weak) n=site_accounts;; backup_exposed) n=archive;; debug) n=diagnostics;; banner) n=headers;;
    *) echo "web: unknown plugin '$v'" >&2; continue;;
  esac
  cp "/opt/rangeweb/vulns/$v.py" "/opt/rangeweb/plugins/$n.py"
done
rm -rf /opt/rangeweb/vulns
# code, templates and static files stay root-owned; the app user writes only the
# two upload folders and reads the secret
chown -R root:root /opt/rangeweb
# the shipped tree arrives with a private umask: code readable, not writable, by the app
chmod -R u=rwX,go=rX /opt/rangeweb
chmod 600 /opt/rangeweb/db.env
chown -R www-data:www-data /opt/rangeweb/uploads /opt/rangeweb/static/uploads
chgrp www-data /opt/rangeweb/secret.key; chmod 640 /opt/rangeweb/secret.key

cat > /etc/systemd/system/rangeweb.service <<'UNIT'
[Unit]
Description=Range web app
After=network-online.target
[Service]
User=www-data
WorkingDirectory=/opt/rangeweb
EnvironmentFile=/opt/rangeweb/db.env
ExecStart=/usr/bin/gunicorn3 -w 2 -b 127.0.0.1:8000 app:app
Restart=always
[Install]
WantedBy=multi-user.target
UNIT

[ -f /etc/ssl/range-web.crt ] || openssl req -x509 -nodes -newkey rsa:2048 -days 30 -subj "/CN=web.${RANGE_DOMAIN}" \
  -keyout /etc/ssl/range-web.key -out /etc/ssl/range-web.crt 2>/dev/null
cat > /etc/nginx/sites-available/default <<'NGX'
server {
    listen 80 default_server;
    listen 443 ssl default_server;
    ssl_certificate /etc/ssl/range-web.crt;
    ssl_certificate_key /etc/ssl/range-web.key;
    server_name _;
    location / { proxy_pass http://127.0.0.1:8000; proxy_set_header Host $http_host; proxy_set_header X-Forwarded-For $remote_addr; }
}
NGX
systemctl daemon-reload
systemctl enable --now rangeweb >/dev/null 2>&1
systemctl restart rangeweb nginx
sleep 2
echo "web: products $(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1/products) directory $(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1/intranet/directory) news $(curl -s http://127.0.0.1/intranet/news | grep -c 'news-item') items; plugins: $(ls /opt/rangeweb/plugins | tr '\n' ' ')"
echo "web: http $(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1/) https $(curl -sk -o /dev/null -w '%{http_code}' https://127.0.0.1/)"

# Returns desk moderation: a staff login that reads the review queue and opens
# new job applications in a headless browser every few minutes.
M=/opt/acmee-moderation
id rdesk >/dev/null 2>&1 || useradd -r -M -d /var/lib/acmee-moderation -s /usr/sbin/nologin rdesk
if [ ! -x "$M/venv/bin/python" ] || ! "$M/venv/bin/python" -c 'import playwright' 2>/dev/null; then
  python3 -m venv "$M/venv"
  "$M/venv/bin/pip" install -q 'playwright==1.48.0'
fi
export PLAYWRIGHT_BROWSERS_PATH="$M/browsers"
ls "$M/browsers" 2>/dev/null | grep -q chromium || "$M/venv/bin/python" -m playwright install --with-deps chromium >/dev/null 2>&1
install -m 755 /tmp/provision/web-moderation.py "$M/run.py"
chmod -R go+rX "$M"
mkdir -p /etc/acmee
if [ ! -f /etc/acmee/moderation.env ]; then
  umask 077
  printf 'MOD_USER=returns.desk\nMOD_PASSWORD=%s\n' "$(head -c 18 /dev/urandom | base64 | tr -d '/+=')" > /etc/acmee/moderation.env
  umask 022
fi
chgrp rdesk /etc/acmee/moderation.env; chmod 640 /etc/acmee/moderation.env
# the app keeps only a salted hash of that password
set -a; . /opt/rangeweb/db.env; . /etc/acmee/moderation.env; set +a
python3 - <<'PY'
import os, pymysql
from werkzeug.security import generate_password_hash
c = pymysql.connect(host=os.environ.get("DB_HOST", "db." + os.environ["RANGE_DOMAIN"]), user=os.environ["DB_USER"],
                    password=os.environ["DB_PASSWORD"], database=os.environ["DB_NAME"], autocommit=True)
c.cursor().execute("INSERT INTO staff_logins (username, pw_hash, note) VALUES (%s,%s,'returns desk, reviews and applications') "
                   "ON DUPLICATE KEY UPDATE pw_hash=VALUES(pw_hash)", [os.environ["MOD_USER"], generate_password_hash(os.environ["MOD_PASSWORD"])])
PY
cat > /etc/systemd/system/acmee-moderation.service <<UNIT
[Unit]
Description=Returns desk review and application queue
After=rangeweb.service nginx.service
[Service]
Type=oneshot
User=rdesk
StateDirectory=acmee-moderation
EnvironmentFile=/etc/acmee/moderation.env
Environment=PLAYWRIGHT_BROWSERS_PATH=$M/browsers
ExecStart=$M/venv/bin/python $M/run.py
TimeoutStartSec=180
UNIT
cat > /etc/systemd/system/acmee-moderation.timer <<'UNIT'
[Unit]
Description=Returns desk review and application queue, every few minutes
[Timer]
OnBootSec=3min
OnUnitActiveSec=3min
[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl enable --now acmee-moderation.timer >/dev/null 2>&1
systemctl start acmee-moderation.service || true
echo "web: moderation $(systemctl is-active acmee-moderation.timer), last run $(systemctl show -p Result --value acmee-moderation.service)"
