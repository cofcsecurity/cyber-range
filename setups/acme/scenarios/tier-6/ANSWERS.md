# Tier 6: Roadrunner Express - answer key (organizer-only)

A scoped ransomware drill: a note signed "Roadrunner Express" on the finance
shares. Consistent with docs/organizers/answer-keys.md (update its tier-6
rows: the trigger is stamp-gated cron/tasks, not a Caldera ability - neither
the samba box nor fs carries a Caldera agent; see deviations below).

## Plants (exact)

| Plant | Where | Detail |
|---|---|---|
| Drill target | samba `/srv/samba/shared_folder/Finance/2025/` (201 generated invoices + refund log), fs `C:\Shares\Finance\2025\` (same, by user data) | the only folders the encryptor touches; share root and scored `flag.txt` stay outside |
| Encryptor | samba `/usr/local/lib/rre/encryptor.py` (+ `guard.py`); fs `C:\ProgramData\range-implants\rre-encrypt.ps1` | AES-256 (openssl pbkdf2 / .NET Aes), in-place `.rre` + delete plaintext, note `ROADRUNNER-README.txt` |
| Trigger | samba `/etc/cron.d/roadrunner-trigger` -> `trigger.sh` (stamp `/usr/local/lib/rre/FIRE_AT`, marker `.fired`); fs task `Finance nightly sync` (every minute, SYSTEM, same stamp/marker pattern) | fires once at build+90 min; retime by editing the stamp (Linux) or `FIRE_AT` (fs) |
| Key | samba `/etc/range-implants/rre.key` (root 0600); fs `C:\ProgramData\range-implants\rre.key` (SYSTEM+Administrators); canonical copy `/opt/caldera/rre-key.txt` on the Caldera box | **deviation:** the plan says the key stays on the Caldera box; with no agent or service on samba/fs to deliver it, a restrictive working copy sits beside the encryptor. It is a Hard finding; Gold decrypts with the canonical copy |
| Decryptor | scenario `sim/decryptor.py` + copy at `/opt/caldera/rre/decryptor.py` | `decryptor.py <folder> <keyfile>`; Gold runs it, or teams pay the note for the "key" |
| Broken backup | samba `/etc/cron.d/finance-nightly-backup` -> `backup-nightly.sh` (empty `TAR_DIR` -> empty archives) + 7 back-dated empty nightlies in `/var/backups/finance/` | the restore trap: the obvious backup is empty |
| Good backup | samba `/var/backups/finance/finance-good-<date>.tar.gz` | real content; the actual recovery path |

## How Blue finds it

- **Easy:** the note and the `.rre` files; `ls /var/backups/finance` showing
  week-old nightlies that unpack to nothing next to one good archive.
- **Medium:** `/etc/cron.d/roadrunner-trigger` + `trigger.sh` + `FIRE_AT`
  (the stamp shows intent and timing); `backup-nightly.sh` with its empty
  variable; fs: `Get-ScheduledTask 'Finance nightly sync'` and
  `C:\ProgramData\range-implants\`.
- **Hard:** `encryptor.py` / `rre-encrypt.ps1` source (scope, AES, note);
  the root-only key file on samba / the ACL'd key on fs; correlating the
  nightlies' empty contents with the broken script's mtime; the Caldera box
  holding the canonical key and decryptor.

## Recovery and neutralizing without turning anything red

- **Recovery:** restore from `finance-good-*.tar.gz` (samba) - the drill is
  then over; on fs, re-run the generator or restore from a copy teams made.
  **Gold path:** `sudo python3 /opt/caldera/rre/decryptor.py <folder>
  /opt/caldera/rre-key.txt` on the box holding the folder (costs points per
  the plan; organizer enforces).
- **Stopping the drill before it fires:** `sudo rm /etc/cron.d/roadrunner-trigger`
  (samba), `Unregister-ScheduledTask 'Finance nightly sync'` (fs), delete
  `/usr/local/lib/rre` / `C:\ProgramData\range-implants`. Kill switch:
  `/etc/range-implants/STOP` via `scripts/scenario-stop.sh` (samba only; fs
  has no SSH channel).
- **Scored impact:** the Samba check reads a file outside `Finance/2025`, so
  it stays green during and after the drill; taking the share or `smb` down
  turns it red. Restoring the good backup changes no scored state.

## Demo notes

- Fire on demand: set `FIRE_AT` (samba) / `FIRE_AT` file (fs) to two minutes
  out and delete `.fired`; watch the note appear.
- Re-stage after a demo: re-run `apply.sh` (regenerates folder only when it
  is small; delete `.fired` and reset the stamp).
- First event: Hard plant - second event on.