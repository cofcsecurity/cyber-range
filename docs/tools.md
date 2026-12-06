# Tools on the range

Half the point of this range is learning the tools that security teams actually
use. Every tool below is industry-standard; this page says what each one is, how
professionals use it, how the range uses it, and where to read more. Config
lives in the files named in each section.

Who uses what:

| Side | Tools |
|---|---|
| Builders (us) | Terraform, AWS, Docker |
| Red (attack) | Caldera, sandcat, Kali (nmap, John, smbclient, Impacket) |
| Blue (defend) | the services, Security Onion, the same recon tools for auditing |
| Gold/White (run it) | ScoringEngine, injects portal, the help desk |
| Access | WireGuard, SSH through the bastion |

---

## MITRE Caldera (automated red team)

Config: `caldera.tf`, `provision/caldera.sh`, `provision/caldera-attack.py`,
`scripts/caldera-attack.sh`. Server at `10.0.30.20:8888`.

### What it is

Caldera is MITRE's open-source adversary-emulation platform. It automates the
actions a real intruder takes after they are on a network, and every action is
mapped to a technique in [MITRE ATT&CK](https://attack.mitre.org/), the industry
catalogue of real-world attacker behaviour. Instead of a person typing commands,
Caldera runs a chosen set of techniques on a schedule, the same way every time.

Five concepts:

- **Agent**: a small program (the implant) running on a target host that asks
  the server for work and runs it. Caldera's agent is called **sandcat**. On the
  range, agents run on web, mail and mongo as an unprivileged user.
- **Ability**: one atomic action tied to an ATT&CK technique, for example "list
  the local users" or "find and stage office files". An ability is just a YAML
  file with a command line per platform.
- **Adversary profile**: an ordered list of abilities: the attack chain. Caldera
  ships profiles like *Discovery*, *Collection* and *Thief*; you can write your
  own (see [scenario-plans.md](organizers/scenario-plans.md)).
- **Operation**: one run of a profile against a group of agents, using a
  **planner** that decides the order (the default `atomic` planner runs the
  profile's abilities in order). An operation is what produces the activity Blue
  sees.
- **Fact / fact source**: data an operation collects (a username, a file path)
  that later abilities can use as input. This is how a chain carries what it
  finds from one step to the next.

### How industry uses it

Blue teams and detection engineers use Caldera to answer "would we catch this?".
They run a known ATT&CK technique on purpose, then check whether their logging
and alerts fired. It gives repeatable, labelled attacker activity, which is far
better for tuning detection than waiting for a real incident or paying for a
manual red-team engagement every time. Purple-team exercises (red and blue
working together) run on exactly this loop.

### How the range uses it

A systemd timer on the Caldera box runs `caldera-attack.py --next`, which starts
the next adversary profile in a rotation. The agents carry out the operation, and
the activity shows up for Blue in process lists, logs and Security Onion.
`scripts/caldera-attack.sh` lets you drive it by hand:

```
scripts/caldera-attack.sh creds     # UI logins and the API key
scripts/caldera-attack.sh list      # profiles, agents, recent operations
scripts/caldera-attack.sh run Discovery   # launch one now
scripts/caldera-attack.sh status    # timer state
```

### Scheduling it like a competition

The schedule is tuned per event in
`provision/range.env`:

- `CALDERA_ADVERSARIES`: the profiles to rotate through, in order, for example
  `Discovery,Collection,Thief`. Put your scenario's profiles here to run them in
  the order you want.
- `CALDERA_ATTACK_DELAY_MIN`: minutes before the first operation (the **grace
  period**, also set with `--grace N` at build time). Give Blue time to orient
  before the noise starts.
- `CALDERA_ATTACK_INTERVAL_MIN`: minutes between operations (`0` disables the
  timer so you can drive everything by hand).

So a competition day can run: nothing for the first 10 minutes, then Discovery
(quiet recon), then heavier profiles later in the day. The scheduler refuses to
start a new operation while one is still running, and skips when no agent is
alive, so operations never pile up.

### Assume breach: what Caldera does and does not do

**Caldera is "assume breach".** It
starts from an agent that is already on the box. It does the *after* of an
intrusion very well (recon, collection, credential access, lateral
movement with credentials it finds, exfiltration, impact), and it does it on a
schedule, labelled to ATT&CK, the same every time. That is genuine, automated red
activity for Blue to detect and respond to.

What it does **not** do on its own is gain the initial foothold: find a web bug
and pop a shell from nothing. On the range the foothold is given: the agent is
planted at build time (or, in a scenario, dropped by a planted vuln such as the
phishing payload in tier-8). So in practice:

- **Recon → act:** yes, automatically and on schedule, from the planted agent.
- **Gain the foothold first:** no, not by itself. A scenario can hand it one (a
  phishing payload that launches a Windows agent, a web shell), but Caldera is
  not breaking in through a vuln it discovered.

So Caldera is your **consistent, automated red baseline**: the same attacker
activity every run, so the exercise is fair and repeatable, and so Blue always
has something to find even with no human red team. It is **not** a substitute for
a creative human red team that finds novel holes. The strongest events use both:
Caldera for the steady, labelled campaign, and people on Kali for the parts that
need a human. The scenario plans are built around that split.

Learn more: <https://caldera.mitre.org/> and <https://github.com/mitre/caldera>.
ATT&CK: <https://attack.mitre.org/>.

---

## sandcat (the Caldera agent)

sandcat is Caldera's default agent: the implant that runs on a target and
beacons back for work. On the range, `provision/caldera-agent.sh` installs it on
web, mail and mongo under an ordinary service name, pointed only at
`10.0.30.20:8888`. It is a good, realistic thing for Blue to hunt: an
unexpected process making regular outbound connections to one host. Finding it is the same skill as finding real
beaconing malware.

---

## Security Onion (blue team monitoring / SOC)

Config: `provision/so-client.sh`, `onprem.tf`, `docs/security-onion.md`.

### What it is

Security Onion is a free Linux distribution for security monitoring: it bundles
an intrusion-detection system (Suricata, Zeek), full log search (the Elastic
stack), and a SOC web interface, in one place. It is widely used by real SOCs and
in training because it packages the whole detection pipeline.

### How industry uses it

Analysts live in the Security Onion SOC: alerts come in, they pivot from an alert
to the logs and packets behind it, decide whether it is real, and respond. It is
the "blue" counterpart to Caldera's "red": you generate known attacker activity
with one and confirm you can see it with the other.

### How the range uses it

Security Onion itself runs on our own hardware and is provided at event time; the
range sets up the **clients** on the blue Linux boxes. Two modes:

- `syslog` (tested): rsyslog forwards every box's logs to the manager over TCP,
  queued so a dropped link loses nothing. Needs no installer.
- `agent`: installs Elastic Agent from the SO grid, which enrolls the host and
  ships richer host telemetry.

Switch Security Onion on in the menu and choose whether the build sets up the
clients or leaves them for Blue (as at a real competition, where the grid is handed
over and the team configures forwarding). The manager address is filled in from
`scripts/range.env` when it is there. The runbook is `docs/security-onion.md`.

Learn more: <https://securityonionsolutions.com/> and the free Security Onion
documentation and training.

---

## ScoringEngine (availability + functional scoring)

Config: `scoring/`, `scoring.tf`, `scoring/README.md`.

### What it is

[ScoringEngine](https://github.com/scoringengine/scoringengine) is the
open-source scorer used by real CCDC-style competitions. Every round it logs in
to each team's services and checks they work, then scores uptime.

### How the range uses it

One Blue team owns 12 checks. Most are **functional**, not just "is the port
open": the web check reads a page that has to come from the database, the Samba
check reads a specific file from the share, the mail check sends and receives.
That is deliberate. It means Blue cannot "fix" a service by making it merely
reachable; it has to actually work. Credentials are stored per service and
injected at check time, never written into commands or logs. Runbook:
`scoring/README.md`.

This teaches the core defender tension: you have to **keep the service running
for real** while you harden it. Break the service to close a hole and you lose
points, exactly like production.

---

## Terraform + AWS (the infrastructure)

Config: the `*.tf` files, `scripts/range-up.sh`, `scripts/range-down.sh`.

Terraform is the standard **infrastructure-as-code** tool: you describe the
servers, networks and firewall rules in text, and it builds or destroys them to
match. The whole range (VPC, subnets, NAT gateway, the bastion, every box, the
security groups and network ACLs) is defined this way, so the entire environment
is reproducible and disposable. `range-up.sh` builds it; `range-down.sh` destroys
it and then `check-leaks.sh` confirms nothing is left billing. Learning to read
these files is learning how modern teams manage cloud infrastructure and cloud
network security (security groups and NACLs are AWS's firewalls).

Learn more: <https://developer.hashicorp.com/terraform>.

---

## WireGuard (VPN access)

Config: `provision/vpn.sh`, `scripts/vpn-configs.sh`, `docs/vpn.md`.

WireGuard is a modern, fast VPN. The range runs a WireGuard server on the bastion
and hands each teammate a config file; once connected, they can reach the range
VPC (and only the range VPC: the tunnel is scoped to `10.0.0.0/16`, it is not an
internet exit). It is the same tool many companies use for remote access.

Learn more: <https://www.wireguard.com/>.

---

## Docker and docker compose

The scoring box and the Caldera server run in Docker containers brought up with
`docker compose`. Containers are how most software ships and runs in industry;
here they let the scorer and Caldera install cleanly on a stock box. See
`scoring/docker-compose.yml` and `provision/caldera.sh`.

---

## Kali Linux and the red toolkit

The red box (`10.0.30.10`) is **Kali Linux**, the standard penetration-testing
distribution. The attack chains the range is tested with use its stock tools, all
of which are worth learning:

- **nmap**: network and port scanner; the first thing both red and blue reach
  for to map what is on a network. <https://nmap.org/>
- **John the Ripper**: password cracker. On the range it cracks a weak legacy
  password hash pulled out through SQL injection, against the `rockyou` wordlist.
- **smbclient / the SMB tools**: talk to Windows and Samba file shares.
- **Impacket**: Python tools for Windows/AD attacks (Kerberoasting, relaying),
  used in the planned Windows scenarios.
- **curl** and a bit of scripting: enough to drive the web vulnerabilities
  (SQL injection, path traversal, stored XSS, file upload) by hand.

These are the same tools a professional penetration tester uses. The point is not
the tools themselves but the method: map, find a weakness, use it, see how far it
goes, and, for Blue, recognise each of those steps in the logs.

---

## The service software (what Blue defends)

The blue boxes run ordinary production software, so hardening them is a real
skill, not a range trick: **nginx + gunicorn + Flask** (web), **MySQL**,
**MongoDB**, **Samba** (Windows file sharing on Linux), **Postfix + Dovecot**
(mail) with **Roundcube** webmail, **dnsmasq** (DNS), and **Windows Server with
Active Directory**. Each has its own provisioning script in `provision/`, and
each is something you will meet again in a real job.
