# Running the range, step by step

Follow these steps in order. Each one says what you should see. If you don't see
it, check [If something goes wrong](#if-something-goes-wrong) at the bottom.

A build costs money while it runs. Always finish with step 7.

## 0. One-time setup on your laptop

You need macOS or Linux with these installed: `terraform`, `aws` (AWS CLI v2),
`ssh`, `git`, `python3`.

1. Get the range SSH key from an organizer and save it as
   `~/Documents/range.pem`, then run:
   ```bash
   chmod 600 ~/Documents/range.pem
   ```
2. Set up an AWS profile for the range account (an organizer gives you the
   keys):
   ```bash
   aws configure --profile cyber-range
   ```
3. Tell the scripts which profile to use. Create `scripts/range.env` (it is never
   committed) with this one line:
   ```bash
   export AWS_PROFILE=cyber-range
   ```
4. Check it works. This must print `126301120351`:
   ```bash
   AWS_PROFILE=cyber-range aws sts get-caller-identity --query Account --output text
   ```

## 1. Pick what to build

| You want | Run |
|---|---|
| A full event (tier-3 web bugs, VPN, Caldera attacking after 15 minutes) | `scripts/range-up.sh --preset event` |
| Quick practice, SSH only, nothing planted, cheapest | `scripts/range-up.sh --preset quick-practice` |
| Everything on, nothing planted | `scripts/range-up.sh --preset full-training` |
| Choose each setting yourself | `scripts/range-up.sh --pick` |
| The same as last time | `scripts/range-up.sh --last` |

Scenarios, from easiest to hardest: `baseline` (nothing planted), `tier-1`,
`tier-2`, `tier-3`. What each plants: [organizers/web-vulns.md](organizers/web-vulns.md).
To change the grace period (minutes before Caldera starts attacking), add
`--grace 30`.

## 2. Build it

Run the command from step 1 from the repo folder. It takes **about 30 minutes**.
Leave it running; it prints progress, and the Windows boxes keep setting
themselves up for another 10 to 15 minutes after it finishes.

You should see, at the end:

```
=============== Range is up ===============
Jumpbox (SSH, ubuntu):  <IP>
Scoreboard:             https://<IP>
```

The summary is also on your clipboard. Logs are in
`~/Library/Logs/cyber-range/`.

## 3. Check it before players arrive

1. Open the scoreboard URL from the summary (accept the self-signed
   certificate warning). Log in with a line from
   `scripts/range-ssh.sh scoring sudo cat /opt/scoring/credentials.txt`.
2. Wait for two scoring rounds. **Every service should be green.** Windows
   checks can take 15 minutes to turn green.
3. If you turned Caldera on: `scripts/caldera-attack.sh list` should show three
   agents.
4. **Competition mode** (a stacked, destructive build, e.g. `--preset
   competition-day`): run `scripts/event-verify.sh` — it runs every selected
   scenario's verify, then the stack checks (duplicate Caldera ids, Windows
   user-data size, triggers disarmed). All green and no FAIL before players
   arrive. See `docs/organizers/competition-mode-plan.md`.

## 4. Hand it to the players

```bash
scripts/range-discord.sh
```

It prints the announcement (also on your clipboard) and writes
`player-credentials.txt`. Post the message in Discord and attach three files:

- `player-credentials.txt`
- `docs/acmee-brief.md`
- `docs/acmee-staff.md`

If the VPN is on, give each teammate one file from `vpn-configs/` (client1.conf,
client2.conf, ...). Never give the same file to two people.

**Competition mode:** set T0 at the moment of handover with
`scripts/event-start.sh`. Timed plants stay disarmed until then, so the build
time and the handover time don't matter; it arms the trigger clock and re-bases
the inject release times on T0. `scripts/event-start.sh --show` prints the
schedule as wall-clock times.

## 5. During the event

| Task | Command or place |
|---|---|
| Injects (post, grade) | the scoreboard, Injects tab (white team login) |
| Password-change tickets | applied automatically; Gold can watch at the help desk (`scripts/range-ssh.sh scoring -L 8080:localhost:8080`, then <http://localhost:8080>) |
| Caldera status | `scripts/caldera-attack.sh status` |
| Run an attack now | `scripts/caldera-attack.sh run Discovery` |
| Pause or resume attacks | `scripts/caldera-attack.sh pause` / `resume` |
| Stop all planted implants (kill switch) | `scripts/scenario-stop.sh` / `--resume` |
| Reverse a box's destructive actions | `scripts/scenario-stop.sh --restore <box>` |
| Fire or disarm one trigger | `scripts/event-start.sh --fire <name>` / `--disarm <name>` |
| Shell on any box | `scripts/range-ssh.sh web` (no box name lists them) |

Answer keys for graders: [organizers/answer-keys.md](organizers/answer-keys.md)
and [organizers/web-vulns.md](organizers/web-vulns.md).

## 6. Save the results

Nothing to do: step 7 exports the scoreboard and every inject submission to
`~/cyber-range/injects-exports/<date>/` before it destroys anything.

## 7. Tear it down (always)

```bash
scripts/range-down.sh
```

About 10 minutes. It must end with:

```
No leaks found.
```

If it says anything else, run `scripts/check-leaks.sh` and tell an organizer.
A range left running costs money every hour.

## If something goes wrong

| Problem | Fix |
|---|---|
| `Set AWS_PROFILE` or wrong account | redo step 0, parts 3 and 4 |
| `SSH key not found` | the key must be at `~/Documents/range.pem` with `chmod 600` |
| A Linux service is red on the scoreboard | `scripts/provision-range.sh <box>` (for example `web`), then wait one round. It rebuilds that box's services with the scenario you built |
| Windows checks still red after 20 minutes | `scripts/range-up.sh --last` again; if still red, rebuild |
| The build stopped halfway | run the same command again; every step is safe to repeat |
| Anything else | tear it down (step 7) and build again; it is cheaper than debugging a live range |
