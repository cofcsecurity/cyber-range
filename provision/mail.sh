#!/usr/bin/env bash
# Mail box (10.0.10.40, Ubuntu 24.04): Postfix (SMTP :25) + Dovecot (IMAP :143),
# one mailbox range@range.internal backed by the local unix user "range",
# plus Roundcube webmail (apache2, http://mail/roundcube/) in front of it.
set -euo pipefail
. /tmp/range.env
export DEBIAN_FRONTEND=noninteractive
# Re-pick the range DNS box (resolved sticks to whichever server answered first).
systemctl restart systemd-resolved 2>/dev/null || true
# the blue-ubuntu-email image ships the mail and webmail packages; older images need them installed
PKGS="dovecot-imapd apache2 roundcube roundcube-sqlite3 sqlite3 libapache2-mod-php"
if ! dpkg -s $PKGS >/dev/null 2>&1; then
  echo "roundcube-core roundcube/dbconfig-install boolean true" | debconf-set-selections
  echo "roundcube-core roundcube/database-type select sqlite3" | debconf-set-selections
  apt-get update -qq
  apt-get install -y -qq $PKGS
fi

id "$RANGE_MAILBOX_USER" >/dev/null 2>&1 || useradd -m -s /usr/sbin/nologin "$RANGE_MAILBOX_USER"
echo "${RANGE_MAILBOX_USER}:${RANGE_MAIL_PASSWORD}" | chpasswd
usermod -s /usr/sbin/nologin "$RANGE_MAILBOX_USER"

postconf -e "myhostname=mail.${RANGE_DOMAIN}" "mydomain=${RANGE_DOMAIN}" \
  "mydestination=mail.${RANGE_DOMAIN}, ${RANGE_DOMAIN}, localhost" \
  "inet_interfaces=all" "mynetworks=127.0.0.0/8" "home_mailbox=Maildir/" \
  "smtpd_sasl_type=dovecot" "smtpd_sasl_path=private/auth" "smtpd_sasl_auth_enable=yes" \
  "smtpd_tls_auth_only=no" "broken_sasl_auth_clients=yes" \
  "smtpd_relay_restrictions=permit_mynetworks permit_sasl_authenticated reject_unauth_destination"
cat > /etc/dovecot/conf.d/99-range.conf <<'DC'
disable_plaintext_auth = no
auth_mechanisms = plain login
auth_username_format = %Ln
mail_location = maildir:~/Maildir
ssl = no
service auth {
  unix_listener /var/spool/postfix/private/auth {
    mode = 0660
    user = postfix
    group = postfix
  }
}
DC
systemctl enable --now dovecot >/dev/null 2>&1
systemctl restart postfix dovecot
sleep 1

# --- Roundcube webmail (sqlite, talks to the local dovecot/postfix) ---
grep -q 'ACMEE Webmail' /etc/roundcube/config.inc.php || cat >> /etc/roundcube/config.inc.php <<'RC'
$config['default_host'] = 'localhost:143';
$config['smtp_server'] = 'localhost';
$config['smtp_port'] = 25;
$config['smtp_user'] = '';
$config['smtp_pass'] = '';
$config['imap_conn_options'] = array('ssl' => array('verify_peer' => false, 'verify_peer_name' => false));
$config['product_name'] = 'ACMEE Webmail';
$config['username_domain'] = '%s';
RC
ln -sf /etc/roundcube/apache.conf /etc/apache2/conf-enabled/roundcube.conf
# the packaged Alias is commented out; serve it at /roundcube
echo 'Alias /roundcube /var/lib/roundcube/public_html' > /etc/apache2/conf-enabled/range-roundcube.conf
cat > /var/www/html/index.html <<'H'
<meta http-equiv="refresh" content="0; url=/roundcube/">
H
systemctl enable --now apache2 >/dev/null 2>&1
systemctl restart apache2

# seed the inbox so it is not empty
[ -d "/home/$RANGE_MAILBOX_USER/Maildir/new" ] && [ -n "$(ls /home/$RANGE_MAILBOX_USER/Maildir/new 2>/dev/null)" ] && SEEDED=1 || SEEDED=0
for n in 1 2 3 4 5; do
  [ "$SEEDED" = 1 ] && break
  F="it@$RANGE_DOMAIN"
  case $n in
    1) S="Welcome to ACMEE"; B="Your mailbox is ready. Questions go to IT." ;;
    2) F="returns@$RANGE_DOMAIN"; S="Fwd: ninth letter from W. E. Cayote"
       B="Letter nine from W. E. Cayote, attached. Four pages, plus a drawing of the warehouse with an X on it. He wants a refund on the skates and the anvil, and he ordered the tornado kit in the same envelope. Legal has a copy. Please ship the order.";;
    3) F="legal@$RANGE_DOMAIN"; S="RE: Cayote, case ACM-26-0533"
       B="Reminder that we are not responsible for cliffs, rocks, trains or birds. Reply with the disclaimer link and nothing else. Do not apologize in writing.";;
    4) S="Quarterly maintenance window"; B="Servers may restart Saturday 02:00-04:00." ;;
    5) S="Password policy reminder"; B="Please rotate shared service passwords, starting with the ones that have not changed since onboarding." ;;
  esac
  printf 'Subject: %s\nFrom: %s\nTo: %s@%s\n\n%s\n' "$S" "$F" "$RANGE_MAILBOX_USER" "$RANGE_DOMAIN" "$B" | sendmail -t || true
done
echo "mail: smtp $(ss -ltn | grep -c ':25 ') imap $(ss -ltn | grep -c ':143 ') listeners"
echo "mail: webmail http $(curl -s -o /dev/null -w '%{http_code}' http://localhost/roundcube/)"
