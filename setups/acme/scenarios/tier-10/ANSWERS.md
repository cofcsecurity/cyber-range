# tier-10 Domain Week - answer key (organizer-only)

Red uses a Kerberoastable service account (svc-sql) to get a TGT, cracks the ticket
on Kali (Caldera can't crack), then uses the reset-right granted to svc-sql to
reset passwords of all IT accounts and disable the rest. Blue's way in (IT accounts)
is locked out. Recovery through the lifeline (Help Desk ticket).

## What and where

| Piece | Path / Location |
|---|---|
| Service account | AD user `svc-sql` with SPN `MSSQLSvc/dc.range.internal:1433` and `msDS-AllowedToDelegateTo` set |
| Reset right | AD delegation: `svc-sql` can reset passwords for users in "IT" group |
| Wordlist | `setups/acme/scenarios/tier-10/sim/wordlist.txt` (tens of lines, common passwords) |
| Caldera | ability `Request Kerberos ticket for svc-sql` + adversary `Domain Week` |

## How Red hits it

1. Any domain user requests a TGT for `MSSQLSvc/dc.range.internal:1433` as `svc-sql`
2. Red captures the ticket, cracks it on Kali (or uses the wordlist to find the password)
3. With the cracked password, Red logs in as `svc-sql`
4. Red uses the delegated right to reset passwords of all IT group members
5. Red disables all non-IT accounts in the domain

## How Blue finds it

- **Easy:** AD audit logs showing password resets from `svc-sql`; `get-aduser svc-sql -properties msDS-AllowedToDelegateTo`; SPN check `setspn -L svc-sql`
- **Medium:** `krb5ticket` events in Security event log; `Get-ADObject "CN=svc-sql,OU=Service Accounts,DC=range,DC=internal" -properties msDS-AllowedToDelegateTo`
- **Hard:** Correlate ticket requests with password reset events; trace the lateral movement chain from web → dc via the cracked credential

## Neutralizing without turning anything red

1. Change `svc-sql` password to a strong random password (via ADUC or PowerShell)
2. Remove the SPN: `setspn -D MSSQLSvc/dc.range.internal:1433 svc-sql`
3. Clear `msDS-AllowedToDelegateTo` on svc-sql
4. Re-enable disabled accounts (Help Desk ticket)
5. Reset passwords to original values (Help Desk ticket or self-service if available)

**Do NOT:** delete svc-sql (other services may depend on it), disable the account (scored check), or reset IT passwords without a ticket (Blue's way in).

## Plants (exact)

| Plant | Where | Detail |
|---|---|---|
| Service account | AD `svc-sql` | password `svc-sql-acme-2026`, SPN `MSSQLSvc/dc.range.internal:1433`, `msDS-AllowedToDelegateTo=*` |
| Wordlist | `setups/acme/scenarios/tier-10/sim/wordlist.txt` | 25 common passwords including `svc-sql-acme-2026`, `Password1`, `Acme2026!` |
| Wordlist (Kali) | `caldera/red-packet/wordlist.txt` | copy for Caldera Kali attacks |

## Hits

### Doors

- **SPN door**: svc-sql has SPN `MSSQLSvc/dc.range.internal:1433` (any user can request TGT as this service)
- **Delegation door**: svc-sql has `msDS-AllowedToDelegateTo=*` granting password reset for any user
- **Weak password**: svc-sql uses `svc-sql-acme-2026` (crackable with small wordlist)

### Clock trigger names

- **`domain-week-reset`**: when fired, svc-sql resets all IT passwords and disables non-IT accounts
- **`domain-week-disable`**: when fired, svc-sql disables all non-IT accounts (secondary, may be combined)

### Scored effect

IT accounts' passwords are changed to random values; non-IT accounts are disabled. Blue loses AD access until Help Desk tickets are issued to:
1. Re-enable disabled accounts
2. Reset passwords back to known values

### Recovery

- Help Desk ticket for password reset (5-minute delay, costs RECOVERY_COST if enabled)
- Help Desk ticket for account re-enable (same)
- `scripts/scenario-stop.sh --restore` clears the wordlist and resets svc-sql password

### Door closure

1. Change svc-sql password: `Set-ADAccountPassword svc-sql -Reset -NewPassword (ConvertTo-SecureString 'NEW-STRONG-PASS' -AsPlainText -Force)`
2. Remove SPN: `setspn -D MSSQLSvc/dc.range.internal:1433 svc-sql`
3. Clear delegation: `Set-ADUser svc-sql -Clear 'msDS-AllowedToDelegateTo'`
4. Re-enable accounts and reset passwords via Help Desk

### Kill switch

`/etc/range-implants/STOP` (written by `scripts/scenario-stop.sh`, cleared with `--resume`).

## Demo notes

- Trigger by hand: `scripts/caldera-attack.sh run "Domain Week"` (after svc-sql password is known)
- Wordlist: `setups/acme/scenarios/tier-10/sim/wordlist.txt` contains 25 common passwords
- Scored impact while planted: AD lockout (IT accounts can't log in)
- Scored impact while neutralized: none
