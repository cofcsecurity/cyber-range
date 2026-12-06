#!/usr/bin/env zsh
# Build the range after choosing in the terminal menu (range-up.sh --pick).
# The menu needs a real terminal, which a Shortcut's "Run Shell Script" does not
# have, so this opens a Terminal window and runs it there.
# Wire this to its own macOS Shortcut (Run Shell Script, /bin/zsh).
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -t 0 ]; then exec "$SCRIPT_DIR/range-up.sh" --pick; fi
osascript <<OSA
tell application "Terminal"
  activate
  do script "cd '$SCRIPT_DIR/..' && scripts/range-up.sh --pick"
end tell
OSA
