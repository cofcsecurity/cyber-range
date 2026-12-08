# Accounts (organizer-only)

ACMEE has about 130 logins for 98 people, roles and services, plus a few
nobody can account for. No login or
password opens more than one box. That is too many to change by hand, so teams
should rotate them in bulk, which is the point.

## Where they come from

`setups/acme/make-users.py` generates `setups/acme/users.csv` (box, user,
password, admin, note) and the HR roster `docs/acmee-staff.md`. It is
deterministic: edit the script and re-run it, never edit the CSV by hand.

```bash
python3 setups/acme/make-users.py
```

The scored service accounts (`range_user`, `sambauser`, the `range` mailbox) have
their passwords in `provision/range.env`.

## What players get

| Handed out | What it is |
|---|---|
| `blue<i>` / `t<k>blue<i>` login (one per Blue player, its own password; `blue-bastion-credentials.txt`, one line each) | the jump box only |
| `acmee-credentials.txt` | every login in `users.csv` except the jump box and the unlisted accounts, plus the three service accounts, as `username password`, sorted by username. No box names. Written by `scripts/range-creds.sh` (and `range-discord.sh`) |
| `docs/acmee-staff.md` | the HR roster: name, department, title, username, current or left |

Players work out which box each login belongs to (try it, read `/etc/passwd`,
query AD). The four Windows `Administrator` lines have different passwords.

## How the accounts are laid out

```mermaid
flowchart LR
  subgraph linux["Linux boxes (local accounts)"]
    l["one IT admin per box<br/>+ 4 to 10 staff accounts"]
  end
  subgraph win["Windows members (local accounts)"]
    w["Administrator, a kiosk or backup login,<br/>a scanner and a support login"]
  end
  subgraph ad["Active Directory (51 users)"]
    a1["Access-WS1: Finance, Sales"] --> ws1["ws1"]
    a2["Access-WS2: HR, Legal, Marketing"] --> ws2["ws2"]
    a3["Access-FS1: Engineering"] --> fs["fs"]
    a4["Access-DC: IT"] --> dc["dc"]
  end
  subgraph svc["Scored service accounts"]
    s1["range_user"] --> m1["mysql"]
    s2["sambauser"] --> m2["samba"]
    s3["range mailbox"] --> m3["mail"]
  end
```

- Each AD user is in a department group and the access group of one home box.
  A member lets its own access group in over RDP and denies every other access
  group, plus the domain `Administrator`.
- Members join the domain with a one-time password for their own pre-created
  computer account, then rotate it. No domain password is stored on a member.
- Only the DC's user data holds AD passwords. Every Windows box blocks the
  instance metadata address after setup, and setup files under
  `C:\ProgramData\acmee` are readable by SYSTEM and Administrators only.

## Planted on every build

Account hygiene problems a real company has, so the account review means
something. All are in the `note` column of `users.csv`.

The roster and the credential list are a trusted source: everything they say is
true. The problems are where the boxes disagree with them.

| Problem | Accounts |
|---|---|
| Left the company, still enabled | 3 in AD, 3 on Linux (web, mail, mongo) |
| Unlisted: on no list Blue gets, no owner | 11: standard (`tmpuser`, `test`, `scanner`, `svc_print`, `jdoe`, `guest1`) and admin (`sysbackup`, `postmaster2`, `deploy` with sudo; `adm_temp` in Domain Admins; `helpdesk` local admin on ws1) |
| Admin rights outside IT | 1 Sales user in Domain Admins, 3 Linux staff in `sudo`/`wheel` (web, mail, mongo) |

## Changing passwords in bulk (what good teams do)

- Linux: `chpasswd` reads `user:password` lines, so one file changes every
  account on a box at once (`gpasswd` sets group passwords, not user ones). Leave
  `range` (the mailbox) and the service accounts out, or file a help desk ticket
  for them. Samba keeps its own password list: `smbpasswd` for `sambauser`.
- AD: `Get-ADUser -Filter * -SearchBase 'OU=ACMEE,...' | ForEach-Object {
  Set-ADAccountPassword $_ -Reset -NewPassword ... }`, with the new passwords
  written to a file only the team can read.
- Windows local accounts: `Get-LocalUser | Set-LocalUser -Password ...`.
