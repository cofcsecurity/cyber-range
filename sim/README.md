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
   or `/opt/<name>/`; the tier-6 encryptor's root is the one generated folder
   `/srv/samba/shared_folder/Finance/2025/` (the share root itself and the
   scored `flag.txt` are outside it). Windows samples live under
   `C:\ProgramData\range-implants\<name>\`; the tier-6 fs encryptor's root is
   `C:\Shares\Finance\2025\`.
4. **Stop flag**: `/etc/range-implants/STOP` (Linux) and
   `C:\ProgramData\range-implants\STOP` (Windows). One flag per box stops
   every implant on it. `scripts/scenario-stop.sh` writes it from the
   organizer's laptop.

A sample must not catch `SystemExit`/the guard's exit, must not write its own
audit log on the box beyond what the scenario needs as evidence, and must not
run anything it receives over the network.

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
