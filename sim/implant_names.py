"""Names for the deployed guard and its files, one set per box (and per scenario where a scenario has its own copy).

Run on the organizer's laptop only (never shipped to a box). Everything is derived from a seed that stays on the laptop
(.range-implant-seed) plus team, box and scenario, so a re-run gives the same names, and nothing is common across boxes or teams:
a search for one box's guard finds no other. The words are ordinary admin-looking names; the scenario's own story words are used
for the sample's wrapper and module (see STORY). The repo's sim/guard.py keeps its readable names; stage-implant.py writes the
deployed copy with these names.

  names(seed, team, box, scenario) -> dict   (see KEYS)
"""
import hashlib

WORDS = ("apt hooks sysstat cron tmpfiles udev dbus pam rsyslog chrony irqbalance logrotate netplan snap fwupd cups avahi acpi "
         "motd update unattended man locale kbd console fontconfig ldconfig alternatives mime xdg gnome systemd resolv polkit "
         "packagekit ubuntu landscape ntp ssh sudo bash vim git perl python openssl ca certs dpkg debconf bind iptables nftables "
         "ufw plymouth grub initramfs modprobe sysctl limits security profile skel network").split()
TAILS = ("local", "extra", "aux", "tools", "helpers", "stage")
# per-scenario story words for the sample's own wrapper script and guard module name: (wrapper, module)
STORY = {
    "tier-2": (("kwh-ctl", "kwh-run", "kwctl", "kw-admin"), ("kwlib", "kwutil", "kwcore", "kwtools")),
    "tier-4": (("redis-fix", "mailctl", "rds-admin", "mq-ctl"), ("rdlib", "mqutil", "mqcore", "rdtools")),
    "tier-6": (("db-sync", "apt-ctl", "arch-ctl", "sync-admin"), ("dbutil", "synclib", "arlib", "aptutil")),
    "tier-7": (("fsctl", "share-ctl", "smbctl", "vol-admin"), ("vollib", "fsutil", "shlib", "smbutil")),
    "tier-8": (("mailflow", "mta-ctl", "pfctl", "queue-ctl"), ("mtalib", "pfutil", "mqlib", "qutil")),
    "tier-9": (("dnsmetrics", "dnsctl", "resolvctl", "zonectl"), ("dnslib", "zlib2", "rslib", "dmutil")),
    "tier-10": (("dcctl", "ldapctl", "krbctl", "adctl"), ("dclib", "ldaplib", "krblib", "adutil")),
}
GENERIC_STORY = (("svcctl", "unitctl", "svc-admin", "opsctl"), ("svclib", "unitlib", "opslib", "svcutil"))
# the identifiers a sample uses on the guard module, renamed per box so no identifier is common to all deployed copies
API = ("check", "poll", "env_required", "disrupt", "lateral_ok", "clock", "fired", "rehit_deadline", "STOP_FLAG", "GUARD_ENV_PATH",
       "stop_flag", "dest_allow")
API_LOWER = ("verify", "confirm", "ensure", "gate", "vet", "audit", "probe", "cycle", "tick", "beat", "pulse", "watch", "need", "require",
             "lookup", "fetch_env", "act", "apply_step", "run_step", "peer_ok", "hop_ok", "reach_ok", "epoch", "sched_time", "timer_for", "due",
             "triggered", "ready", "armed", "next_hit", "retry_at", "hit_after", "halt", "allow_to", "targets", "peers_ok", "settle", "sweep")
API_UPPER = ("HALT_FILE", "QUIT_FILE", "STATE_FLAG", "OFF_PATH", "LOCK_FILE", "CONF_PATH", "ENV_FILE", "SETTINGS_PATH", "TOGGLE_FILE", "BRAKE_PATH")
KEYS = ("etc", "var", "group", "flag", "env", "manifest_dir", "journal", "marker", "shared_dir", "shared_guard", "sudoers",
        "lib_mod", "manifest_file", "api")


def _h(*parts):
    return hashlib.sha256("|".join(str(p) for p in parts).encode()).digest()


def _word3(d, i):
    a, b, c = d[i] % len(WORDS), d[i + 1] % len(WORDS), d[i + 2] % len(TAILS)
    if a == b: b = (b + 1) % len(WORDS)
    return "%s-%s-%s" % (WORDS[a], WORDS[b], TAILS[c])


def names(seed, team, box, scenario):
    d = _h(seed, team, box, "box")                    # per box: everything the scenarios on that box share
    s = _h(seed, team, box, scenario, "scenario")     # per box and scenario: the sample's own copy
    base = _word3(d, 0)
    etc, var = "/etc/" + base, "/var/lib/" + _word3(d, 3)
    shared = "/usr/local/lib/" + _word3(d, 6)
    wrappers, mods = STORY.get(scenario, GENERIC_STORY)
    # the API mapping: every identifier gets its own word and a short hex tail, different on every box and scenario
    api, used = {}, set()
    for k, name in enumerate(API):
        pool = API_UPPER if name.isupper() else API_LOWER
        order = sorted(range(len(pool)), key=lambda i: _h(seed, team, box, scenario, "api", name, i))
        w = next(pool[i] for i in order if pool[i] not in used); used.add(w)
        tail = _h(seed, team, box, scenario, "tail", name)[:1].hex()
        api[name] = "%s_%s" % (w, tail) if not name.isupper() else "%s_%s" % (w, tail.upper())
    return {
        "etc": etc, "var": var, "group": base.rsplit("-", 1)[0],
        "flag": "%s/%s.%s" % (etc, WORDS[d[9] % len(WORDS)], "lock"), "env": "%s/%s.conf" % (etc, WORDS[d[10] % len(WORDS)]),
        "manifest_dir": "%s/%s.d" % (etc, WORDS[d[11] % len(WORDS)]), "journal": "%s/%s.log" % (var, WORDS[d[12] % len(WORDS)]),
        "marker": "%s/%s.list" % (etc, WORDS[d[13] % len(WORDS)]),
        "shared_dir": shared, "shared_guard": "%s/%s_%s.py" % (shared, WORDS[d[14] % len(WORDS)], d[15:17].hex()),
        "sudoers": "%s-%s" % (wrappers[d[17] % len(wrappers)], d[18:20].hex()),
        "lib_mod": "%s_%s" % (mods[s[0] % len(mods)], s[1:3].hex()),
        "manifest_file": "%s-%s.conf" % (WORDS[s[4] % len(WORDS)], s[5:7].hex()),
        "api": api,
    }
