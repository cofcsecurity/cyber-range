# Box brokenness

Real servers are not handed over clean. The `BOX_BROKENNESS` setting (off, light, medium, heavy) gives every Blue Linux box a few ordinary admin
snags at the end of the build, so Blue has to look before it patches, as with the missing nmap.

| Level | Snags per box |
|-------|---------------|
| off | none (the default) |
| light | 1 |
| medium | 2 |
| heavy | 4 |

A team with fewer boxes per person than a full network (load under 0.8, shown as Easy) gets one fewer per box; a loaded team (over 1.25, Hard) one more.

Examples of what a snag looks like: a package list that is empty, a held or excluded package, a dead extra repository, a pip index that is not there,
a mirror name that points at the box itself, a package-manager proxy nothing answers on, a missing locale, a wrong time zone, a PATH without the sbin
directories. Both Debian/Ubuntu (apt) and Amazon Linux (dnf/yum) boxes have their own forms.

What it never does: touch a scored service, the SSM agent, the gold recovery path, the coach and capture services, Red's tooling, or Blue's own
access (sshd, users, sudo, network). Every snag can be fixed by a Blue admin login with sudo. Nothing is fixed, cached or hinted in advance; there is
no fix script, no local mirror and no hint on a box, in the packet or in Discord.

Organizers: the exact snags and their fixes are in [organizers/answer-keys.md](organizers/answer-keys.md). The build log prints the set applied to each box.
