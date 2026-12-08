# shellcheck shell=bash
# red_vpn_count KALI_N [REQUESTED]  -> how many Red VPN configs to build, on stdout. REQUESTED (VPN_RED_CLIENTS) is honoured as asked, up to the
# pool's 60; empty means one per Kali box, never fewer than 3. A request over 60 is capped, with a message on stderr.
red_vpn_count() {
  local kali=${1:-1} req=${2:-} n
  case "$req" in ''|*[!0-9]*) n=$(( kali > 3 ? kali : 3 ));; *) n=$req;; esac
  [ "$n" -gt 60 ] && { echo "vpn: VPN_RED_CLIENTS=$n is over the Red pool (60 configs); building 60" >&2; n=60; }
  echo "$n"
}
