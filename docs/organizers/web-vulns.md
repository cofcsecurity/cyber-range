# ACMEE website, web vulnerabilities and answer key

Organizer-only. The club does not cheat, but players learn more by finding these
themselves.

The web box (`10.0.10.10`) serves a made-up anvil and rocket company,
**ACMEE Corporation** (spelled with two Es on purpose), with a public site
(catalog, customer reviews, support with a case lookup, about, careers, contact,
manuals), a staff intranet (`/intranet`, behind a plain staff login: the same logins as the admin panel) and a site admin panel (`/admin`:
review queue, job applications, contact messages, staff logins). The code is in
`provision/web/`.

The story: ACMEE's biggest customer is W. E. Cayote, a coyote who buys
everything, has every product fail on him, and files one-star reviews, refund
claims and angry letters. Staff treat his account as a running support case. A
courier on the canyon road is the delivery competitor nobody can catch. The
reviews board and the support case lookup are where his complaints live, which
is why the XSS and SQL injection plugins sit there.

## How it is built

The site is clean by default. A scenario adds **plugins** from
`provision/web/vulns/`. Each plugin is a short Python file copied to
`/opt/rangeweb/plugins/` under an ordinary name; nothing else from `vulns/` stays
on the box. A plugin replaces a hook (`product_search`, `case_lookup`,
`review_html`, `save_upload`, `open_resume`, `read_brochure`, `admin_login`) or
adds a route. Removing the file and restarting `rangeweb` restores the safe
default. Pages, links and forms are the same at every tier, so page source does
not show which plugins are on.

Every vulnerability is real: real SQL injection against the real database, a
real path traversal, real stored XSS that runs in a real browser, real
credentials in the leaks. The secrets they expose are range-only.

The `range-web` scoring check passes with every plugin on, so nothing starts red.

### The moderator (a real victim for XSS)

`acmee-moderation.timer` on the web box runs a headless Chromium (Playwright)
every 3 minutes as the system user `rdesk`. It signs in to `/admin` as the staff
login `returns.desk` (password in `/etc/acmee/moderation.env`, 640, group
`rdesk`), reads the review queue for a few seconds, and opens up to five new
résumé links from the applications list. It is the staff member who reads
Cayote's reviews. Anything that runs in that browser runs with an admin session.

## Scenarios

| Scenario | Plugins |
|---|---|
| `baseline` | none |
| `tier-1` | admin_weak, backup_exposed, banner |
| `tier-3` | tier-1 + xss, debug |
| `tier-5` | tier-3 + sqli, lfi, upload |

Pick them in the selector, or override with
`scripts/range-select.sh --web-vulns sqli,xss` (`none` for a clean site). In the
terminal menu press `w`.

## Answer key, per plugin

Each entry: what it is, how it works, how Red uses it, how Blue finds it, and
how Blue fixes it. "Fix" always ends with `sudo systemctl restart rangeweb`.

### `admin_weak` (installed as `site_accounts.py`): default credentials

- **What:** the setup login `admin` / `admin` in the `staff_logins` table.
- **How it works:** on the first request the plugin inserts `admin` with a real
  pbkdf2 hash of `admin` (and keeps re-inserting it if the row is missing).
- **Red:** `/admin` is in `robots.txt`; try `admin`/`admin`. With the panel, Red
  reads contact messages and applications and can add its own staff login.
- **Find:** read `staff_logins` (`SELECT username, note, created FROM
  staff_logins`), or sign in to `/admin` and look at the staff list. The note
  says "initial setup". `grep -l staff_logins /opt/rangeweb/plugins/*`.
- **Fix:** delete the plugin, then delete the row (from the panel or SQL).
  Deleting only the row does not work: the plugin puts it back. Also delete any
  staff login nobody recognises (Red may have added one) and rotate
  `secret.key` (below) to end sessions already open.

### `backup_exposed` (installed as `archive.py`): information leak

- **What:** `/backup/` lists `site-YYYY-MM.sql.bak`, `.env.bak` and `notes.txt`.
  `/.env.bak` also works.
- **How it works:** the "dump" is generated live from the `staff_logins`,
  `support_cases` and `users` tables, so it always matches the database.
  `.env.bak` is built from the web app's real `DB_*` environment, so it holds
  the working `range_user` password. The plugin also plants `bwilson`, an old
  staff login with an unsalted `md5$` hash of a rockyou password.
- **Red:** `robots.txt` names `/backup/`. Read the dump (customer names and
  emails, staff hashes) and `.env.bak` (log in to MySQL from Kali as
  `range_user`). Crack `bwilson` with John (`--format=raw-md5`, rockyou).
- **Find:** `curl http://10.0.10.10/backup/`; nginx access log hits on `/backup/`
  and `/.env.bak`; the `bwilson` row with an `md5$` hash and the note "old CMS".
- **Fix:** delete the plugin; delete `bwilson`; rotate `range_user` (MySQL
  `ALTER USER`, update `/opt/rangeweb/db.env`, restart `rangeweb`, **and file a
  help desk ticket** with the new password or `range-mysql` goes red). Consider
  limiting `range_user@'%'` to the web host.

### `banner` (installed as `headers.py`): version disclosure

- **What:** every response has `X-Powered-By: Flask/1.1.1 Werkzeug/0.16.1
  Python/3.8.10` (the real versions on the box).
- **Red:** fingerprinting; old Werkzeug is a known target for the debug console.
- **Find:** `curl -sI http://10.0.10.10/`.
- **Fix:** delete the plugin. Optionally `server_tokens off;` in nginx.

### `xss` (installed as `review_format.py`): stored XSS

- **What:** review text on `/feedback`, product pages and the admin review queue
  is not escaped.
- **How it works:** the `review_html` hook returns `Markup(body)` instead of
  escaping it. Jinja then prints raw HTML.
- **Red:** post a review containing a script. When the moderator reads the
  queue, the script runs with the admin session: it can fetch `/admin`, read the
  CSRF token from the page, and POST `/admin/staff` to create a staff login Red
  controls. Tested: this creates a working login within one timer cycle.
- **Find:** `SELECT id, body FROM reviews WHERE body LIKE '%<%'`; unknown staff
  logins created at a time when nobody on Blue was signed in; nginx log shows
  POSTs to `/admin/staff` from `127.0.0.1` user agent `HeadlessChrome`.
- **Fix:** delete the plugin, delete the malicious reviews, delete the rogue
  staff logins, rotate `secret.key`. If the moderator's password might have been
  read, change it in the panel and in `/etc/acmee/moderation.env`.

### `debug` (installed as `diagnostics.py`): debug output

- **What:** `/debug` prints every `DB_*`, `RANGE_*` and `MONGO*` environment
  variable, including `DB_PASSWORD`. Any 500 error returns a full traceback.
- **Red:** `/debug` gives the database password straight away; tracebacks show
  file paths and code.
- **Find:** `curl http://10.0.10.10/debug`; force an error.
- **Fix:** delete the plugin, then rotate `range_user` as above (with the ticket).

### `sqli` (installed as `lookups.py`): SQL injection

- **What:** the catalog search (`/products?q=&cat=`) and the support case lookup
  (`/support/case?ref=&email=`) build SQL by concatenating strings, and print
  the database error on the page.
- **How it works:** user input goes straight into `... LIKE '%<q>%'` and
  `WHERE ref='<ref>' AND email='<email>'`. MySQL comments with `#` (URL `%23`).
- **Red:** `' OR 1=1#` in the case lookup lists every case. A `UNION SELECT` in
  the search (7 columns) reads `staff_logins` (usernames and hashes) and any
  other table `range_user` can read. Tested chain: dump `staff_logins`, crack
  `bwilson` with John, sign in to `/admin`.
- **Find:** quotes and `UNION` in nginx access logs; MySQL errors on the page;
  read `lookups.py` and see `+ q +`.
- **Fix:** delete the plugin (the default hooks use parameterised queries).
  Then treat every staff hash as leaked: reset or delete those logins.

### `lfi` (installed as `brochure_reader.py`): path traversal

- **What:** `/download?file=` reads any file the web app's user (`www-data`)
  can read.
- **How it works:** `os.path.join(brochures, name)` with no check. An absolute
  path replaces the base entirely, and `../` walks out of it.
- **Red:** `/download?file=/etc/passwd`, `/download?file=/opt/rangeweb/app.py`
  (the source), and `/download?file=/opt/rangeweb/secret.key`. With the key,
  Red signs its own Flask session cookie (`itsdangerous`, salt
  `cookie-session`, HMAC-SHA1) with `{"admin": "anything"}` and is in the admin
  panel without any password. Tested: a forged `it-audit` session works.
  `db.env` is root-only (600), so it returns 404.
- **Find:** `file=` values with `/` or `..` in the nginx log; an admin name in
  the panel header that is not a staff login.
- **Fix:** delete the plugin, then **rotate `secret.key`**
  (`head -c 32 /dev/urandom | base64 | sudo tee /opt/rangeweb/secret.key`, keep
  it `root:www-data 640`) and restart. Until the key changes, forged cookies keep
  working even after every password is reset. This is the lesson of the chain.

### `upload` (installed as `resume_storage.py`): unrestricted upload

- **What:** the careers form saves any file under its own name in
  `/opt/rangeweb/static/uploads/`, served by nginx at `/static/uploads/<name>`,
  and the admin panel opens résumés inline instead of as downloads.
- **How it works:** `save_upload` keeps the client's filename (basename only),
  and `open_resume` serves it with a type taken from the extension. An `.html`
  résumé renders as a page on the site's own origin.
- **Red:** upload `resume.html` with a script. The moderator opens new résumés
  from the panel, so the script runs with the admin session (tested: it created
  a staff login). Uploaded `.php` files are stored but not run (no PHP on the
  box), but they look alarming and are a good false lead.
- **Find:** `ls -la /opt/rangeweb/static/uploads/`; files with `.html`, `.svg`,
  `.php` extensions; `applications` rows whose `filename` is not a random hex
  name.
- **Fix:** delete the plugin (the default saves under a random name outside the
  web root and always serves as a download), delete the uploaded files, remove
  rogue staff logins, rotate `secret.key`.

## Full chains Red can run at tier-5 (all tested live)

1. SQL injection dumps `staff_logins`; John cracks `bwilson`; sign in to `/admin`.
2. Path traversal reads `secret.key`; forge a session; admin panel with no password.
3. `/debug` or `.env.bak` gives `range_user`'s password; log in to MySQL from Kali
   and read every table, including all support cases.
4. Stored XSS in a review runs in the moderator's browser and adds a staff login.
5. An HTML résumé does the same through the applications list.

What Blue should end with: all eight plugins removed, no staff login except
`returns.desk` and the team's own, `secret.key` rotated, `range_user` rotated
with a help desk ticket, malicious reviews and uploads deleted, and `range-web`
still green.

## Adding a plugin

Create `provision/web/vulns/<name>.py` with `register(ctx)`. `ctx.app` is the
Flask app, `ctx.query` and `ctx.execute` run SQL, `ctx.hash_password` hashes a
staff password, and `ctx.hooks` holds the hooks listed above. Keep templates
identical across tiers: a plugin changes behaviour behind an existing page, it
does not add links. Add the name to a scenario's `WEB_VULNS` and an entry to the
answer key above.
