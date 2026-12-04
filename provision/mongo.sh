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
  {key:"shipping", title:"Shipping times", date:"2026-11-22", author:"Logistics", body:"A courier on the canyon road keeps beating our trucks. We have not managed to catch up with them for comment."},
  {key:"holiday", title:"Holiday schedule", date:"2026-11-24", author:"HR", body:"Offices close early on the 26th. On-call staff: see the rota in the shared folder."}
];
news.forEach(n => d.announcements.updateOne({key:n.key},{$setOnInsert:n},{upsert:true}));
print("mongo: appdb.users=" + d.users.countDocuments() + " announcements=" + d.announcements.countDocuments())'
