#!/usr/bin/env bash
# Where the range build is: phase, percent done, time left. See scripts/range-status.py.
#   scripts/range-status.sh            one look      --watch   follow it      --json   as JSON
exec python3 "$(cd "$(dirname "$0")" && pwd)/range-status.py" "$@"
