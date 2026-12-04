#!/usr/bin/env zsh
# Rebuild with the previous selection, no questions (Shortcut-friendly).
exec "$(cd "$(dirname "$0")" && pwd)/range-up.sh" --last
