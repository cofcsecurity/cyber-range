# Kali boxes for Red

`KALI_COUNT` (default 1) is how many Kali Linux boxes the range builds for Red. 1 is the single box old ranges have and changes nothing; 0 builds none (`ENABLE_KALI=0` also means 0). `KALI_TYPE` (default `t2.micro`) is the instance size of every Kali box; pick `t3.small`, `t3.medium` or `t3.large` for heavy cracking. Both are in the selector (Red section) and in presets as ordinary settings.

## Boxes and addresses

The boxes are `kali`, `kali2`, `kali3` ... at `10.0.30.10`, `.11`, `.12` ... in the red subnet (Caldera stays at `10.0.30.20`, so Kali may use `.10` to `.19`). Box 1 is the old `kalione` in Terraform state (`moved.tf` keeps an existing range as it is). All boxes share the one security group and network ACL; nothing new opens. `scripts/range-ssh.sh kali2` reaches box 2 with the range key.

## The cap

`MAX_KALI` in `kali-max.env` (default 6) is an intentional safety net, like `MAX_BLUE_TEAMS`: Terraform refuses more at plan time (`kali_count` precondition), the selector refuses it, and `scripts/range-cost.sh` prints a note. **Raising the Kali cap:** change the number in `kali-max.env`. It may not pass `KALI_ADDRESS_CEILING` (10): past that the boxes would run into Caldera at `10.0.30.20`, so going higher means moving Caldera first. Each extra box adds its own vCPU to the account's On-Demand Standard vCPU quota (a `t2.micro` is 1 vCPU, a `t3.large` is 2) and hourly cost, so check the quota before a large count.

## Red logins

Every box gets one login, `red<N>` (`red1` on `kali`, `red2` on `kali2` ...), with its own random password made at build time by `provision/kali-red.sh`. No login or password works on more than one box. The image's own `kali` account stops accepting passwords (the key login used to build the range is untouched), and password login is allowed for that one login only. The passwords are kept in `.range-kali/` (git-ignored, one file per box) and the Red list is `handout/red-credentials.txt`: one `login password` line each, in no box order and with no box named, to give Red as one list. A re-run keeps each box's password so nobody is locked out.

## Red's VPN

Red people reach the Kali boxes through the Red VPN role (the `10.200.0.64/26` pool, 60 configs). `VPN_RED_CLIENTS` is how many Red configs are built: empty means 3, or one per Kali box when there are more. Red people who arrive late get a config from `scripts/range-vpn-add.sh --role red --count N` (see [vpn.md](vpn.md)): it takes the free addresses of that same pool, named `red-late1`, `red-late2` ..., with the same routes and resolver as the Red configs built with the range, so it reaches the Kali boxes and nothing more. If fewer than N addresses are free it says how many are and adds nothing. Red's jump box login (`redplayer`) may open connections to every Kali box.

## Red's guard and the views

Red's containment guard (`sim/guard.py`) treats `10.0.0.0/16` as the range, which holds every Kali address; it stays deny-by-default and refuses anything outside the range. The spectator map, the collector and the coach view list one tile per Kali box (rows come from `setups/<setup>/overview-boxes.tsv`, expanded by `scoring/deploy.sh`); Red presence on each box is counted from the jump box's open SSH connections to that box's own address, because Kali has no SSM agent by design.

## Cost

Each box adds its instance and a 30 GB volume per hour: about $0.012 an hour for `t2.micro` and about $0.09 for `t3.large`. `scripts/range-cost.sh` counts every box.

## What it looks like

Dummy data, no range: the spectator map with 1, 4 and 6 Kali boxes (a red player shows on the Blue box they are in, with the Kali they came from), and the builder's settings and cost line with 1 and 6.

![Spectator overview, 1 Kali box](screenshots/red-size-spectator-1-kali.png)
![Spectator overview, 4 Kali boxes](screenshots/red-size-spectator-4-kali.png)
![Spectator overview, 6 Kali boxes](screenshots/red-size-spectator-6-kali.png)
![The builder with 1 Kali box](screenshots/red-size-builder-1-kali.png)
![The builder with 6 Kali boxes](screenshots/red-size-builder-6-kali.png)

## Not verified live

Everything above is tested offline only (Terraform plan counts and names, scripts, tests). Not yet run on a real range: the Kali image taking the `red<N>` login and the sshd block, password login from a real Red client, the Red VPN pool at more than 3 configs, the jump box permit list for box 2 and up, and the per-box tiles and presence on the spectator view (see the live check menu in [scale-plan.md](scale-plan.md)).
