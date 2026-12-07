# Injects

The injects portal is part of upstream ScoringEngine: White/Gold post a task
with a rubric, Blue uploads a deliverable, a grader scores it against the rubric.
This folder seeds the portal with the range's injects and saves the whole board
before the range is destroyed.

Check-based tasks ("make this service work") are not here; they are the scoring
checks in `scoring/competition.yaml.tmpl` and `scoring/checks/`.

## Files

| File | Runs where | What it does |
|---|---|---|
| `templates.json` | read by the seeder | the inject catalog: scenario text, deliverable, rubric, release time |
| `seed_injects.py` | inside the ScoringEngine web container | creates the templates and rubric items, assigns them to each Blue team; skips titles that already exist |
| `seed-injects.sh` | your laptop, during the build (`scoring/deploy.sh`) | reaches the scoring box through the bastion and runs the seeder |
| `export_injects.py` | inside the web container | command-line wrapper around ScoringEngine's own `scoring_engine.export_injects`: writes the board (templates, rubric, submissions, scores, comments, file list) as JSON, Markdown and CSV |
| `export-preserve.sh` | your laptop, before destroy (`scripts/range-down.sh`) | runs the export and copies it, with the uploaded files, to `$EXPORT_DEST/<timestamp>/` |

Both scripts run inside the container with `docker exec` because the portal's
admin API only takes browser sessions. They are bind-mounted at `/opt/injects/`
(see `scoring/docker-compose.yml`). The export never blocks a destroy: if the box
or container is gone, it logs why and exits 0.

## The catalog

Injects are released through the day, counted from the event start. Set
`INJECT_START` (ISO 8601, for example `2026-12-12T14:00:00-05:00`) in the
environment or as `export INJECT_START=...` in `scripts/range.env` before the
build; without it the clock starts when the range is built. Each entry has
`start_offset_min` and `duration_min` (or absolute `start_time` / `end_time`).

The order is deliberate. The early injects teach the habits a defending team
needs before it can respond to anything; the later ones ask for the incident
work, and the last one lets a team win back points by writing it up well.

| Opens | Inject | What it teaches |
|---|---|---|
| T+15 | Network Inventory | map the network, compare what runs with what should run |
| T+45 | Account Review | enumerate accounts on every box, spot the ones nobody owns |
| T+90 | Customer Data Request | find where personal data lives, including copies, and what is exposed |
| T+150 | Locate an Employee | query AD and logs to answer a question about one person |
| T+180 | Initial Compromise Report | trace an intrusion to its entry point |
| T+210 | Persistence Audit | find what survives a password reset or a reboot |
| T+240 | Data Exfiltration Analysis | scope what left and how |
| T+240 | Forensic Image & Intrusion Timeline | preserve evidence, build a timeline |
| T+270 | Service Restoration Verification | prove services work, not just listen |
| T+285 | Network Defense Assessment | explain risk to a non-technical reader |
| T+315 | Incident Report | the final write-up; recovers points lost to attacks |

The schedule assumes a six-hour event. For a shorter one, drop the forensic and
executive injects or disable them in the portal.

The scenario text points at the problem without naming the answer. Grading notes
(what a full answer contains) are in `docs/organizers/answer-keys.md`. The
incident report template, `docs/organizers/incident-report-template.md`, is the
graders' model answer and is not handed out with the inject; share it with
players after the event.

## Usage

```bash
scoring/injects/seed-injects.sh        # after the stack is up (the build runs it)
scoring/injects/export-preserve.sh     # any time; range-down.sh runs it before destroy
```

Connection overrides (default to `terraform output`): `BASTION_HOST`,
`SCORING_HOST`, `BASTION_USER`, `SCORING_USER` (both default `ubuntu`),
`SSH_KEY`, `SE_WEB_CONTAINER`, `EXPORT_DEST` (default
`~/cyber-range/injects-exports`).

The export folder holds `injects_board.json`, `injects_board.md`,
`injects_board.csv` and `files/` (the submitted deliverables).

The range runs upstream ScoringEngine 3.1.0 (`SCORINGENGINE_IMAGE_TAG` in
`scoring/.env.example` and `scoring/docker-compose.yml`). The portal and its
models are upstream; the export module, `scoring_engine/export_injects.py`, is
in the web image from 3.1.0 on. Upstream's `bin/export_injects.py` is not in the
image, so `export_injects.py` here is that command line, importing the module.
On an image older than 3.1.0 the export prints that the module is missing and
exits non-zero, and `export-preserve.sh` skips the export.
