# Documentation

Start with the row that matches what you are doing.

| I want to... | Read |
|---|---|
| Build and tear down a range, step by step | [run-the-range.md](run-the-range.md) |
| Pick scenarios and options, understand the menus and timing | [selector.md](selector.md), and the full list in [options.md](options.md) |
| Understand the network and the build flow | [architecture.md](architecture.md), [bluenet-services.md](bluenet-services.md) |
| Hand the range to players (VPN, logins) | [vpn.md](vpn.md), [organizers/accounts.md](organizers/accounts.md), [organizers/discord-message.md](organizers/discord-message.md) |
| Put the range on a screen for spectators | [spectator.md](spectator.md) |
| Connect a Security Onion grid | [security-onion.md](security-onion.md) |
| Learn what a tool on the range is and how professionals use it | [tools.md](tools.md) |
| Set up the tools on your own machine | [setup-guides.md](setup-guides.md) |
| Read the story players are given | [acmee-brief.md](acmee-brief.md), [acmee-staff.md](acmee-staff.md) |
| Run it as an organizer: scenarios, answers, web bugs, incident report | [organizers/](organizers/) |

Conventions used across the repo:

- `scripts/` holds everything you run; each script starts with a comment saying
  what it does and how to call it (`--help` where it takes flags).
- Settings you should not have to remember live in registries
  (`scripts/range-options.tsv`, `scripts/range-settings.tsv`) and in
  `scripts/range.env` (copy `scripts/range.env.example`). [options.md](options.md)
  is generated from the registries with `python3 scripts/gen-options-doc.py`.
- Scenarios live in `setups/<setup>/scenarios/<name>/`: a `scenario.env` (name,
  teaser, difficulty, length), `plants.tsv` (what gets planted and which hits exist),
  `apply.sh` (plants it) and `verify.sh` (checks it).
