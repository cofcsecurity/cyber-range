#!/usr/bin/env python
"""Seed the injects portal with the range's curated graded-inject catalog.

Runs INSIDE the prebuilt ScoringEngine **web** container (via `docker exec`),
where the `scoring_engine` package and inject models are available (checked
against upstream ScoringEngine 3.1.0's `scoring_engine/models/inject.py`). It reads the range's graded-inject catalog (``templates.json``) and
creates the ``Template`` + ``RubricItem`` rows -- idempotent, skipping any
template whose title already exists -- so the reviewer/submitter portal has the
range's own injects rather than only the upstream defaults.

This is a direct-DB path (app context), not the HTTP admin API, because the
ScoringEngine admin API authenticates via Flask-Login sessions (no API tokens),
so a headless seed over HTTP is not reliable on a fresh stack.

Usage (inside the web container):
    python /opt/injects/seed_injects.py /opt/injects/templates.json
"""

import argparse
import json
import sys
from datetime import datetime, timedelta, timezone

try:
    from scoring_engine.db import db
    from scoring_engine.models.inject import Inject, RubricItem, Template
    from scoring_engine.models.team import Team
    from scoring_engine.web import create_app

    _MODELS_OK = True
    _IMPORT_ERR = None
except Exception as _err:  # pragma: no cover - depends on the running image
    _MODELS_OK = False
    _IMPORT_ERR = _err


def _parse_dt(value):
    """Parse an ISO-8601 string (or None) into a naive UTC datetime.

    ScoringEngine's own inject views write naive UTC (``submitted``) and compare
    against naive UTC, so we store the same.
    """
    if value is None or value == "":
        return None
    if isinstance(value, datetime):
        dt = value
    else:
        text = str(value)
        if text.endswith("Z"):
            text = text[:-1] + "+00:00"
        dt = datetime.fromisoformat(text)
    if dt.tzinfo is not None:
        dt = dt.astimezone(timezone.utc).replace(tzinfo=None)
    return dt


def seed_templates(catalog, event_start=None, max_offset=None, scale=1.0):
    """Create Template + RubricItem rows for each catalog entry not already
    present (matched by title). Returns (created, skipped) counts.

    max_offset (minutes): when set, entries whose start_offset_min falls past
    it are not seeded -- a short practice never releases them, so seeding
    them would leave rubric rows nobody can score (competition-mode plan 5A).

    scale: multiplies every offset and duration (a condensed practice; see
    fit_scale). Applied before the max_offset check.
    """
    created = 0
    skipped = 0
    rebased = 0
    now = datetime.now(timezone.utc).replace(tzinfo=None)
    for idx, t_def in enumerate(catalog):
        title = t_def.get("title")
        if not title:
            print(f"warn: catalog entry {idx} has no 'title'; skipped", file=sys.stderr)
            continue
        offset = int(int(t_def.get("start_offset_min", 0)) * scale)
        if max_offset is not None and offset > max_offset:
            print(f"note: inject '{title}' releases at T+{offset} min, past the "
                  f"{max_offset} min practice length; not seeded", file=sys.stderr)
            continue
        existing = db.session.query(Template).filter(Template.title == title).first()
        if existing is not None:
            # Seeded at build time, so its window counts from the build. When an event
            # start is given (event-start.sh), move the window to count from that instead.
            if event_start is not None and not t_def.get("start_time"):
                existing.start_time = event_start + timedelta(minutes=offset)
                existing.end_time = existing.start_time + timedelta(
                    minutes=max(10, int(int(t_def.get("duration_min", 720)) * scale)))
                rebased += 1
            skipped += 1
            continue

        # start_offset_min / duration_min release injects through the day,
        # counted from the event start (--start, default now)
        base = event_start or now
        start = _parse_dt(t_def.get("start_time"))
        if start is None:
            start = base + timedelta(minutes=offset)
        end = _parse_dt(t_def.get("end_time"))
        if end is None:
            # a condensed inject still gets at least 10 minutes to answer
            end = start + timedelta(minutes=max(10, int(int(t_def.get("duration_min", 720)) * scale)))
        if end <= start:
            end = start + timedelta(hours=12)

        template = Template(
            title=title,
            scenario=t_def.get("scenario", ""),
            deliverable=t_def.get("deliverable", ""),
            category=t_def.get("category"),
            start_time=start,
            end_time=end,
            enabled=True,
        )
        db.session.add(template)
        db.session.flush()

        for order, rubric_item in enumerate(t_def.get("rubric", [])):
            ri = RubricItem(
                title=rubric_item.get("title", f"Item {order + 1}"),
                description=rubric_item.get("description", ""),
                points=int(rubric_item.get("points", 0)),
                template=template,
                order=int(rubric_item.get("order", order)),
            )
            db.session.add(ri)

        created += 1

    db.session.commit()
    if rebased:
        print(f"re-based {rebased} existing inject window(s) on the event start")
    return created, skipped


def fit_scale(catalog, practice_min):
    """Factor that lands the last inject at 90% of the practice, or 1.0 when
    the catalog already fits (SCHEDULE_FIT=fit in scripts/event-start.sh)."""
    span = max((int(t.get("start_offset_min", 0)) for t in catalog if "start_time" not in t), default=0)
    if not practice_min or span <= practice_min * 0.9:
        return 1.0
    return practice_min * 0.9 / span


def assign_injects():
    """Give every Blue team an Inject row per Template (so the submitter portal
    shows them without the white team assigning each by hand). Idempotent."""
    added = 0
    teams = db.session.query(Team).filter(Team.color == "Blue").all()
    for template in db.session.query(Template).all():
        for team in teams:
            exists = (
                db.session.query(Inject)
                .filter(Inject.team_id == team.id, Inject.template_id == template.id)
                .first()
            )
            if exists is None:
                db.session.add(Inject(team=team, template=template))
                added += 1
    db.session.commit()
    return added


def main(argv=None):
    parser = argparse.ArgumentParser(description="Seed the injects portal with the range's graded-inject catalog.")
    parser.add_argument("catalog", nargs="?", default="/opt/injects/templates.json", help="Path to the catalog JSON.")
    parser.add_argument("--start", default=None, help="Event start (ISO 8601, UTC if no offset); inject offsets count from it. Default: now.")
    parser.add_argument("--max-offset", type=int, default=None,
                        help="Practice length in minutes: injects released after T+this are not seeded (event-start.sh passes PRACTICE_MIN).")
    parser.add_argument("--fit", action="store_true",
                        help="Condensed practice: scale offsets and durations so every inject is released inside --max-offset instead of dropping the late ones.")
    args = parser.parse_args(argv)

    if not _MODELS_OK:
        print(
            "error: the inject models are not available in this ScoringEngine image.\n"
            "       Seeding needs upstream ScoringEngine 3.0 or later (the range pins 3.1.0).\n"
            f"       (import failure: {type(_IMPORT_ERR).__name__}: {_IMPORT_ERR})",
            file=sys.stderr,
        )
        return 3

    try:
        with open(args.catalog, "r", encoding="utf-8") as fh:
            catalog = json.load(fh)
    except FileNotFoundError:
        print(f"error: catalog not found at {args.catalog!r}", file=sys.stderr)
        return 4
    except json.JSONDecodeError as e:
        print(f"error: catalog {args.catalog!r} is not valid JSON: {e}", file=sys.stderr)
        return 5

    app = create_app()
    with app.app_context():
        scale = fit_scale(catalog, args.max_offset) if args.fit else 1.0
        if scale != 1.0:
            print(f"condensed: inject offsets and durations x {scale:.2f}", file=sys.stderr)
        created, skipped = seed_templates(catalog, _parse_dt(args.start), args.max_offset, scale)
        assigned = assign_injects()

    print(f"Seeded {created} inject template(s), skipped {skipped} existing; assigned {assigned} new team inject(s).", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
