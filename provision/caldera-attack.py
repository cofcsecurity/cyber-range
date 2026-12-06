#!/usr/bin/env python3
"""Launch automated Caldera attack operations against the blue agents.

  attack.py --next              run the next adversary in CALDERA_ADVERSARIES
                                (round-robin; used by the systemd timer)
  attack.py Discovery Hunter    run exactly these stockpile adversaries
  attack.py --list              list adversaries / agents / recent operations
  attack.py --wait N Name       like the named form, but if an operation is
                                still running, retry every 30 s for up to N min
                                (runsheet operations use this so a slow one
                                does not make the next one vanish)

Skips (exit 0) when no agent of the target group is alive or an operation is
still running, so a slow operation is never stacked on top of itself.
Config comes from the environment (see /etc/caldera-attack.env).
"""
import calendar
import json
import os
import sys
import time
import urllib.request

URL = os.environ.get("CALDERA_URL", "http://127.0.0.1:8888").rstrip("/")
KEY = os.environ.get("CALDERA_API_KEY", "")
GROUP = os.environ.get("CALDERA_AGENT_GROUP", "prod")
ADVERSARIES = [a.strip() for a in os.environ.get("CALDERA_ADVERSARIES", "Discovery").split(",") if a.strip()]
PLANNER = os.environ.get("CALDERA_PLANNER", "atomic")
SOURCE = os.environ.get("CALDERA_SOURCE", "basic")
STATE = os.environ.get("CALDERA_ATTACK_STATE", "/var/lib/caldera-attack/state.json")
ALIVE_SECONDS = 180  # an agent that beaconed within this window counts as alive
BUSY = {"running", "paused", "run_one_link"}


def api(method, path, body=None):
    req = urllib.request.Request(URL + "/api/v2/" + path, method=method,
                                 data=None if body is None else json.dumps(body).encode(),
                                 headers={"KEY": KEY, "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)


def by_name(items, name, idkey="id"):
    for i in items:
        if i.get("name", "").lower() == name.lower():
            return i[idkey]
    return None


def alive_agents():
    now = time.time()
    out = []
    for a in api("GET", "agents"):
        if a.get("group") != GROUP:
            continue
        try:
            seen = calendar.timegm(time.strptime(a["last_seen"][:19], "%Y-%m-%dT%H:%M:%S"))
        except Exception:
            continue
        if now - seen < ALIVE_SECONDS:
            out.append(a)
    return out


def next_names():
    """Rotation order starting at the saved position; the caller stops at the first that launches."""
    try:
        n = json.load(open(STATE)).get("n", 0)
    except Exception:
        n = 0
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    json.dump({"n": n + 1}, open(STATE, "w"))
    return [ADVERSARIES[(n + i) % len(ADVERSARIES)] for i in range(len(ADVERSARIES))]


def launch(name):
    adv = by_name(api("GET", "adversaries"), name, "adversary_id")
    if not adv:
        print("attack: adversary %r not found; skipping" % name)
        return 1
    planner, source = by_name(api("GET", "planners"), PLANNER), by_name(api("GET", "sources"), SOURCE)
    if not planner or not source:
        print("attack: planner %r or source %r not found" % (PLANNER, SOURCE))
        return 1
    op = api("POST", "operations", {
        "name": "auto-%s-%s" % (name.lower().replace(" ", "-"), time.strftime("%m%d-%H%M")),
        "adversary": {"adversary_id": adv}, "planner": {"id": planner}, "source": {"id": source},
        "group": GROUP, "state": "running", "autonomous": 1, "auto_close": True,
        "jitter": "2/8", "visibility": 51, "obfuscator": "plain-text"})
    print("attack: started %s (%s) id=%s" % (op.get("name"), name, op.get("id")))
    return 0


def main(argv):
    if "--list" in argv:
        print("adversaries:", ", ".join(sorted(a["name"] for a in api("GET", "adversaries"))))
        print("agents:", [(a["paw"], a.get("host"), a.get("group")) for a in api("GET", "agents")])
        for o in api("GET", "operations")[-5:]:
            print("operation:", o.get("name"), o.get("state"))
        return 0
    wait_min = 0
    if "--wait" in argv:
        i = argv.index("--wait")
        try:
            wait_min = int(argv[i + 1])
        except (IndexError, ValueError):
            print("attack: --wait needs a number of minutes")
            return 2
        argv = argv[:i] + argv[i + 2:]
    deadline = time.time() + wait_min * 60
    while any(o.get("state") in BUSY for o in api("GET", "operations")):
        if time.time() >= deadline:
            print("attack: an operation is still running; skipping this round")
            return 0
        time.sleep(30)
    agents = alive_agents()
    if not agents:
        print("attack: no live agents in group %r; skipping" % GROUP)
        return 0
    if "--next" in argv:  # an unknown adversary name is skipped, the next one in the rotation runs instead
        return 0 if any(launch(n) == 0 for n in next_names()) else 1
    names = [a for a in argv if not a.startswith("--")]
    if not names:
        print(__doc__)
        return 2
    rc = 0
    for n in names:
        rc |= launch(n)
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
