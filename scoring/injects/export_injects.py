#!/usr/bin/env python
"""Inject-board export: a thin CLI over upstream ScoringEngine's export module.

ScoringEngine 3.1.0 ships `scoring_engine/export_injects.py` in the web image
(`build_board`, `board_to_json`, `board_to_csv`, `board_to_markdown`), but not
its `bin/export_injects.py` CLI: the image copies only `scoring_engine/`. This
script is that CLI, bound into the web container at /opt/injects/ and run there
with `docker exec` by `export-preserve.sh` before the range is destroyed.

Usage (inside the web container):
    python /opt/injects/export_injects.py --format json --out /var/uploads/injects_export.json
    python /opt/injects/export_injects.py --format md  --out /var/uploads/board.md
    python /opt/injects/export_injects.py --format csv --out -            # to stdout
    python /opt/injects/export_injects.py --format json --include-files /var/uploads/files

Exit codes: 0 written, 2 bad --format, 3 the image has no export module
(older than 3.1.0). export-preserve.sh treats any failure as "skip".
"""

import argparse
import os
import shutil
import sys
from datetime import datetime

try:
    from scoring_engine.config import config
    from scoring_engine.export_injects import (
        board_to_csv,
        board_to_json,
        board_to_markdown,
        build_board,
        normalize_format,
    )

    _IMPORT_ERR = None
except Exception as _err:  # pragma: no cover - depends on the running image
    _IMPORT_ERR = _err

EXT = {"json": "json", "md": "md", "csv": "csv"}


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
    parser = argparse.ArgumentParser(description="Export the entire inject board to JSON, CSV, or Markdown.")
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

    if _IMPORT_ERR is not None:
        print(
            "error: this ScoringEngine image has no scoring_engine.export_injects module.\n"
            "       The inject-board export needs ScoringEngine 3.1.0 or later\n"
            "       (set SCORINGENGINE_IMAGE_TAG in /opt/scoring/.env).\n"
            f"       (import failure: {type(_IMPORT_ERR).__name__}: {_IMPORT_ERR})",
            file=sys.stderr,
        )
        return 3

    fmt = normalize_format(args.format)
    if fmt is None:
        print(f"error: unsupported format {args.format!r} (expected json, md, or csv)", file=sys.stderr)
        return 2

    if args.out == "-":
        out = "-"
    elif args.out:
        out = args.out
    else:
        out = f"injects_export_{datetime.now().strftime('%Y%m%d_%H%M%S')}.{EXT[fmt]}"

    from scoring_engine.web import create_app

    app = create_app()
    with app.app_context():
        board = build_board()
    text = _serialize(board, fmt)

    if out == "-":
        sys.stdout.write(text)
        if not text.endswith("\n"):
            sys.stdout.write("\n")
        written = "<stdout>"
    else:
        parent = os.path.dirname(out)
        if parent:
            os.makedirs(parent, exist_ok=True)
        with open(out, "w", encoding="utf-8") as fh:
            fh.write(text)
        written = os.path.abspath(out)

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
