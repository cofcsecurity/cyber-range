# Tier 9: Paper Trail - answer key (organizer-only)

Cayote's lawyers keep quoting internal mail because someone is leaking the
customer export. Consistent with docs/organizers/answer-keys.md (update its
tier-9 rows: there is **no custom beacon** - the base sandcat agent on mongo
is the Caldera foothold; see scenario-plans.md "tier-9" decision).

## Plants (exact)

| Plant | Where | Detail |
|---|---|---|
| Exfil sender | mongo `/usr/local/lib/dns-metrics/sender.py` (+ a copy of the guard module under its per-box name, `.installed`) | reads `appdb.customers_export`, base32s it into <=52-char labels, one `dig @10.0.10.5` query per label (`NNN.<label>.exfil.range.internal`); writes nothing to disk |
| Cron | mongo `/etc/cron.d/tier9-dns-metrics` | `*/5` as user `splunk` |
| Seed | mongo `appdb.customers_export` | 40 made-up customers, inserted only when empty |
| Query logging | dns `/etc/dnsmasq.d/range-log.conf` | `log-queries` + `/var/log/dnsmasq-query.log`; dnsmasq restarted |
| Uploaded evidence | web `/opt/rangeweb/uploads/9f3c1a7b2e04.txt` | staging notes naming the upload form and the plan; mtime after build |
| Caldera | adversary `Paper Trail`, ability `Run the dns-metrics exfil sender` (T1048) | runs the sender on demand through the stock `splunkd` agent on mongo |

## How Blue finds it

- **Easy:** the run of long base32-looking names in `/var/log/dnsmasq-query.log`
  (or Security Onion); `crontab`/`/etc/cron.d/tier9-dns-metrics` on mongo;
  `ls /opt/rangeweb/uploads` for a file nobody uploaded.
- **Medium:** read `sender.py` and connect it to `customers_export`; notice
  the cron user is `splunk` (the assume-breach account) - the same account
  Caldera operations run as; correlate dnsmasq timestamps with the cron
  schedule and with Caldera operation times.
- **Hard:** decode a couple of base32 labels to confirm the payload shape;
  tie the uploads file mtime to the first exfil window; note the sender makes
  **no** connections to Caldera - the beacon question is answered by the base
  agent, not by a second implant.

## Neutralizing without turning anything red

mongo: `sudo rm /etc/cron.d/tier9-dns-metrics` and
`sudo rm -rf /usr/local/lib/dns-metrics` (leaves the collection alone - the
web intranet reads mongo news, and stopping `mongod` turns the Mongo check
red). dns: remove `/etc/dnsmasq.d/range-log.conf` + `systemctl restart
dnsmasq` - taking DNS down entirely turns the DNS check red; the log file can
stay. web: delete the uploads file (the careers upload form keeps working).
Do not delete `customers_export` (evidence) and do not stop `splunkd` (the
base-range finding Blue is meant to report). Kill switch:
the per-box stop flag via `scripts/scenario-stop.sh` stops the cron
sender within one guard check.

## Demo notes

- Trigger now: `scripts/caldera-attack.sh run "Paper Trail"` or run the
  sender by hand on mongo; watch `tail -f /var/log/dnsmasq-query.log`.
- First event: tier-9 is a Hard plant - run it from the second event on.
- Scored impact while planted or neutralized: none.