#!/usr/bin/env bash
# MySQL box (10.0.10.20, CentOS Stream 9, t3.small): app database + seeded rows.
# mysqld is already installed and listening; this makes sure swap is on (the
# box's user_data adds it at first boot), makes sure root is usable, and seeds appdb.
set -euo pipefail
. /tmp/range.env

# Swap: without it this box thrashes and sshd stops answering.
if ! swapon --show | grep -q .; then
  fallocate -l 1G /swapfile && chmod 600 /swapfile && mkswap /swapfile >/dev/null && swapon /swapfile
  grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi
systemctl enable --now mysqld >/dev/null 2>&1 || true

# Root access: the AMI's root password is unknown, so if nothing works, reset it
# once via a skip-grant-tables restart (loopback only, seconds long).
MY="mysql -uroot"
if ! $MY -e 'select 1' >/dev/null 2>&1; then
  MY="mysql -uroot -p${RANGE_MYSQL_ROOT_PASSWORD}"
  if ! $MY -e 'select 1' >/dev/null 2>&1; then
    systemctl stop mysqld
    sudo -u mysql mysqld --skip-grant-tables --skip-networking >/dev/null 2>&1 &
    for _ in $(seq 1 30); do mysql -uroot -e 'select 1' >/dev/null 2>&1 && break; sleep 1; done
    mysql -uroot -e "FLUSH PRIVILEGES; ALTER USER 'root'@'localhost' IDENTIFIED BY '${RANGE_MYSQL_ROOT_PASSWORD}';"
    mysqladmin -uroot -p"${RANGE_MYSQL_ROOT_PASSWORD}" shutdown
    sleep 2
    systemctl start mysqld
    for _ in $(seq 1 30); do $MY -e 'select 1' >/dev/null 2>&1 && break; sleep 1; done
  fi
fi

$MY <<SQL
CREATE DATABASE IF NOT EXISTS ${RANGE_DB};
CREATE USER IF NOT EXISTS '${RANGE_USER}'@'%' IDENTIFIED BY '${RANGE_DB_PASSWORD}';
ALTER USER '${RANGE_USER}'@'%' IDENTIFIED BY '${RANGE_DB_PASSWORD}';
GRANT ALL ON ${RANGE_DB}.* TO '${RANGE_USER}'@'%';
USE ${RANGE_DB};
CREATE TABLE IF NOT EXISTS users (id INT PRIMARY KEY AUTO_INCREMENT, name VARCHAR(64), role VARCHAR(32));
INSERT INTO users (name, role)
  SELECT * FROM (SELECT 'alovelace','admin' UNION ALL SELECT 'aturing','finance' UNION ALL SELECT 'ghopper','hr'
    UNION ALL SELECT 'dprice','engineering' UNION ALL SELECT 'hhaas','returns' UNION ALL SELECT 'bwilson','returns') s
  WHERE NOT EXISTS (SELECT 1 FROM users);
CREATE TABLE IF NOT EXISTS products (id INT PRIMARY KEY AUTO_INCREMENT, sku VARCHAR(16), name VARCHAR(80), price DECIMAL(8,2), blurb VARCHAR(200), category VARCHAR(32), icon VARCHAR(16));
INSERT INTO products (sku, name, price, blurb, category, icon)
  SELECT * FROM (
    SELECT 'AC-001','Self-Assembling Anvil',49.95,'Ships flat in one crate and assembles itself after opening. Assembly time varies by model.','Hardware','anvil' UNION ALL
    SELECT 'AC-002','Rocket Skates',299.00,'Twin solid-fuel boosters, top speed 200 mph. Compatible with ACMEE Skate Brakes (AC-011).','Transport','rocket' UNION ALL
    SELECT 'AC-003','Giant Rubber Band',12.50,'Industrial grade. Stretches to 40 feet.','Tools','band' UNION ALL
    SELECT 'AC-004','Portable Hole',8.99,'Unrolls flat onto any wall, road or floor. Six-foot diameter.','Tools','hole' UNION ALL
    SELECT 'AC-005','Dehydrated Boulders',24.00,'Just add water. Each pellet expands to a two-ton boulder.','Hardware','boulder' UNION ALL
    SELECT 'AC-006','Earthquake Pills',19.99,'One pill per tremor. Bottle of 12.','Novelty','pill' UNION ALL
    SELECT 'AC-007','Bird Seed (bulk)',6.75,'Premium mix, 50 lb sack.','Pantry','seed' UNION ALL
    SELECT 'AC-008','Jet-Propelled Pogo Stick',89.00,'Kerosene powered. Bounce height up to 300 feet.','Transport','pogo' UNION ALL
    SELECT 'AC-009','Giant Magnet',129.00,'Rated pull: any ferrous object within a quarter mile.','Tools','magnet' UNION ALL
    SELECT 'AC-010','DIY Tornado Kit',59.99,'Funnel, cloud seed and starter wind included. Some assembly required.','Novelty','tornado' UNION ALL
    SELECT 'AC-011','Skate Brakes',39.00,'Fits all ACMEE Rocket Skates. Backordered, expected spring 2027.','Transport','rocket'
  ) s WHERE NOT EXISTS (SELECT 1 FROM products);
CREATE TABLE IF NOT EXISTS reviews (id INT PRIMARY KEY AUTO_INCREMENT, product_id INT, name VARCHAR(80), rating TINYINT, title VARCHAR(120), body TEXT, created TIMESTAMP DEFAULT CURRENT_TIMESTAMP);
INSERT INTO reviews (product_id, name, rating, title, body, created)
  SELECT * FROM (
    SELECT 2,'W. E. Cayote',1,'No brakes. None.','Reached the canyon edge at roughly 200 mph. The skates kept going. So did I. Then I stopped, at the bottom.','2026-09-02 07:14:00' UNION ALL
    SELECT 1,'W. E. Cayote',1,'Assembled itself on me','Opened the box under the overhang as the diagram showed. It assembled itself one floor up and came down. I want a refund and a doctor.','2026-09-19 06:40:00' UNION ALL
    SELECT 4,'W. E. Cayote',1,'Works for everyone but me','Put the hole on the road. A bird ran straight through it. I ran into the road. Explain that.','2026-10-03 18:22:00' UNION ALL
    SELECT 5,'W. E. Cayote',1,'Exploded? No. Worse.','Added water. Got a boulder. Exactly where I was standing, which the box did not mention.','2026-10-21 05:55:00' UNION ALL
    SELECT 8,'W. E. Cayote',1,'Fell off a cliff again','The stick picked the landing site. It picked air. Fourth cliff this quarter, all ACMEE products.','2026-11-08 08:03:00' UNION ALL
    SELECT 9,'W. E. Cayote',1,'Attracted the anvil','The magnet works. It found the anvil I also bought from you. Very quickly. One star because zero is not allowed.','2026-11-27 07:31:00' UNION ALL
    SELECT 7,'Rosa M.',5,'Birds love it','Our feeder has never been busier. Fast shipping too.','2026-10-12 10:02:00' UNION ALL
    SELECT 3,'Dale P.',4,'Strong band','Used it to move a fence post. Stand to the side, not behind.','2026-11-15 14:47:00'
  ) s WHERE NOT EXISTS (SELECT 1 FROM reviews);
CREATE TABLE IF NOT EXISTS support_cases (id INT PRIMARY KEY AUTO_INCREMENT, ref VARCHAR(16), email VARCHAR(120), customer VARCHAR(80), product VARCHAR(80), opened DATE, status VARCHAR(24), last_note VARCHAR(255));
INSERT INTO support_cases (ref, email, customer, product, opened, status, last_note)
  SELECT * FROM (
    SELECT 'ACM-26-0412','w.cayote@canyonmail.example','W. E. Cayote','Rocket Skates','2026-09-02','Refund denied','Customer used product near a cliff. See disclaimer section 4.' UNION ALL
    SELECT 'ACM-26-0431','w.cayote@canyonmail.example','W. E. Cayote','Self-Assembling Anvil','2026-09-19','Escalated','Customer letter received. Third page was a drawing of our office.' UNION ALL
    SELECT 'ACM-26-0466','w.cayote@canyonmail.example','W. E. Cayote','Portable Hole','2026-10-03','Closed','Product performed as described.' UNION ALL
    SELECT 'ACM-26-0502','w.cayote@canyonmail.example','W. E. Cayote','Dehydrated Boulders','2026-10-21','Refund denied','Water was added by the customer. Location chosen by the customer.' UNION ALL
    SELECT 'ACM-26-0533','w.cayote@canyonmail.example','W. E. Cayote','Jet-Propelled Pogo Stick','2026-11-08','Legal review','Customer threatens a class action.' UNION ALL
    SELECT 'ACM-26-0561','w.cayote@canyonmail.example','W. E. Cayote','Giant Magnet','2026-11-27','Open','Customer also placed a new order the same day. Ship it.' UNION ALL
    SELECT 'ACM-26-0470','rosa.m@example.com','Rosa M.','Bird Seed (bulk)','2026-10-12','Closed','Asked about bulk pricing. Quote sent.' UNION ALL
    SELECT 'ACM-26-0548','dale.p@example.com','Dale P.','Giant Rubber Band','2026-11-15','Closed','Replacement band shipped.'
  ) s WHERE NOT EXISTS (SELECT 1 FROM support_cases);
CREATE TABLE IF NOT EXISTS messages (id INT PRIMARY KEY AUTO_INCREMENT, name VARCHAR(80), email VARCHAR(120), body TEXT, created TIMESTAMP DEFAULT CURRENT_TIMESTAMP);
INSERT INTO messages (name, email, body)
  SELECT * FROM (
    SELECT 'W. E. Cayote','w.cayote@canyonmail.example','To whom it may concern. This is my ninth letter. Your rocket skates have no brakes, your anvil has no sense of timing and your catalog has no shame. Refund everything. I will be ordering the tornado kit in the meantime.' UNION ALL
    SELECT 'W. E. Cayote','w.cayote@canyonmail.example','Your delivery competitor got to the bird seed before I did. Again. Why is your shipping slower than a bird? Case ACM-26-0466.' UNION ALL
    SELECT 'Rosa M.','rosa.m@example.com','Do you offer bulk pricing on the bird seed?'
  ) s WHERE NOT EXISTS (SELECT 1 FROM messages);
CREATE TABLE IF NOT EXISTS applications (id INT PRIMARY KEY AUTO_INCREMENT, name VARCHAR(80), email VARCHAR(120), filename VARCHAR(200), created TIMESTAMP DEFAULT CURRENT_TIMESTAMP);
DROP TABLE IF EXISTS internal_accounts;
-- site admin logins; the web box adds the returns desk account (web.sh)
CREATE TABLE IF NOT EXISTS staff_logins (id INT PRIMARY KEY AUTO_INCREMENT, username VARCHAR(40) UNIQUE, pw_hash VARCHAR(255), note VARCHAR(80), created TIMESTAMP DEFAULT CURRENT_TIMESTAMP);
SQL
echo "mysql: $($MY -N -e "SELECT COUNT(*) FROM ${RANGE_DB}.users") rows in ${RANGE_DB}.users; swap $(swapon --show --noheadings | wc -l)"
