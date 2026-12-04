#!/usr/bin/env zsh
# Build the range with the WireGuard VPN (client configs in vpn-configs/).
# Wire this to its own macOS Shortcut (Run Shell Script, /bin/zsh).
exec "$(cd "$(dirname "$0")" && pwd)/range-up.sh" --vpn 
