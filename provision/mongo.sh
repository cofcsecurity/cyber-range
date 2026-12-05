#!/usr/bin/env bash
# Mongo box (10.0.10.80, Ubuntu 20.04): mongod already listens on 0.0.0.0:27017
# without auth (deliberately weak for scenarios). Seeds appdb.users and the
# company news that the ACMEE intranet shows (web -> mongo dependency).
set -euo pipefail
mongosh --quiet --eval '
const d = db.getSiblingDB("appdb");
d.users.updateOne({name:"alovelace"},{$setOnInsert:{name:"alovelace",role:"admin"}},{upsert:true});
const news = [
  {key:"welcome", title:"Welcome to the new intranet", date:"2026-11-02", author:"IT", body:"The ACMEE intranet has a new home. Directory, news and links to the file share and webmail are all here."},
  {key:"cayote", title:"Returns desk: the Cayote account", date:"2026-11-09", author:"Customer Returns", body:"W. E. Cayote opened six cases this quarter and every one cites a cliff. Do not promise refunds on the phone. Forward letters to Legal, and keep shipping his new orders: he is still our largest customer."},
  {key:"passwords", title:"Reminder: change your password", date:"2026-11-10", author:"Security", body:"Accounts still using the initial password must be changed. Pick something you have not used before."},
  {key:"legal", title:"Disclaimer update", date:"2026-11-16", author:"Legal", body:"Section 4 of the product disclaimer now lists cliffs, boulders, trains and birds by name. Please link to it in every reply to a complaint."},
  {key:"maintenance", title:"File server maintenance window", date:"2026-11-18", author:"IT", body:"The shared drive will be read-only for ten minutes on Saturday night while backups run."},
  {key:"shipping", title:"Shipping times", date:"2026-11-22", author:"Logistics", body:"Canyon Road delivery times are under review. A local courier now offers same-hour delivery on that route."},
  {key:"holiday", title:"Holiday schedule", date:"2026-11-24", author:"HR", body:"Offices close early on the 26th. On-call staff: see the rota in the shared folder."}
];
news.forEach(n => d.announcements.updateOne({key:n.key},{$setOnInsert:n},{upsert:true}));
print("mongo: appdb.users=" + d.users.countDocuments() + " announcements=" + d.announcements.countDocuments())'

# Mongo -> samba credential plant (plan 4.3 hop table): a "sync" script in the
# mongo agent user's (splunk) home carrying sambauser's password. Red reads it
# as the mongo agent's user and hops to samba; Blue closes the door by deleting
# the script and rotating sambauser (Help Desk ticket). Idempotent. The agent
# box script (caldera-agent.sh) creates the splunk user after this one runs,
# so wait briefly for the home to appear.
. /tmp/range.env 2>/dev/null || true
: "${RANGE_SMB_PASSWORD:=Smb-Share-2026}"
# splunk's home comes from passwd (caldera-agent.sh creates it with
# useradd -m -d /opt/splunkforwarder); the agent box script may run after
# this one, so wait briefly for the home to appear.
SHOME=""
for _ in $(seq 1 30); do
  SHOME="$(getent passwd splunk 2>/dev/null | cut -d: -f6)"
  [ -n "$SHOME" ] && [ -d "$SHOME" ] && break
  sleep 5
done
if [ -n "$SHOME" ] && [ -d "$SHOME" ]; then
  cat > "$SHOME/sync-samba.sh" <<EOF
#!/bin/sh
# Nightly sync of the shared folder from the mongo box (kept by IT; do not delete).
smbclient "//samba.range.internal/shared_folder" -U sambauser%'$RANGE_SMB_PASSWORD' -m SMB3 \\
  -c 'prompt off; recurse; prompt off; mget *' >/dev/null 2>&1
EOF
  chown splunk:splunk "$SHOME/sync-samba.sh"
  chmod 640 "$SHOME/sync-samba.sh"
  echo "mongo: sync-samba.sh planted in $SHOME (sambauser door)"
else
  echo "mongo: WARN ~splunk never appeared; sync-samba.sh not planted" >&2
fi
