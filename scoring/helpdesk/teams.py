"""Blue teams for the help desk (docs/multi-team.md). HD_TEAMS ("1:10.0.10:full,2:10.0.11:mini") comes from
/etc/helpdesk.env. Team 1's login is `blueteam` and its scoring team is `Blue`, as always; team k is `blueteam<k>` / `Blue<k>`.
With HD_TEAMS unset there is one full team on 10.0.10: nothing changes."""
import os

OCTET = {"dns": 5, "web": 10, "mysql": 20, "samba": 30, "mail": 40, "mongo": 80, "ws1": 15, "ws2": 25, "fs": 50, "dc": 60}
MISSING = {"mini": {"samba", "dc", "fs", "ws1", "ws2"}, "standard": {"fs", "ws2"}, "full": set()}


def _parse():
    t = {}
    for part in (os.environ.get("HD_TEAMS") or "1:10.0.10:full").split(","):
        f = (part.strip().split(":") + ["", "10.0.10", "full"])[:3] if part.strip() else None
        if f and f[0].isdigit():
            t[int(f[0])] = (f[1] or "10.0.10", f[2] or "full")
    return t or {1: ("10.0.10", "full")}


TEAMS = _parse()


def team_no(login):
    """blueteam -> 1, blueteam2 -> 2; anything else (a named login's team is already resolved) -> 1."""
    s = (login or "")[len("blueteam"):] if (login or "").startswith("blueteam") else ""
    return int(s) if s.isdigit() and int(s) in TEAMS else 1


def logins():
    return tuple("blueteam" if n == 1 else "blueteam%d" % n for n in sorted(TEAMS))


def scoring_team(login):
    n = team_no(login)
    return "Blue" if n == 1 else "Blue%d" % n


def has_box(box, login):
    return box not in MISSING.get(TEAMS[team_no(login)][1], set())


def ip_of(box, login):
    return "%s.%d" % (TEAMS[team_no(login)][0], OCTET[box])
