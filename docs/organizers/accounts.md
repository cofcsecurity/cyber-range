# Accounts (organizer-only)

No login or password opens more than one box. The table is
`setups/acme/users.csv` (organizer-only); do not share
this page with players.

```mermaid
flowchart LR
  subgraph handed["Handed to players"]
    player["player<br/>jump box only"]
    foot["webdev<br/>web box only (foothold)"]
  end
  subgraph local["Local accounts, one set per box"]
    l1["dns, web, mysql, samba,<br/>mail, mongo: own admin<br/>+ standard user"]
    l2["fs, ws1, ws2: own local<br/>Administrator + one user"]
  end
  subgraph adusers["AD users, one home box each"]
    a1["alovelace (Domain Admins)"] --> dc2["ad"]
    a2["aturing (Finance)"] --> w1["ws1"]
    a3["ghopper (HR)"] --> w2["ws2"]
    a4["dprice (Engineering)"] --> f1["fs"]
  end
  subgraph svc["Scored service accounts, one password each"]
    s1["range_user"] --> m1["mysql"]
    s2["sambauser (no shell)"] --> m2["samba"]
    s3["range mailbox (no shell)"] --> m3["mail"]
  end
```

Members join the domain with a one-time password for their own computer
account, rotate it, and drop `Domain Admins` from their local Administrators
group. Windows user data (which holds that box's passwords) is unreachable after
setup: every Windows box blocks the instance metadata address.

## Rules

- Linux boxes get one admin and, on some, one standard user.
- Windows boxes have their own local accounts. Each Active Directory user has
  one home box (`domain:<box>` in the CSV) and is allowed in over RDP only
  there: `aturing` on ws1, `ghopper` on ws2, `dprice` on fs, and the domain
  admin `alovelace` on the DC. Members remove `Domain Admins` from their local
  Administrators group after joining, so domain admin is not a key to every box.
- Members join the domain with a one-time password for their own pre-created
  computer account, then rotate it. No domain password is stored on a member.
- Only the DC's user data holds AD passwords. Every Windows box blocks the
  instance metadata address after setup, and setup files under
  `C:\ProgramData\acmee` are readable by SYSTEM and Administrators only.
- The scored service accounts each have their own password in
  `provision/range.env`: `range_user` (MySQL), `sambauser` (Samba share,
  no shell) and the `range` mailbox (no shell).
