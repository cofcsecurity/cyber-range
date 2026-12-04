# Security Onion (on-prem) integration plan

Security Onion (SO) runs on **our own hardware**, and at competition time it is
**provided to us**. The range does not build or configure SO. Our job is the
**clients**: get the range's boxes reachable from the grid and shipping logs
to it. Everything here is off until you turn it on.

## Moving parts

```
 on-prem LAN                          AWS VPC 10.0.0.0/16
 ┌──────────────────┐  IPsec S2S VPN  ┌─ blue 10.0.10.0/24: dns web mysql samba mail mongo (+4 Windows)
 │ Security Onion   │◄───────────────►│─ red  10.0.30.0/24: Kali, Caldera (its attacks are what SO should catch)
 │ manager/sensors  │  (onprem.tf)    └─ bastion 10.0.0.0/24
 └──────────────────┘
        ▲ 443 SOC / downloads · 8220 Fleet enroll · 5055 Logstash (agents) · 514 syslog (optional)
```

Traffic is routed (no NAT) across the VPN, so SO sees the real range source
addresses (`10.0.10.10` etc.), which keeps alerts readable.

## 1. Connectivity (do this before the competition)

1. Pick the on-prem subnet that holds SO (must not overlap `10.0.0.0/16` or the
   WireGuard pool `10.200.0.0/24`).
2. In an untracked `terraform.tfvars`:
   ```
   onprem_public_ip = "<public IP of your on-prem IPsec device>"
   onprem_cidrs     = ["<SO subnet, e.g. 192.168.50.0/24>"]
   ```
   `terraform apply` (or `scripts/range-up.sh`) creates the AWS VPN gateway,
   customer gateway, static-route VPN connection and route propagation into the
   bastion, blue and red route tables. Cost is roughly $0.05/hour plus data.
3. Download the device config for your router/firewall from the VPC console
   (Site-to-Site VPN > the connection in output `onprem_vpn_connection_id` >
   Download configuration), and apply it on-prem. Bring a tunnel up; the second
   tunnel is the redundant one.
4. On the SO grid, allow the range (SO 2.4: run on the manager; verify the
   host-group names against the version you are given):
   ```
   sudo so-firewall includehost elastic_agent_endpoint 10.0.0.0/16
   sudo so-firewall includehost syslog 10.0.0.0/16      # only for SO_MODE=syslog
   sudo so-firewall apply
   ```
5. Verify: `SO_MANAGER_IP=<manager ip> scripts/check-so.sh`.

No AWS hardware VPN device on-prem? Alternative: a WireGuard site-to-site
between the bastion and an on-prem Linux box (add the on-prem CIDR to its
`AllowedIPs`, add a route for it in the VPC route tables pointing at the
bastion, and disable the bastion's source/dest check). That is a manual path;
`onprem.tf` is the supported one.

## 2. Clients (what the range sets up for you)

In `scripts/range.env` (untracked) or `provision/range.env`:

```
SO_MANAGER_IP=192.168.50.10
SO_MODE=agent            # or syslog
SO_AGENT_URL=https://192.168.50.10/<installer path shown in SOC > Downloads>
```

`scripts/range-up.sh` then runs `provision/so-client.sh` on the six blue Linux
boxes (dns, mysql, web, mail, samba, mongo). To (re)run by hand, any time:
`scripts/provision-range.sh so` (all six) or `scripts/provision-range.sh so-web`.

| Mode | What it does | When to use |
|---|---|---|
| `agent` | Runs the Elastic Agent installer from the SO grid, which enrolls the host in SO's Fleet (8220) and ships to Logstash (5055). | Preferred: this is SO's native endpoint path, gives host logs and Elastic detections. |
| `syslog` | rsyslog forwards all logs (TCP, disk-queued so a link drop loses nothing) to the manager's syslog port. | Fallback, or if we only get syslog rights on the grid. |

Both are idempotent, skipped when `SO_MANAGER_IP` is empty, and only warn (do
not fail the build) if the grid is unreachable at provisioning time.

Tested: `syslog` mode, end to end, against a stand-in listener (all six boxes
deliver). Not yet run against a real grid: `agent` mode, `onprem.tf`, and the
firewall host-group names, which depend on the SO version we are given.

### Windows boxes (ad .60, fs .50, ws1 .15, ws2 .25)
Not automated. Over RDP with each box's local Administrator (organizer
accounts, `setups/acme/users.csv`), install the Elastic Agent from
SOC > Downloads, plus Sysmon. Without it SO sees the Windows boxes only through
their network traffic (once step 3 below exists).

## 3. Network sensing (not built)

Host logs do not need it. For SO's Suricata/Zeek on range traffic, AWS VPC
Traffic Mirroring can copy packets from Nitro instances (the t3 boxes qualify;
the t2 Kali and bastion do not). Mirror targets must live in the VPC, so it
needs a small relay instance that decapsulates VXLAN (UDP 4789) and forwards
the frames to the on-prem sensor's monitor interface over a tunnel. Decide at
rehearsal if the competition needs it; it adds a box, cost and MTU tuning.

## 4. Things that bite

- **Time**: SO correlates by timestamp. All boxes should be on NTP; check
  `timedatectl` on the clients and the grid before the event.
- **MTU**: IPsec lowers the path MTU (~1400). If agents enroll but never ship,
  suspect fragmentation.
- **Name resolution**: use the manager's IP for `SO_MANAGER_IP`. Fleet-enrolled
  agents use the hostname SO was configured with, so either that name resolves
  from the range (add it to `provision/dns.sh`) or reconfigure the grid's Fleet
  URL to the IP.
- **Caldera noise**: scheduled attacks (every 20 min) will light up SO. Good for
  a dry run; pause with `scripts/caldera-attack.sh pause` while you validate the
  pipeline, so you can tell test logs from attack logs.

## 5. Plan

| When | Step |
|---|---|
| Now | Merge this branch. Agree the on-prem subnet and the public IP of the IPsec device. |
| Before the event | Apply with `onprem_*` set, bring the tunnel up, ping across, run `check-so.sh` against any spare SO/Linux box on that subnet as a stand-in. Rehearse a build with `SO_MODE=syslog` against that stand-in to prove the client path. |
| Event day, grid handed over | Allow `10.0.0.0/16` on the grid (step 1.4). Put `SO_MANAGER_IP`/`SO_MODE`/`SO_AGENT_URL` in `scripts/range.env`, run `scripts/provision-range.sh so`. Confirm in SOC (Hunt/Dashboards) that each host appears, then `scripts/check-so.sh`. Install the Windows agents by RDP. |
| After | `scripts/range-down.sh` removes the VPN gateway with everything else. |
