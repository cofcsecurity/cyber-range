# Red cadence (organizers only)

Exact figures, kept out of anything Blue can read. Blue-facing text says only that Red comes less often to an easier team and more often to a harder one.

- Scheduled operations run every `CALDERA_ATTACK_INTERVAL_MIN` minutes (default 20) on a single team.
- With several Blue teams the interval is divided by the team's pressure (boxes per player against 1.00 for a full network of 8), clamped to half to double of the base and never under 5 minutes. `scripts/range-cost.sh` prints each team's cadence.
- The `event` preset uses a 15 minute grace period before the first scheduled attack; `--grace N` sets it at build time.
- The rotation is Discovery, Collection, Thief, in turn.
