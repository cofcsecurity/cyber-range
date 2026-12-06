#!/usr/bin/env python
"""Durable inject-board export -- vendored for the cyber-range.

This is a self-contained copy of the ScoringEngine fork's durable export
(`scoring_engine/export_injects.py` + `bin/export_injects.py`), written to run
INSIDE the prebuilt ScoringEngine **web** container (via `docker exec`), where
the `scoring_engine` package, the DB, and the inject models are all available.

The whole reason it lives here (bound into the container) instead of relying on
the image is that the range deploys the PREBUILT `ghcr.io/scoringengine/...`
images -- the fork's export module is not baked into them. The range-down hook
runs this script in the web container and copies the artifact off the box
BEFORE `terraform destroy`, so the competition-level inject board survives the
ephemeral teardown.

Usage (inside the web container):
    python /opt/injects/export_injects.py --format json --out /var/uploads/injects_export.json
    python /opt/injects/export_injects.py --format md  --out /var/uploads/board.md
    python /opt/injects/export_injects.py --format csv --out -            # to stdout
    python /opt/injects/export_injects.py --format json --include-files /var/uploads/files
"""

import argparse
import csv
import io
import json
import os
import shutil
import sys
from datetime import datetime, timezone

# The `scoring_engine` package (db, models, app factory) is provided by the web
# container image. The inject models exist only if the image ships the injects
# portal -- degrade gracefully if not (the range-down hook treats a nonzero exit
# as "skip", never as a fatal destroy blocker).
try:
    from sqlalchemy.orm import joinedload

    from scoring_engine.config import config
    from scoring_engine.datetime_utils import ensure_utc_aware
    from scoring_engine.db import db
    from scoring_engine.models.inject import (
        Inject,
        InjectComment,
        InjectFile,
        InjectRubricScore,
        RubricItem,
        Template,
    )
    from scoring_engine.models.user import User
    from scoring_engine.web import create_app

    _MODELS_OK = True
    _IMPORT_ERR = None
except Exception as _err:  # pragma: no cover - depends on the running image
    _MODELS_OK = False
    _IMPORT_ERR = _err


# Supported serialized formats (normalized by normalize_format).
FORMATS = ("json", "md", "csv")

# Flat CSV header, one row per inject across all templates.
CSV_HEADER = [
    "template_id",
    "template_title",
    "team",
    "inject_id",
    "status",
    "score",
    "max_score",
    "submitted",
    "graded",
    "file_count",
    "comment_count",
]


def normalize_format(fmt):
    """Map a requested format to one of ``FORMATS`` (``markdown`` is an alias for
    ``md``); return None for anything unsupported. Case-insensitive."""
    fmt = (fmt or "").lower()
    if fmt == "markdown":
        return "md"
    if fmt in FORMATS:
        return fmt
    return None


def _iso(dt):
    """Render a datetime as ISO-8601 UTC, or None when the value is None.

    Naive datetimes (the fork stores these) are assumed UTC and converted to
    aware UTC before ``isoformat()`` -- same guard the fork's API view uses.
    """
    if dt is None:
        return None
    return ensure_utc_aware(dt).isoformat()


def build_board():
    """Build the full inject board as a plain dict (run in an app context).

    Exact shape: top-level export metadata + one entry per template (with its
    rubric and its per-team injects). Orphaned injects (no team or no template)
    are skipped, mirroring the fork's ungraded endpoint.
    """
    templates = (
        db.session.query(Template)
        .options(
            joinedload(Template.injects).joinedload(Inject.team),
            joinedload(Template.injects)
            .joinedload(Inject.rubric_scores)
            .joinedload(InjectRubricScore.rubric_item),
            joinedload(Template.injects)
            .joinedload(Inject.comments)
            .joinedload(InjectComment.user)
            .joinedload(User.team),
            joinedload(Template.injects).joinedload(Inject.files),
        )
        .all()
    )
    templates = sorted(templates, key=lambda t: (ensure_utc_aware(t.start_time), t.id))

    template_out = []
    inject_count = 0
    for template in templates:
        rubric_items = [
            {
                "id": item.id,
                "title": item.title,
                "description": item.description,
                "points": item.points,
                "order": item.order,
            }
            for item in sorted(template.rubric_items, key=lambda i: (i.order, i.id))
        ]

        injects = [inj for inj in template.injects if inj.team is not None and inj.template is not None]
        injects = sorted(injects, key=lambda inj: (inj.team.name, inj.id))

        inject_out = []
        for inj in injects:
            rubric_scores = [
                {
                    "rubric_item_id": rs.rubric_item_id,
                    "rubric_item_title": rs.rubric_item.title,
                    "points": rs.rubric_item.points,
                    "score": rs.score,
                }
                for rs in inj.rubric_scores
            ]
            comments = [
                {
                    "author": c.user.username,
                    "team": c.user.team.name,
                    "at": _iso(c.created),
                    "text": c.content,
                }
                for c in sorted(inj.comments, key=lambda c: (ensure_utc_aware(c.created), c.id))
            ]
            files = [
                {
                    "name": f.filename,
                    "original_filename": f.original_filename,
                    "uploaded": _iso(f.uploaded),
                }
                for f in inj.files
            ]
            inject_out.append(
                {
                    "id": inj.id,
                    "team": inj.team.name,
                    "status": inj.status,
                    "enabled": inj.enabled,
                    "submitted": _iso(inj.submitted),
                    "graded": _iso(inj.graded),
                    "score": inj.score,
                    "max_score": inj.template.max_score,
                    "rubric_scores": rubric_scores,
                    "comments": comments,
                    "files": files,
                }
            )

        inject_count += len(inject_out)
        template_out.append(
            {
                "id": template.id,
                "title": template.title,
                "scenario": template.scenario,
                "deliverable": template.deliverable,
                "category": template.category,
                "start_time": _iso(template.start_time),
                "end_time": _iso(template.end_time),
                "enabled": template.enabled,
                "max_score": template.max_score,
                "rubric_items": rubric_items,
                "injects": inject_out,
            }
        )

    return {
        "exported_at": datetime.now(timezone.utc).isoformat(),
        "template_count": len(template_out),
        "inject_count": inject_count,
        "templates": template_out,
    }


def board_to_json(board):
    """Serialize the board dict to a JSON string (2-space indent, key order kept)."""
    return json.dumps(board, indent=2, sort_keys=False)


def board_to_csv(board):
    """Serialize the board to flat CSV, one row per inject across all templates."""
    buf = io.StringIO()
    writer = csv.writer(buf)
    writer.writerow(CSV_HEADER)
    for template in board["templates"]:
        for inject in template["injects"]:
            writer.writerow(
                [
                    template["id"],
                    template["title"],
                    inject["team"],
                    inject["id"],
                    inject["status"],
                    inject["score"],
                    inject["max_score"],
                    inject["submitted"],
                    inject["graded"],
                    len(inject["files"]),
                    len(inject["comments"]),
                ]
            )
    return buf.getvalue().rstrip("\r\n")


def board_to_markdown(board):
    """Render a human-readable Markdown board report."""
    lines = []
    lines.append("# Inject Board Export")
    lines.append("")
    lines.append(f"Exported: {board['exported_at']}")
    lines.append(f"Templates: {board['template_count']}  |  Injects: {board['inject_count']}")
    lines.append("")

    for n, template in enumerate(board["templates"], start=1):
        lines.append(f"## {n}. {template['title']}")
        lines.append("")
        category = template['category'] if template['category'] is not None else '\u2014'
        lines.append(f"- Category: {category}")
        lines.append(f"- Window: {template['start_time']} \u2192 {template['end_time']}")
        lines.append(f"- Max score: {template['max_score']}")
        lines.append(f"- Enabled: {'Yes' if template['enabled'] else 'No'}")
        lines.append("")

        lines.append("| Item | Points |")
        lines.append("| --- | --- |")
        for item in template["rubric_items"]:
            lines.append(f"| {_md_cell(item['title'])} | {item['points']} |")
        lines.append("")

        lines.append("| Team | Status | Score | Max | Submitted | Graded | Files | Comments |")
        lines.append("| --- | --- | --- | --- | --- | --- | --- | --- |")
        for inject in template["injects"]:
            lines.append(
                "| "
                + " | ".join(
                    [
                        _md_cell(inject["team"]),
                        _md_cell(inject["status"]),
                        str(inject["score"]),
                        str(inject["max_score"]),
                        _md_cell(inject["submitted"] or "\u2014"),
                        _md_cell(inject["graded"] or "\u2014"),
                        str(len(inject["files"])),
                        str(len(inject["comments"])),
                    ]
                )
                + " |"
            )
        lines.append("")

    return "\n".join(lines).rstrip() + "\n"


def _md_cell(value):
    """Escape a value for use inside a Markdown table cell (pipes break tables)."""
    if value is None:
        return "\u2014"
    return str(value).replace("|", "\\|").replace("\n", " ")


def _serialize(board, fmt):
    if fmt == "json":
        return board_to_json(board)
    if fmt == "csv":
        return board_to_csv(board)
    return board_to_markdown(board)


def _copy_upload_tree(dest_dir):
    """Copy the tree under `config.upload_folder` into dest_dir, preserving
    structure. Returns the number of files copied (0 if the source is absent)."""
    src = config.upload_folder
    if not os.path.isdir(src):
        print(f"upload_folder not found at {src!r}; --include-files skipped", file=sys.stderr)
        return 0
    os.makedirs(dest_dir, exist_ok=True)
    count = 0
    for root, _dirs, files in os.walk(src):
        rel = os.path.relpath(root, src)
        dest_root = dest_dir if rel == os.curdir else os.path.join(dest_dir, rel)
        os.makedirs(dest_root, exist_ok=True)
        for name in files:
            shutil.copy2(os.path.join(root, name), os.path.join(dest_root, name))
            count += 1
    return count


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="Export the entire inject board to JSON, CSV, or Markdown (durable, pre-destroy)."
    )
    parser.add_argument("--format", dest="format", default="json", help="json, md, or csv (alias: markdown).")
    parser.add_argument(
        "--out",
        default=None,
        help="Output path, or '-' for stdout. Default: injects_export_<timestamp>.<ext> in the CWD.",
    )
    parser.add_argument(
        "--include-files",
        dest="include_files",
        metavar="DEST_DIR",
        default=None,
        help="Also copy the tree under config.upload_folder into DEST_DIR (preserving structure).",
    )
    args = parser.parse_args(argv)

    fmt = normalize_format(args.format)
    if fmt is None:
        print(f"error: unsupported format {args.format!r} (expected json, md, or csv)", file=sys.stderr)
        return 2

    if not _MODELS_OK:
        print(
            "error: the inject models are not available in this ScoringEngine image.\n"
            "       The durable export requires an image that ships the injects portal.\n"
            f"       (import failure: {type(_IMPORT_ERR).__name__}: {_IMPORT_ERR})",
            file=sys.stderr,
        )
        return 3

    ext = {"json": "json", "md": "md", "csv": "csv"}[fmt]
    if args.out == "-":
        out = "-"
    elif args.out:
        out = args.out
    else:
        stamp = datetime.now().strftime("%Y%m%d_%H%M%S")
        out = f"injects_export_{stamp}.{ext}"

    app = create_app()
    with app.app_context():
        board = build_board()
    text = _serialize(board, fmt)

    if out == "-":
        sys.stdout.write(text)
        if not text.endswith("\n"):
            sys.stdout.write("\n")
        written, abspath = "<stdout>", "-"
    else:
        parent = os.path.dirname(out)
        if parent:
            os.makedirs(parent, exist_ok=True)
        with open(out, "w", encoding="utf-8") as fh:
            fh.write(text)
        abspath = os.path.abspath(out)
        written = abspath

    size = len(text.encode("utf-8"))
    print(
        f"Wrote {written} ({board['template_count']} templates, {board['inject_count']} injects, {size} bytes)",
        file=sys.stderr,
    )

    if args.include_files:
        copied = _copy_upload_tree(args.include_files)
        print(f"Copied {copied} files to {os.path.abspath(args.include_files)}", file=sys.stderr)

    return 0


if __name__ == "__main__":
    sys.exit(main())
