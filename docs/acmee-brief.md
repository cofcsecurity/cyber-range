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

About a hundred people work, or worked, at ACMEE, in nine departments: IT, Finance,
Sales, HR, Legal, Marketing, Engineering, Customer Returns and Customer Support.
HR keeps the staff roster ([acmee-staff.md](acmee-staff.md)): name, department,
title, username, whether the person still works here, and whether IT approved
admin rights for them. HR does not know which
systems anyone signs in to. The roster is up to date.

Company policy, as written:

- Administrator rights go only to the people marked **Admin: Yes** in the staff
  roster and to the IT role accounts below marked Yes. Everyone else gets a
  standard account.
- Staff who leave lose their access on their last day.
- Each person signs in to the systems their job needs, and nothing else.
- Windows staff sign in only on their own department's machine: Finance and Sales
  on workstation 1, HR, Legal and Marketing on workstation 2, Engineering on the
  Windows file server, IT on the domain controller.

## Things on the network that are not yours to change

Some things are not part of the company's own systems and are not an attack. Leave them alone:

- Files named `range-overview-notice.txt` (in `/etc` or `C:\ProgramData`).
- On the monitoring server, the user `overview` and the services `overview-collector`
  and `overview-web`. They feed a read-only display for the people watching.
- The AWS Systems Manager agent on each box, and the commands it runs.
- Service checks from 10.0.20.10, the monitoring server.
- The `gold` login on the Linux boxes and the files under `/opt/whiteteam`: the Gold Team's own.
- A `[WHITE TEAM]` line in the status bar of a command-line session: the White Team can see that
  session. It is a stated rule, not a fault.

Everything else that does not fit this brief is still worth a closer look.

## Accounts that are not people

| Account | What it is for | Admin |
|---|---|---|
| `netadmin`, `webdev`, `dbadmin`, `fsops`, `mailadmin`, `mongoadmin` | IT administrator accounts, one per Linux server | Yes |
| `Administrator` | built-in administrator on each Windows machine and the domain | Yes |
| `fsbackup` | backup operator on the Windows file server | Yes (backups need it) |
| `kiosk1`, `kiosk2` | front desk kiosks | No |
| `scanner1`, `scanner2`, `scanfs` | scan-to-folder logins for the copiers | No |
| `support1`, `support2`, `supportfs` | local IT support logins on the Windows machines | No |
| `returns.desk` | the returns desk's login to the website's admin panel | Website admin panel only |
| `rdesk` | runs the returns desk's review job on the web server (no password) | No |
| `range_user` | the website's database login | No (website database only) |
| `sambauser` | the shared folder's login (no shell) | No |
| `range` | the company mailbox (no shell) | No |

Accounts that come with the operating system (`root`, `www-data`, `mysql`,
`nobody` and so on) are expected.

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
| Workstations 1 and 2 | staff desktops | Finance and Sales (1); HR, Legal and Marketing (2) |

## What normal looks like

- Customers browse the site, post reviews, look up support cases and apply for
  jobs. The returns desk reads new reviews and applications through the admin
  panel throughout the day, from the web server itself.
- The workstations open the shared folder every few minutes.
- The monitoring server signs in to each public service on a schedule from its own
  address, to be sure it still works. Do not block it.
- Staff sign in where their job needs them (see the policy above).

## The rules that matter

- Keep the public services working. A service that is up but returning errors is
  down as far as customers are concerned.
- If you change a password the monitoring server uses, tell the Gold Team through the
  Help Desk, or monitoring will show that service as down.
- Write things down as you go: what you found, when, and what you changed. You
  will be asked for it.
