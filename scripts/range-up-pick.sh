#!/usr/bin/env zsh
# Build the range after choosing setup, scenario and options in macOS dialogs.
# Wire this to its own macOS Shortcut (Run Shell Script, /bin/zsh).
exec "$(cd "$(dirname "$0")" && pwd)/range-up.sh" --select
