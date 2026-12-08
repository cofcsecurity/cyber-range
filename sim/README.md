# sim/ - planted range samples and their shared safety pieces

Source for the scenario implants described in
[docs/organizers/scenario-plans.md](../docs/organizers/scenario-plans.md).
Everything here is **source only**: samples are installed on range boxes by a
scenario's `apply.sh` (Linux) or by the scenario's `windows/*.ps1` in the
Windows user data, and disappear when the range is destroyed. Samples are
never run on a laptop and never committed as binaries.

## Layout

| Path | What |
|---|---|
| `guard.py` | Python containment guard. Source of truth; each scenario's `apply.sh` copies it into the sample's working directory on the box. |
| `Guard.ps1` | PowerShell mirror of the guard for Windows samples. Shipped the same way. |
| `README.md` | This file. |

Per-scenario samples live in `setups/acme/scenarios/<tier>/sim/` (Linux) and
`setups/acme/scenarios/<tier>/windows/` (Windows), never here.

## The guard contract

Every sample calls the guard first; exit code 2 means "refused".

Python:

```python
import guard
guard.check(dest="10.0.10.5", dest_allow=["10.0.10.5"],   # network sample
            path="/usr/local/lib/dns-metrics/queue",       # file sample
            root="/usr/local/lib/dns-metrics")             # defaults to guard.py's own dir
guard.poll()          # in any loop: exits within 3 s of the stop flag
guard.env_required("RRE_KEY")   # run-time-only values (keys), never on disk
```

PowerShell:

```powershell
. C:\ProgramData\range-implants\<sample>\Guard.ps1
Assert-Checked -Dest '10.0.30.20' -DestAllow @('10.0.30.20') `
               -Path 'C:\ProgramData\range-implants\<sample>\queue'
Wait-StopFlag        # in any loop
$v = Get-GuardEnvRequired RRE_KEY
```

What the guard enforces (docs/organizers/scenarios.md "Containment rules"):

1. **Host**: the box must have an address in `10.0.0.0/16`, else exit. This
   also means a sample copied to a laptop refuses to run.
2. **Destinations**: IP literals only, inside `10.0.0.0/16`; never resolve
   names. Known range endpoints: Caldera `10.0.30.20`, DNS `10.0.10.5`.
   `dest_allow` tightens this to exact IPs per sample.
3. **Paths**: everything the sample touches must resolve inside its one
   working directory (`root`; symlinks resolved and re-checked). `root` may
   never be a system tree. Linux samples live under `/usr/local/lib/<name>/`
   or `/opt/<name>/`; the tier-7 encryptor's root is the one generated folder
   `/srv/samba/shared_folder/Finance/2025/` (the share root itself and the
   scored `flag.txt` are outside it). Windows samples live under
   `C:\ProgramData\range-implants\<name>\`; the tier-7 fs encryptor's root is
   `C:\Shares\Finance\2025\`.
4. **Stop flag**: `/etc/range-implants/STOP` (Linux) and
   `C:\ProgramData\range-implants\STOP` (Windows). One flag per box stops
   every implant on it. `scripts/scenario-stop.sh` writes it from the
   organizer's laptop.

A sample must not catch `SystemExit`/the guard's exit, must not write its own
audit log on the box beyond what the scenario needs as evidence, and must not
run anything it receives over the network.

## Undo journal (contract for destructive manifest mode)

The guard v2 manifest mode enforces fail-closed: missing `guard.env` or any
manifest `.conf` file in `/etc/range-implants/manifest.d/` causes every
manifest action to be refused (exit 2) and no journal entry is written.

Journal format: `/var/lib/range-implants/journal` (Linux) or
`C:\ProgramData\range-implants\journal` (Windows). One line per action,
pipe-separated: `epoch|verb|arg1|arg2`. Journal entries are written **before**
the action is executed.

### Journal verbs

| Verb | arg1 | arg2 | Reversed by | Notes |
|---|---|---|---|---|
| `moved` | original path | destination | `mv -f <dst> <src>` | file moved (backup created) |
| `stopped` | unit name | — | `systemctl unmask + start` | systemd unit stopped |
| `masked` | unit name | — | `systemctl unmask` | systemd unit masked |
| `denied-ssh` | drop-in path | — | remove drop-in + reload sshd | user SSH access denied |
| `passwd` | user | base64 of old hash | `chpasswd -e` with old hash | password changed |
| `note` | free text | — | printed for organizer | informational (no auto-undo) |
| `authorized write-file` | target path | — | printed for organizer | Windows: journal only (no .rre backup) |

**Journal file permissions**:
- Linux: `/var/lib/range-implants/journal` owned by `root:range-implants` with mode `620`,
  best-effort `chattr +a` append-only attribute.
- Windows: `C:\ProgramData\range-implants\journal` is organizer-read manual-restore material.

**Permissions for CLI usage**:
- Guard CLI runs under `sudo` on Linux; this is the single privileged code path.
- Clock endpoint (`http://10.0.30.20:8899/clock/<name>`) is the guard's ONLY network connection.

**Linux/Windows divergence**:
- `write-file` on Windows is authorize-only (journal entry only, no .rre backup).
- `move-file`, `kill-proc`, `deny-ssh`, `terminate-user` are refused on Windows (not applicable).

### Restore (built separately)

**Linux restore**: `scripts/scenario-stop.sh --restore` reverses each verb (newest-first) using the methods documented in the journal verbs table above.

### CLI verbs

The guard provides a CLI for samples to request permission and journal actions.
Exit 2 means "refused" (no action taken, no journal entry). Exit 0 means
authorized and acted. Exit 1 (clock) or 2 (refused/config error).

**Linux (Python)**:

```bash
# Authorize and journal a disruptive action
sudo python3 guard.py disrupt <verb> [args...]
# Check lateral movement authorization
python3 guard.py lateral-ok <dest-ip> <user>
# Read clock value
python3 guard.py clock <name>
```

**Windows (PowerShell)**:

```powershell
# Authorize and journal
powershell -ExecutionPolicy Bypass -File Guard.ps1 disrupt <verb> [args...]
# Check lateral movement
powershell -ExecutionPolicy Bypass -File Guard.ps1 lateral-ok <dest-ip> <user>
# Read clock
powershell -ExecutionPolicy Bypass -File Guard.ps1 clock <name>
```

### Manifest verbs

The guard validates verbs against `/etc/range-implants/manifest.d/*.conf`.
Entries are `verb arg1 arg2 ...` one per line. The guard checks **exact**
matches of verb plus all arguments.

| Verb | Gating | Lifeline protection | Description |
|---|---|---|---|
| `stop-unit` | `DESTRUCTIVE=1` | ssh units refused | `systemctl stop <unit>` |
| `mask-unit` | `DESTRUCTIVE=1` | ssh units refused | `systemctl mask <unit>` |
| `move-file` | `DESTRUCTIVE=1` | — | backup + move |
| `write-file` | `DESTRUCTIVE=1` | — | backup + copy |
| `encrypt-in-place` | `DESTRUCTIVE=1` | — | log only (no auto-undo) |
| `kill-proc` | `DESTRUCTIVE=1` | — | `pkill -f <pattern>` |
| `sql-update` | `DESTRUCTIVE=1` | — | log only |
| `mongo-drop` | `DESTRUCTIVE=1` | — | log only |
| `relay-flood` | `DESTRUCTIVE=1` | — | log only |
| `passwd` | `DESTRUCTIVE=1`, `LOCKOUT=1` | root + lifeline users refused | change password |
| `deny-ssh` | `DESTRUCTIVE=1`, `LOCKOUT=1` | root + lifeline users refused | SSH deny drop-in |
| `terminate-user` | `DESTRUCTIVE=1`, `LOCKOUT=1` | root + lifeline users refused | `loginctl terminate-user` |
| `fw-block` | `DESTRUCTIVE=1`, `LOCKOUT=1` | — | firewall block (Windows) |
| `note` | no gating | — | log only |

**Lifeline users**: `ubuntu`, `ec2-user`, `admin` (configurable via
`LIFELINE_USERS` in `guard.env`). SSH units containing `ssh`, `sshd`,
`sshd.socket`, or `sshd.service` are also protected.

### Protected destinations

Lateral movement (`lateral-ok`) checks:

- Destination is in `10.0.0.0/16`.
- Destination is **not** `10.0.20.10` (scoring box) or `10.0.30.20` (Caldera) — the white net.
- Destination is in `LATERAL_ALLOW` (default: `10.0.10.0/24`).
- User is **not** `root` or a lifeline user.

### Clock endpoint

`Get http://10.0.30.20:8899/clock/<name>` with 3s timeout. Returns Unix epoch
as integer, or `9999999999` for no-trigger. Helper:

- `fired(name)`: `True` if clock is set, not `9999999999`, and `now >= value`.
- `rehit_deadline()`: `now + REHIT_MIN*60` (default 30 min).

## Caldera side

Scenario abilities and adversary profiles live in
`setups/acme/scenarios/<tier>/caldera/{abilities,adversaries}/*.yml` and are
loaded by `provision/caldera.sh` (bind-mounted into the stockpile data dir;
Caldera scans them at startup, Caldera 5.2.0 format: abilities use
`platforms:` + `technique.attack_id`, adversaries use `atomic_ordering`).
Abilities reference samples by their on-box path; they never carry payloads.
Every ability command must be a no-op on boxes where the sample is not
installed (`test -f <marker> && ...`), so a profile that runs across the
whole agent group never errors on the wrong box.

## Deployed copies (Linux)

The paths above (`/etc/range-implants/...`, `guard.py`, `guard.env`) are the names in this readable source and in the tests. On a box the guard
and its files get per-box names from `sim/implant_names.py`, and `scripts/stage-implant.py` strips docstrings, comments and giveaway strings from
the deployed copies; see docs/organizers/implant-names.md. The Windows guard and scenario scripts are staged the same way (`stage-implant.py guard-ps1` / `ps`).
