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
| A full event (tier-5 web bugs, VPN, Caldera attacking after a grace period) | `scripts/range-up.sh --preset event` |
| Quick practice, SSH only, nothing planted, cheapest | `scripts/range-up.sh --preset quick-practice` |
| Cheapest useful range: web bugs only, no Windows, scoring, Kali, Caldera or VPN | `scripts/range-up.sh --preset budget-practice` |
| Just you, exploring: tiers 5, 6 and 7 planted, nothing fires by itself, you fire each hit by hand | `scripts/range-up.sh --preset solo-explore`, then `scripts/range-smoke.sh` |
| Everything on, nothing planted | `scripts/range-up.sh --preset full-training` |
| Choose each setting yourself | `scripts/range-up.sh --pick` |
| The same as last time | `scripts/range-up.sh --last` |

Scenarios, from easiest to hardest: `baseline` (nothing planted), `tier-1`,
`tier-3`, `tier-5`. What each plants: [organizers/web-vulns.md](organizers/web-vulns.md).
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
Spectator overview:     https://<IP>:8090
```

The summary is also on your clipboard. Logs are in
`~/Library/Logs/cyber-range/`.

To see how far along a build is, run `scripts/range-status.sh` (add `--watch` to follow
it). It reads the log, so it works whether you started the build from a terminal, the
browser page or a Shortcut. If the build ended with an error it says so and shows the
Terraform message.

## 3. Check it before players arrive

1. Open the scoreboard URL from the summary (accept the self-signed
   certificate warning). Log in with a line from
   `scripts/range-ssh.sh scoring sudo cat /opt/scoring/credentials.txt`.
2. Wait for two scoring rounds. **Every service should be green.** Windows
   checks can take 15 minutes to turn green.
3. Open the spectator view (`https://<scoring IP>:8090`). The header should say
   `5:00 behind` and, after five minutes, show every box with its services ticked.
4. If you turned Caldera on: `scripts/caldera-attack.sh list` should show three
   agents.
5. **Competition mode** (a stacked, destructive build, e.g. `--preset
   competition-day`): run `scripts/event-verify.sh` — it runs every selected
   scenario's verify, then the stack checks (duplicate Caldera ids, Windows
   user-data size, triggers disarmed). All green and no FAIL before players
   arrive. See `docs/organizers/competition-mode-plan.md`.

## 4. Hand it to the players

```bash
scripts/range-discord.sh
```

It prints the announcement (also on your clipboard) and writes
`acmee-credentials.txt` and `blue-bastion-credentials.txt` (the jump box: one login and password per Blue player). Post the message in Discord and attach the files below; `blue-bastion-credentials.txt` is not one of them: send each player only their own line, by direct message with their VPN config. Attach:

- `acmee-credentials.txt`
- `docs/acmee-brief.md`
- `docs/acmee-staff.md`

The message already tells players where the scoreboard, the help desk and the
spectator view are, and how to install the VPN. If the VPN is on, send each player
their own file from `vpn-configs/` in a direct message (and each Blue player their own line of `blue-bastion-credentials.txt`: `blueN` matches `blueN.conf`): `blueN.conf` for Blue, `redN.conf`
for Red, `goldN.conf` for Gold. Never give the same file to two people. Player setup for
every system: [vpn.md](vpn.md).

Share the spectator view (`https://<scoring IP>:8090`) with anyone watching: a screen at
the venue, friends and family. It needs no login and runs five minutes behind the range.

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

## Cost

- `scripts/range-cost.sh` prices the saved selection: every box that would be built, its hourly
  price and a total for the build plus the practice. The selector shows the same estimate in one line.
- Boxes you do not need are not built: **Kali**, **Scoring and help desk**, **Windows boxes** and
  **Caldera** are options (`docs/options.md`). Windows is the biggest saving; scenarios with Windows
  plants switch it back on, and hits keep the Caldera box (it hosts the clock).
- `scripts/range-pause.sh stop` / `start` stops the instances overnight (about a fifth of the running
  price) and starts them again with the same addresses.
- `scripts/event-start.sh --end` stops red; it also runs by itself at the end of the practice length.
  Nothing destroys the range for you: `scripts/range-down.sh` does, and `scripts/check-leaks.sh` confirms.
- Provisioning configures the boxes in stages, several at once (`PROVISION_JOBS`, default 5).
