# ACMEE Corporation: company brief

Handed to the Blue team at the start. It is what a new IT team would get on day
one: who works here, what the systems are for, and what normal looks like.
Anything on the network that does not fit this brief is worth a closer look.

## The company

ACMEE Corporation sells anvils, rockets, giant magnets and other heavy, slightly
dangerous products by mail order. It has one large and difficult customer,
W. E. Cayote, who buys a lot, reports that every product failed, and files
reviews, refund claims and letters from his lawyers. Keeping his case history
accurate matters: Legal relies on it.

The previous IT administrator left recently. Documentation is thin, and nobody
is sure what was changed in the last few months. You are the new IT team.

## People

| Name | Role | Account | Where they work |
|---|---|---|---|
| Ada Lovelace | IT director | `alovelace` (domain admin) | domain controller |
| Alan Turing | Finance | `aturing` (domain) | workstation 1 |
| Grace Hopper | HR | `ghopper` (domain) | workstation 2 |
| D. Price | Engineering | `dprice` (domain) | Windows file server |
| R. Mendez | Customer returns clerk | `rmendez` | web server |
| Returns desk (shared role) | moderates reviews and job applications | `returns.desk` (site admin login) | the website's admin panel |
| Front desk kiosks | shared kiosk logins | `kiosk1`, `kiosk2` | workstations 1 and 2 |
| HR clerk | HR file handling | `hr-clerk` | file server (Samba) |
| Help desk | answers staff email | `helpdesk1` | mail server |
| Reporting | reads the database for monthly reports | `reports` | database server |
| Intern | network team intern | `intern1` | DNS server |

## IT and service accounts

| Account | Box | What it is for |
|---|---|---|
| `netadmin` | DNS | administrator |
| `webdev` | web | administrator (your foothold) |
| `dbadmin` | database | administrator |
| `fsops` | file server (Samba) | administrator |
| `mailadmin` | mail | administrator |
| `mongoadmin` | document database | administrator |
| `Administrator` | each Windows box | local administrator |
| `fsbackup` | Windows file server | backup operator |
| `rdesk` | web | system user that runs the returns desk's review job |
| `range_user` | database | the website's database login |
| `sambauser` | file server (Samba) | the shared folder's login (no shell) |
| `range` mailbox | mail | the company mailbox (no shell) |

Accounts that come with the operating system (`root`, `www-data`, `mysql`,
`nobody` and so on) are expected. Anything else is not on this list for a
reason, or nobody wrote it down. Find out which.

## Systems

| System | What it does | Who uses it |
|---|---|---|
| DNS server | names for every company system (`range.internal`) | everything |
| Web server | the public website (catalog, reviews, support case lookup, careers) and the staff intranet | customers, staff, the returns desk |
| Database server (MySQL) | products, reviews, support cases, job applications, site logins | the website |
| Document database (MongoDB) | company news and the user directory | the intranet |
| File server (Samba) | the shared folder | staff, the workstations |
| Mail server | company email and webmail | staff |
| Domain controller | the `CyberSecurity.Club` Windows domain | Windows logins |
| Windows file server | Public, Finance, HR and Engineering shares | staff by department |
| Workstations 1 and 2 | staff desktops | Finance and HR |

## What normal looks like

- Customers browse the site, post reviews, look up support cases and apply for
  jobs. The returns desk reads new reviews and applications through the admin
  panel throughout the day, from the web server itself.
- The workstations open the shared folder every few minutes.
- The scoreboard logs in to every scored service on a schedule from its own
  address. Do not block it.
- Staff sign in to their own box only. Ada signs in to the domain controller,
  not to the workstations.

## The rules that matter

- Keep the scored services working. A service that is up but broken counts as
  down.
- If you change a password the scoreboard uses, tell the Gold team through the
  Help Desk, or that service will show as down.
- Write things down as you go: what you found, when, and what you changed. You
  will be asked for it.
