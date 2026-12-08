#!/usr/bin/env python3
"""Make each extra Blue team its own view of the repo (docs/multi-team.md).

Team 1 is the repo itself. For team k >= 2 this writes .teams/team-<k>/ (git-ignored), laid out like a repo root so every
script and Terraform can be pointed at it unchanged:

  setups/acme/users.csv     the same roster, every password new (no credential repeats across boxes or teams)
  setups/acme/scenarios/    the scenarios with the team's address prefix and the replaced passwords written in
  provision/range.env       new scored-service passwords (database, Samba, mail, MySQL root)
  everything else           symlinks back to the repo

Usage: scripts/range-teams.py "<blue_teams spec>"      e.g. "4:mini,4:full"      (spec empty or one team: nothing to do)
Re-running keeps the passwords already made for a team (so a re-provision does not change them) unless --fresh.
"""
import csv, os, re, secrets, shutil, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import addrplan

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SETUP = os.environ.get("RANGE_SETUP", "acme")
BLUE_LOGIN = re.compile(r"^(t[0-9]+)?blue[0-9]+$")   # a Blue player's jump box login (the VPN config names)
WORDS = """amber anchor aspen badger bamboo beacon birch bison cactus cedar cobalt comet coral cosmos crimson dahlia delta ember falcon fern
flint forest garnet glacier granite harbor hazel indigo ivory jasper juniper kestrel lagoon lantern lotus magnet maple meadow mesa nebula
oasis onyx orchid otter pebble pewter pine quartz raven ridge saffron sequoia sparrow summit thistle topaz tundra velvet willow zephyr""".split()


def new_password(used):
    while True:
        pw = secrets.choice(WORDS).capitalize() + secrets.choice(WORDS) + str(secrets.randbelow(9000) + 1000)
        if pw not in used:
            used.add(pw); return pw


def link_farm(src, dst, skip=()):
    os.makedirs(dst, exist_ok=True)
    for n in os.listdir(src):
        if n in skip or n in (".git", ".teams", ".terraform", "terraform.tfstate", "terraform.tfstate.backup"): continue
        d = os.path.join(dst, n)
        if os.path.lexists(d): os.remove(d) if os.path.islink(d) else shutil.rmtree(d)
        os.symlink(os.path.join(src, n), d)


def parse(spec):
    specs = [s.strip() for s in (spec or "8:full").split(",") if s.strip()]
    prefixes = ["10.0.10"] + [addrplan.prefix(k) for k in range(2, len(specs) + 1)]
    return specs, prefixes


def main():
    fresh = "--fresh" in sys.argv
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    specs, prefixes = parse(args[0] if args else "")
    base_csv = os.path.join(REPO, "setups", SETUP, "users.csv")
    rows = list(csv.reader(open(base_csv)))
    base_env = open(os.path.join(REPO, "provision", "range.env")).read()
    used = {r[2] for r in rows[1:]}
    scen_src = os.path.join(REPO, "setups", SETUP, "scenarios")
    scen_text = ""
    for dp, _, fs in os.walk(scen_src):
        for f in fs:
            try: scen_text += open(os.path.join(dp, f)).read()
            except (OSError, UnicodeDecodeError): pass
    teams_dir = os.path.join(REPO, ".teams")
    for k in range(2, len(specs) + 1):
        root = os.path.join(teams_dir, "team-%d" % k)
        if fresh and os.path.isdir(root): shutil.rmtree(root)
        os.makedirs(root, exist_ok=True)
        link_farm(REPO, root, skip=("setups", "provision"))
        # setups/<setup>: links, except users.csv and scenarios
        sroot = os.path.join(root, "setups", SETUP)
        link_farm(os.path.join(REPO, "setups"), os.path.join(root, "setups"), skip=(SETUP,))
        link_farm(os.path.join(REPO, "setups", SETUP), sroot, skip=("users.csv", "scenarios"))
        # provision/: links, except range.env
        link_farm(os.path.join(REPO, "provision"), os.path.join(root, "provision"), skip=("range.env",))
        csv_path, env_path, map_path = os.path.join(sroot, "users.csv"), os.path.join(root, "provision", "range.env"), os.path.join(root, ".password-map")
        old = {}
        if os.path.exists(map_path):
            old = dict(l.rstrip("\n").split("\t", 1) for l in open(map_path) if "\t" in l)
        pmap = {}
        out = [rows[0]]
        for r in rows[1:]:
            r = list(r)
            if r[0] == "bastion" and r[1] == "redplayer": continue          # Red is one team: its jump box login is team 1's
            if r[0] == "bastion" and BLUE_LOGIN.match(r[1]): continue       # team 1's player logins; this team gets its own below
            pmap[r[2]] = old.get(r[2]) or new_password(used)
            r[2] = pmap[r[2]]; out.append(r)
        # one jump box login per Blue player, named like the VPN configs (t<k>blue<i>), each with its own password
        people = int((specs[k - 1].partition(":")[0]) or 8)
        tmpl = next((r for r in rows[1:] if r[0] == "bastion" and BLUE_LOGIN.match(r[1])), None)
        note = tmpl[4] if tmpl else "jump box login for one Blue player"
        bast = []
        for i in range(1, people + 1):
            login = "t%dblue%d" % (k, i)
            pmap["bastion:" + login] = old.get("bastion:" + login) or new_password(used)
            bast.append(["bastion", login, pmap["bastion:" + login], "no", note])
        out[1:1] = bast
        with open(csv_path, "w", newline="") as f: csv.writer(f, lineterminator="\n").writerows(out)
        env = base_env
        env = re.sub(r"(?m)^CALDERA_AGENT_GROUP=.*$", "CALDERA_AGENT_GROUP=prod-t%d" % k, env)   # this team's own Caldera group
        for key in ("RANGE_DB_PASSWORD", "RANGE_SMB_PASSWORD", "RANGE_MAIL_PASSWORD", "RANGE_MYSQL_ROOT_PASSWORD"):
            m = re.search(r"^%s=(.*)$" % key, env, re.M)
            if not m: continue
            pmap[m.group(1)] = old.get(m.group(1)) or new_password(used)
            env = env.replace(m.group(0), "%s=%s" % (key, pmap[m.group(1)]))
        open(env_path, "w").write(env)
        os.chmod(env_path, 0o600)
        with open(map_path, "w") as f: f.writelines("%s\t%s\n" % kv for kv in pmap.items())
        os.chmod(map_path, 0o600)
        # scenarios: the team's prefix, and the new passwords wherever a scenario file names an old one
        dst = os.path.join(sroot, "scenarios")
        if os.path.exists(dst): shutil.rmtree(dst)
        shutil.copytree(scen_src, dst, symlinks=True)
        prefix = prefixes[k - 1]
        longest = sorted((o for o in pmap if len(o) > 5 and o in scen_text), key=len, reverse=True)
        for dp, _, fs in os.walk(dst):
            for f in fs:
                p = os.path.join(dp, f)
                if os.path.islink(p): continue
                try: t = open(p).read()
                except (OSError, UnicodeDecodeError): continue
                n = t.replace("10.0.10.", prefix + ".")
                for o in longest: n = n.replace(o, pmap[o])
                if n != t:
                    mode = os.stat(p).st_mode
                    open(p, "w").write(n); os.chmod(p, mode)
        print("team %d: %s  (%s, %d passwords replaced in scenarios)" % (k, os.path.relpath(root, REPO), prefix, len(longest)))


if __name__ == "__main__":
    main()
