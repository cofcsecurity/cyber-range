#!/usr/bin/env python3
"""The Blue address plan, in one place for the Python tools (docs/scale-plan.md). The same formula is in blue-teams.tf (Terraform) and
scripts/lib-teams.sh (shell); tests/test_address_plan.py makes the three agree.

  teams 1-10    10.0.<9+k>.0/24                        (team 1 is 10.0.10.0/24, exactly as it always was)
  teams 11 up   10.<16 + (k-11)//250>.<(k-11)%250>.0/24    one /24 each in the blue supernet 10.16.0.0/12, 250 to a /16

  addrplan.py 12      prints 10.16.1   (the team's first three octets)
"""
import ipaddress, sys

LEGACY = 10                          # teams with the original 10.0.x addresses
SUPERNET = ipaddress.ip_network("10.16.0.0/12")
PER_BLOCK = 250


def prefix(k):
    """First three octets of team k's /24."""
    if k < 1: raise ValueError("teams start at 1")
    if k <= LEGACY: return "10.0.%d" % (9 + k)
    i = k - LEGACY - 1
    return "10.%d.%d" % (16 + i // PER_BLOCK, i % PER_BLOCK)


def cidr(k): return prefix(k) + ".0/24"


def network(k): return ipaddress.ip_network(cidr(k))


VPN_BASE = int(ipaddress.ip_address("10.208.0.0"))


def vpn_pool(k):
    """Team k's VPN /26: team 1 keeps 10.200.0.0/26; team k >= 2 is the (k-2)th /26 of 10.208.0.0/12 (64 addresses each, 16384 teams)."""
    if k == 1: return ipaddress.ip_network("10.200.0.0/26")
    return ipaddress.ip_network((ipaddress.ip_address(VPN_BASE + (k - 2) * 64), 26))


def range_cidrs(n):
    """What counts as 'the range' for n teams: the VPC's /16 and, past 10 teams, the blue supernet."""
    return ["10.0.0.0/16"] + ([str(SUPERNET)] if n > LEGACY else [])


def in_range(addr, n=10**6):
    a = ipaddress.ip_address(addr)
    return any(a in ipaddress.ip_network(c) for c in range_cidrs(n))


if __name__ == "__main__":
    print(prefix(int(sys.argv[1])))
