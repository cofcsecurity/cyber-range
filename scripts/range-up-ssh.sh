#!/usr/bin/env zsh
# Build the range SSH-only (no VPN): boxes via the bastion, scripts/range-ssh.sh.
# Wire this to its own macOS Shortcut (Run Shell Script, /bin/zsh).
exec "$(cd "$(dirname "$0")" && pwd)/range-up.sh" --no-vpn
