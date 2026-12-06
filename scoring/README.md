# Scoring box

ScoringEngine, the injects portal and the Help Desk run in Docker on the scoring
box (`scoring.tf`, white subnet, `10.0.20.10`, public EIP). The bastion is the
SSH jump host; port 22 on the scoring box is open to the bastion subnet only.

`scripts/range-up.sh` runs `scoring/deploy.sh` after the boxes are provisioned:
it copies `scoring/` to `/opt/scoring`, generates secrets and a self-signed
certificate on the first run, renders the competition from
`competition.yaml.tmpl`, starts the stack, seeds the injects portal and
installs the Help Desk. Re-run it by hand any time; an existing `.env` and
certificate are kept. It needs `~/Documents/range.pem` (or `SSH_KEY`) and
`AWS_PROFILE` from the environment or `scripts/range.env`.

The ScoringEngine images are pinned to release 3.1.0, not `latest`, which moves
on every upstream release (3.0.0 was a breaking one). `deploy.sh` moves a kept
`.env` that still says `SCORINGENGINE_IMAGE_TAG=latest` to the pin. To run
another release, set `SCORINGENGINE_IMAGE_TAG` in `/opt/scoring/.env` on the
box (deploy keeps it), or change the pin in `.env.example` and
`docker-compose.yml` for every new build. Read the upstream release notes first:
the injects export needs 3.1.0 or later.

```
scoring/deploy.sh              # deploy or update
scoring/deploy.sh --reset-db   # rebuild teams, services and logins
```

Service passwords for the checks (`RANGE_DB_PASSWORD`, `RANGE_SMB_PASSWORD`,
`RANGE_MAIL_PASSWORD` and the rest) come from `provision/range.env`.

## Logins

`deploy.sh` generates every login and writes them to
`/opt/scoring/credentials.txt` on the box: `whiteteamuser`, `redteamuser`,
`blueuser1`, and the Help Desk's `blueteam` and `goldteam`.

```
scripts/range-ssh.sh scoring 'sudo cat /opt/scoring/credentials.txt'
```

The scoreboard is at `https://<scoring EIP>` (self-signed; port 80 redirects).
The Help Desk is at `http://10.0.20.10:8080/` from inside the range.

## Teams and services

- **Blue** owns the 12 scored services: dns, web, webmail, mysql, samba, SMTP,
  IMAP, the Windows file server, AD, both workstations, and mongo.
- **Red** (the Kali box) has team access only, no services.
- **White** reviews injects.

ScoringEngine has no admin API key. Teams and services come from
`competition.yaml.tmpl`, injects from `seed_injects.py`, and everything else
(rounds, inject grading) goes through the web portal. Login POSTs need a
`Referer` header.

Before the first scored round, check every service in the portal and fix any
red ones. See `scoring/injects/README.md` for the injects workflow.

## Worker profiles

- `worker` (always on) runs the core checks, alongside the engine services
  (bootstrap, engine, web, redis, mysql, nginx).
- `COMPOSE_PROFILES=db` adds `worker-db` (MySQL and other database checks).
  `deploy.sh` sets it.
- `COMPOSE_PROFILES=db,rdp` also adds `worker-rdp` (off by default).
- `WORKER_TARGET=full` runs every check pack in one worker instead.
