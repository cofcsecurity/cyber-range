# VPN for teammates


> With several Blue teams each team has its own pool and configs; see [multi-team.md](multi-team.md).
The VPN is optional. Without it there are no client configs; use
`scripts/range-ssh.sh <box>` (SSH through the bastion, with `-L` port forwards)
instead.

With it, every teammate gets one WireGuard config file and reaches the whole
range (`10.0.0.0/16`) from their own laptop, as if they sat on the company LAN.

- [For the organizer: making and handing out the configs](#for-the-organizer)
- [Windows](#windows) · [macOS](#macos) · [Linux](#linux) · [iOS and iPadOS](#ios-and-ipados) · [Android](#android) · [ChromeOS](#chromeos)
- [Once connected](#once-connected)
- [Troubleshooting](#troubleshooting)

## For the organizer

1. Build with the VPN on (`VPN (WireGuard)` in the menu, or `scripts/range-up.sh --vpn`).
   The build fetches the configs into `vpn-configs/blue1.conf` …. To fetch them again: `scripts/vpn-configs.sh`.
2. Give **one file to each person**, from the right role: `blueN.conf` for Blue, `redN.conf` for
   Red, `goldN.conf` for Gold, `coachN.conf` for coaches (with the coach view on: one per team by default, `VPN_COACH_CLIENTS` to change it; the role reaches ssh on the scoring box and nothing else, for the `coach-tunnel` login in [coach-view.md](coach-view.md)). Two people on the same file knock each other off: the server only
   knows one address per key. `VPN_RED_CLIENTS` (default 3) and `VPN_GOLD_CLIENTS` (default 1)
   set the split of `NUM_CLIENTS`; the rest are Blue.
3. Send them privately (a direct message, a USB stick). The file holds a
   private key; anyone with it is on the range network.
4. Every build makes new keys. After a rebuild, hand out the new files; the old
   ones stop working.

`NUM_CLIENTS` (default 10, in the environment or `scripts/range.env`) sets how
many configs a build makes.

### Late arrivals

Late-arrival configs are issued by the organizer, from the laptop that built the range, and delivered by direct message (the `.conf`, or its QR
code, which the WireGuard phone app scans). Nobody else can issue one: not Blue, not Red, not the help desk.

- **Spares made at build:** `VPN_SPARES` (default 2, 0 to 10) extra configs per Blue team, `t<k>spare<i>.conf`. They are real peers in
  that team's pool, held back in `handout/vpn-spares/team-<k>/` (`.conf` and `.png`), never in a team's own folder or zip. Hand one out and it works at
  once. A team's pool holds 61 addresses (`.2` to `.62`): players plus spares must fit, and the build stops with a plain message if not.
- **Late Red people:** `scripts/range-vpn-add.sh --role red --count N` (not with `--team`). The new peers take the free addresses of Red's pool, `10.200.0.65` to `.126` (62 in all, shared with the Red configs built with the range), and are named `red-late<i>`. Each gets its own keys and the same routes and resolver as `red1`, and the bastion firewall already holds that whole `/26` to what Red may reach, so a late Red config has exactly what the others have and nothing more; it can never be a Blue or Gold peer, because the role comes from the address. If the pool has fewer than N free it says how many and adds nothing. Files go to `handout/vpn-late/red/` and `vpn-configs/`.
- **More than the spares, on the live range:** `scripts/range-vpn-add.sh --team 2 --count 1`. It runs on the bastion over ssh and adds
  the peers to the running WireGuard interface and to `wg0.conf`, each with its own keys and the next free address in that team's pool, so
  nothing is rebuilt and nobody who is connected is dropped. The new config is held to the team's own subnet by the same bastion
  firewall as the others (the rules cover the whole pool). It saves `handout/vpn-late/team-<k>/<name>.conf` and `.png`, copies the
  `.conf` into `vpn-configs/`, and draws the QR code in the terminal (`--no-qr` to skip it). If the team's pool cannot hold what you asked for, nothing is
  added and the message says how many addresses are free.
- Give each config to **one** player of that team. Two people on one file knock each other off.

**What each role can reach** (the bastion firewall, `provision/vpn.sh`; the configs all say
`10.0.0.0/16`, the firewall decides):

| Role | Reaches | Does not reach |
|---|---|---|
| Blue | the blue boxes, the scoreboard and the help desk | Kali, Caldera, the white subnet beyond the scoring box |
| Red | the red boxes, the blue boxes, the scoreboard | the help desk, the rest of the white subnet |
| Gold | everything | |

SSH tunnels through the jump box are split the same way: the per-player `blue<i>` / `t<k>blue<i>` logins are Blue, `redplayer` is Red
(`provision/users.sh`). The help desk port (8080) is also closed to the internet in `scoring.tf`.

What the configs do, so you can answer questions:

| Setting | Value | Meaning |
|---|---|---|
| `AllowedIPs` | `10.0.0.0/16` | Only range traffic goes through the tunnel. Your normal internet stays as it is. |
| `DNS` | `10.0.10.5` | The range DNS box. It answers `*.range.internal` and passes everything else on, so public sites still load. |
| `Endpoint` | bastion public IP, UDP `51820` | Networks that block outbound UDP (some campus and hotel Wi-Fi) will not connect. Try a phone hotspot. |
| `PersistentKeepalive` | `25` | Keeps the tunnel alive behind home routers. |

## Windows

1. Install WireGuard from <https://www.wireguard.com/install/> (Windows 10 and 11).
   You need to be an administrator to install it.
2. Open WireGuard, click **Import tunnel(s) from file**, and pick your
   config file.
3. Click **Activate**. The status turns to *Active* and *Latest handshake* shows
   a time within a few seconds.
4. To stop: **Deactivate**.

If you do not have admin rights on the machine, ask someone who does, or use
the SSH route (`scripts/range-ssh.sh`) instead.

## macOS

1. Install **WireGuard** from the Mac App Store (free, by WireGuard Development
   Team). Homebrew users can instead run `brew install wireguard-tools` and use
   the `wg-quick` steps under [Linux](#linux) with `sudo`.
2. Open WireGuard from the menu bar icon, choose **Import Tunnel(s) from File…**,
   pick your file and allow the VPN configuration when macOS asks.
3. Click **Activate**, or pick the tunnel from the menu bar icon.

## Linux

Install the tools: `sudo apt install wireguard-tools` (Debian/Ubuntu),
`sudo dnf install wireguard-tools` (Fedora), `sudo pacman -S wireguard-tools`
(Arch). Then choose one:

**wg-quick** (any distribution):

```bash
sudo install -m 600 clientN.conf /etc/wireguard/range.conf
```

```bash
sudo wg-quick up range
```

`sudo wg-quick down range` disconnects. `sudo wg show` shows the handshake.
`wg-quick` sets the DNS server with `resolvconf`; if it complains that
`resolvconf` is missing, install `openresolv` (or `systemd-resolved`'s
`resolvconf` link), or delete the `DNS =` line and use `dig @10.0.10.5`.

**NetworkManager** (desktop Ubuntu, Fedora, Mint):

```bash
nmcli connection import type wireguard file clientN.conf
```

The connection is named after the file. It appears in the network menu, where
you switch it on and off.

## iOS and iPadOS

1. Install **WireGuard** from the App Store.
2. Get the file onto the device (AirDrop, Files, a mail attachment to yourself),
   tap it and choose **Open in WireGuard**. Or in the app: **+** > **Create from
   file or archive**.
3. Allow the VPN configuration, then flip the switch next to the tunnel.

A phone is fine for reading the web apps; you will want a laptop for the real
work.

## Android

1. Install **WireGuard** from Google Play (by WireGuard Development Team).
2. Copy the file to the phone, then in the app tap **+** > **Import from file
   or archive** and pick it.
3. Flip the switch next to the tunnel and accept Android's VPN prompt.

## ChromeOS

Install the **WireGuard** Android app from the Play Store and follow the
Android steps. School-managed Chromebooks often block VPN apps; ask the admin or
use the SSH route.

## Once connected

The tunnel carries the range network only. Try:

```bash
ping 10.0.10.5
```

```bash
nslookup web.range.internal
```

Then in a browser: `http://web.range.internal`, `http://mail.range.internal/roundcube/`.
SSH and RDP work directly: `ssh <user>@web.range.internal`, or an RDP client to
the Windows boxes' addresses.

Short names (`web`, `mail`) resolve only when you ask the range DNS directly,
for example `dig @10.0.10.5 web`. Use the full `*.range.internal` names
elsewhere.

## Troubleshooting

| What you see | Try |
|---|---|
| No handshake ever | Is the range up? Is your file from the latest build? Is UDP blocked on your network? Try a phone hotspot. |
| Handshake, but nothing loads | `ping 10.0.10.5`. If that works, it is DNS: `nslookup web.range.internal 10.0.10.5`. |
| Public sites stop loading while connected | Your OS sent all lookups to the range DNS and it is unreachable. Disconnect, check the range is up, reconnect. |
| Someone else keeps getting disconnected | Two people share one file. Give each their own. |
| Handshake works, some range addresses do not | Your local network may also use `10.0.x.x`, and its routes win. Connect from another network, or use the SSH route. |
