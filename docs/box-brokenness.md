# Box brokenness

Real servers are not handed over clean. The `BOX_BROKENNESS` setting (off, light, medium, heavy) gives every Blue Linux box a few ordinary admin
snags at the end of the build, so Blue has to look around before it patches, as with the missing nmap.

| Level | Snags per box |
|-------|---------------|
| off | none (the default) |
| light | 1 |
| medium | 2 |
| heavy | 4 |

A team with fewer boxes per person than a full network (load under 0.8, shown as Easy) gets one fewer per box; a loaded team (over 1.25, Hard) one more.

What it never does: touch a scored service, the SSM agent, the gold recovery path, the coach and capture services, Red's tooling, or Blue's own
access (sshd, users, sudo, network). Every snag can be fixed by a Blue admin login with sudo. Nothing is fixed, cached or hinted in advance: no fix
script, no pre-staged packages, and no hint on a box, in the packet or in Discord.

Organizers: what each snag is, which boxes get which, and the fixes are in the organizer-only answer key (`docs/organizers/answer-keys.md`). The build
log prints the set applied to each box.
