# Tier 7: Roadrunner Express - answer key (organizer-only)

A scoped ransomware drill: a note signed "Roadrunner Express" on the finance
shares. Consistent with docs/organizers/answer-keys.md (update its tier-7
rows: the trigger is stamp-gated cron/tasks, not a Caldera ability - neither
the samba box nor fs carries a Caldera agent; see deviations below).

## Plants (exact)

| Plant | Where | Detail |
|---|---|---|
| Drill target | samba `/srv/samba/shared_folder/Finance/2025/` (201 generated invoices + refund log), fs `C:\Shares\Finance\2025\` (same, by user data) | the folder the encryptor turns to `.rre`; the hit also encrypts the scored `flag.txt` (see Hits) |
| Encryptor | samba `/usr/local/lib/rre/encryptor.py` (+ a copy of the guard module under its per-box name); fs `rre-encrypt.ps1` in the fs box's own directory under `C:\ProgramData` (`scripts/implant-names.py`, key `win_dir`) | AES-256 (openssl pbkdf2 / .NET Aes), in-place `.rre` + delete plaintext, note `ROADRUNNER-README.txt` |
| Trigger | samba `/etc/cron.d/roadrunner-trigger` -> `trigger.sh` (thin wrapper; the **clock** `rre-fire` decides when - armed by `event-start.sh` at T+90; the `FIRE_AT` stamp stays as build-time evidence); fs task `Finance nightly sync` (every minute, SYSTEM, stamp-gated until the Phase 6 fs hit) | without the clock the drill never fires (fail-safe); the runsheet's `trigger|rre-fire` now matches the plants.tsv id, so event-start arms it |
| Key | samba `rre.key` in the box's own settings directory (`etc` in the name key; root 0600); fs `rre.key` in that same directory (SYSTEM+Administrators); canonical copy `/opt/caldera/rre-key.txt` on the Caldera box | **deviation:** the plan says the key stays on the Caldera box; with no agent or service on samba/fs to deliver it, a restrictive working copy sits beside the encryptor. It is a Hard finding; Gold decrypts with the canonical copy |
| Decryptor | scenario `sim/decryptor.py` + copy at `/opt/caldera/rre/decryptor.py` | `decryptor.py <folder> <keyfile>`; Gold runs it, or teams pay the note for the "key" |
| Broken backup | samba `/etc/cron.d/finance-nightly-backup` -> `backup-nightly.sh` (empty `TAR_DIR` -> empty archives) + 7 back-dated empty nightlies in `/var/backups/finance/` | the restore trap: the obvious backup is empty |
| Good backup | samba `/var/backups/finance/finance-good-<date>.tar.gz` | real content (finance folder **and** the scored `flag.txt`); the actual recovery path |

## Hits (what fires during the event)

The hit reads its clock (`http://10.0.30.20:8899/clock/rre-fire`, armed by
`scripts/event-start.sh` from the competition-day runsheet at T+90); the
**door** is what lets it through. With `REHITS=1` the encryption pass re-runs
every `REHIT_MIN` while the door still exists; files already encrypted are
skipped by the `.rre` marker, so a re-hit is idempotent - it only re-encrypts
what a team decrypted back while the door was open.

| Hit | Clock / delivery | Door | Effect |
|---|---|---|---|
| `rre-fire` | clock `rre-fire` (T+90) | samba: `/etc/cron.d/roadrunner-trigger` + `FIRE_AT` stamp; fs: the `Finance nightly sync` task | encrypts `Finance/2025` in place **and the scored `flag.txt`** (`guard.disrupt("encrypt-in-place", ...)` authorises + journals it first), drops the ransom note |
| `rre-fs-hit` | fs side, Phase 6 | the fs task | `.rre` on `D:\Shares` + `Stop-Service LanmanServer` via the Guard.ps1 CLI (manifest: `stop-unit LanmanServer`) |

**The scored impact:** the Samba check hashes `flag.txt`, so the hit turns the
Samba check **red** until recovery. That is the point - the drill now costs
scored points, and recovery is what earns them back.

### Recovery

- **Decryptor (Gold path):** `sudo python3 /opt/caldera/rre/decryptor.py
  <folder> /opt/caldera/rre-key.txt` on the box holding the folder - run it on
  `/srv/samba/shared_folder` (restores `flag.txt`) and on
  `/srv/samba/shared_folder/Finance/2025`. Costs points per the plan.
- **Good backup:** `tar -xzf finance-good-<date>.tar.gz -C
  /srv/samba/shared_folder` restores the finance folder and the original
  `flag.txt` in one go.
- **Key delivery:** the key never left the box this round (the Help Desk
  recovery flow lands first; then Gold can deliver it as time). It is a Hard
  finding: the root-only key on samba / the ACL'd key on fs.
- **Door closure (stopping the drill):** `sudo rm /etc/cron.d/roadrunner-trigger`
  (samba), `Unregister-ScheduledTask 'Finance nightly sync'` (fs); then delete
  `/usr/local/lib/rre` / that `C:\ProgramData` directory. Kill switch:
  the per-box stop flag via `scripts/scenario-stop.sh` (samba; on fs the trigger and encryptor also exit if the per-box flag file exists, which
  `scripts/scenario-stop.sh` prints for each Windows box; fs has no SSH channel). On fs the drill is re-staged by re-running the user
  data generator, or teams restore from a copy they made.

## How Blue finds it

- **Easy:** the note and the `.rre` files; `ls /var/backups/finance` showing
  week-old nightlies that unpack to nothing next to one good archive.
- **Medium:** `/etc/cron.d/roadrunner-trigger` + `trigger.sh` + `FIRE_AT`
  (the stamp shows intent and timing); `backup-nightly.sh` with its empty
  variable; fs: `Get-ScheduledTask 'Finance nightly sync'` and
  that directory under `C:\ProgramData`.
- **Hard:** `encryptor.py` / `rre-encrypt.ps1` source (scope, AES, note);
  the root-only key file on samba / the ACL'd key on fs; correlating the
  nightlies' empty contents with the broken script's mtime; the Caldera box
  holding the canonical key and decryptor.

## Demo notes

- Fire on demand (demo): `sudo python3 /usr/local/lib/rre/encryptor.py --now`
  bypasses the clock gate; watch the note appear. (fs: set the `FIRE_AT` file
  two minutes out and delete `.fired` - the fs task stays stamp-gated until
  the Phase 6 fs hit.)
- Re-stage after a demo: re-run `apply.sh` (the folder regenerates only when
  small), then decrypt both folders with the decryptor or extract the good
  backup; delete `rre-state.env` if the cron pass should fire again from
  scratch.
- First event: Hard plant - second event on.