# VPN for teammates

The VPN is optional. If the range was built without it, there are no client
configs; use `scripts/range-ssh.sh <box>` (SSH through the bastion, with `-L`
port forwards) instead.

## Connect

1. Get your config file, `clientN.conf`, from whoever built the range (one per
   person, 10 by default).
2. In the WireGuard app (macOS, Windows, Linux, iOS): **Import tunnel(s) from
   file**, pick the file, then **Activate**.
3. The tunnel shows a handshake within a few seconds.

## Once connected

The tunnel carries the range VPC (`10.0.0.0/16`) and nothing else. DNS is
`10.0.10.5`, so names under `range.internal` work: `http://web.range.internal`,
`http://mail.range.internal/roundcube/`, `nmap web.range.internal`.

Short names (`web`, `mail`) resolve only when you ask the range DNS directly,
for example `dig @10.0.10.5 web`.

## Number of configs

`NUM_CLIENTS` (default 10, set in the environment or `scripts/range.env`)
decides how many configs a build makes. Every build makes new keys, so fetch the
configs again after a rebuild.

## Troubleshooting

- No handshake: check the file arrived whole, and that the range is up.
- Handshake but no traffic: `ping 10.0.10.5`, then
  `dig @10.0.10.5 web.range.internal`.
