# Range architecture

## Network and boxes

```mermaid
flowchart TB
  inet((Internet))
  subgraph vpc["VPC 10.0.0.0/16"]
    subgraph pub["Bastion subnet 10.0.0.0/24 (public)"]
      bastion["Bastion / jump box<br/>Ubuntu, EIP<br/>SSH (one login per player)<br/>WireGuard (optional)"]
      nat["NAT gateway"]
    end
    subgraph white["White subnet 10.0.20.0/24 (out of scope for Blue)"]
      scoring["Scoring box .10<br/>ScoringEngine + injects :443<br/>Help Desk :8080"]
    end
    subgraph blue["Blue subnet 10.0.10.0/24"]
      subgraph linux["Linux"]
        dns["dns .5<br/>dnsmasq"]
        web["web .10<br/>nginx + ACMEE site<br/>(Flask, gunicorn)"]
        mysql["mysql .20<br/>MySQL"]
        samba["samba .30<br/>Samba share"]
        mail["mail .40<br/>Postfix + Dovecot<br/>Roundcube webmail"]
        mongo["mongo .80<br/>MongoDB"]
      end
      subgraph windows["Windows (domain CyberSecurity.Club)"]
        ad["ad .60<br/>AD-Server<br/>domain controller"]
        fs["fs .50<br/>ACMEE-FS1<br/>file shares"]
        ws1["ws1 .15<br/>ACMEE-WS1<br/>workstation"]
        ws2["ws2 .25<br/>ACMEE-WS2<br/>workstation"]
      end
    end
    subgraph red["Red subnet 10.0.30.0/24"]
      kali["Kali .10"]
      caldera["Caldera .20<br/>:8888"]
    end
  end
  onprem["On-prem Security Onion<br/>(your hardware, optional)"]

  inet -- "SSH / WireGuard UDP 51820" --> bastion
  inet -- "HTTPS" --> scoring
  bastion -. "ssh -W (range-ssh.sh), RDP tunnels" .-> blue
  bastion -.-> red
  red -- "egress via" --> nat --> inet
  scoring -- "12 service checks" --> blue
  web -- "products, reviews, cases" --> mysql
  web -- "company news" --> mongo
  fs -- "domain join" --> ad
  ws1 -- "domain join" --> ad
  ws2 -- "domain join" --> ad
  ws1 -. "employee activity<br/>every 5 min" .-> web
  ws2 -. "employee activity" .-> samba
  blue -. "tickets (HTTP :8080)" .-> scoring
  blue -- "DNS" --> dns
  caldera -- "attacks (sandcat agents)" --> web
  caldera -- "attacks" --> mail
  caldera -- "attacks" --> mongo
  vpc <-. "IPsec site-to-site (onprem.tf)" .-> onprem
```

Both workstations run the same activity task (web pages, webmail, a write to
the Samba share); the diagram draws one line each to keep it readable.

## Accounts

Every box has its own logins; no login or password opens more than one box.
The account map is organizer-only: [organizers/accounts.md](organizers/accounts.md).

## Lifecycle: what `range-up.sh` does

```mermaid
flowchart LR
  A0["range-select.sh<br/>setup, scenario, options"] --> A["range-up.sh"]
  A --> B["terraform apply"]
  B --> C["provision-range.sh<br/>over SSH via bastion"]
  B --> W["Windows user data<br/>local users, AD users,<br/>domain join, shares"]
  C --> C1["dns, mysql, web (+scenario plugins),<br/>mail (+webmail), samba, mongo"]
  C --> C5["per-box accounts<br/>(users.csv), jump box player"]
  C --> C2["caldera server<br/>+ sandcat agents"]
  C --> C3["so-client<br/>(only if SO_MANAGER_IP set)"]
  C --> C4["vpn<br/>(skipped if ENABLE_VPN=0)"]
  C --> D["vpn-configs.sh<br/>(VPN builds only)"]
  D --> E["scoring/deploy.sh<br/>scoreboard, injects, Help Desk"]
  E --> F["Summary + logins<br/>copied to clipboard"]
  F --> G["range-down.sh<br/>export injects, destroy,<br/>check for leaks"]
```

## Who talks to whom

```mermaid
flowchart LR
  user["Teammate"]
  user -- "SSH only mode: range-ssh.sh -L" --> bastion
  user -- "VPN mode: WireGuard" --> bastion
  bastion --> boxes["blue / red boxes"]
  agents["sandcat agents<br/>(splunk user)"] -- "beacon :8888" --> caldera
  caldera -- "timer: Discovery, Collection, Thief<br/>on a timer" --> agents
  clients["blue Linux boxes"] -- "Elastic Agent / syslog" --> so["Security Onion (on-prem)"]
  scoring -- "HTTP / DNS / SQL / SMB / mail checks" --> boxes
  blue2["Blue team"] -- "password-change tickets" --> hd["Help Desk (white subnet)"]
  hd -- "applied automatically,<br/>sudo helpdesk-apply (fixed script)" --> scoring
```

The Help Desk, scoring engine and injects portal sit on the white subnet,
outside the Blue network. Blue reaches them only over HTTP(S); nothing on the
white subnet accepts SSH except from the bastion subnet.

Competition infrastructure is out of scope and is built to stay that way. Checked
on a live build from a blue box and from Kali:

| Check | Result |
|---|---|
| SSH to the scoring box from a blue box | refused |
| Help Desk ticket list or admin page without signing in | redirect to login |
| Help Desk admin page as the Blue login | 403 |
| Repeated wrong Help Desk passwords | locked out (403) |
| Scoreboard over plain HTTP | redirect to HTTPS |
| Scoring credentials in check commands or logs | none; injected at check time |

The mail server relays only for itself (`mynetworks=127.0.0.0/8`); other hosts
must sign in to send outside the domain, so nothing on the range can use it to
send mail to the internet.

## Isolation, and what is not isolated

- **Network:** every security group trusts the VPC (`10.0.0.0/16`) and the subnet ACLs allow everything,
  because the boxes must reach each other. Red, Blue and Gold are kept apart where the people come in:
  the VPN pools (`blue`, `red`, `gold`) and the jump-box logins (`blue<i>`, `t<k>blue<i>`, `redplayer`) are held to their
  role's part of the range. The help desk (port 8080) accepts only the bastion and blue subnets.
- **Gold's powers:** the scoring box's role may run commands only on instances tagged `Project=cyber-range`.
  The boxes' own role cannot send commands. Every Linux box requires IMDSv2.
- **Known limitation, Windows user data:** the Windows plants and account lists are delivered in EC2 user
  data, which an administrator on that box can read from the metadata service (and the SSM watchdog keeps
  that service reachable on purpose). So a Blue or Red person with admin on a Windows box can read that
  box's plant script in one place. They could find the same things by looking around the box; if you
  need to hide it, deliver the plants over SSM after boot instead.

