#!/usr/bin/env python3
"""Render competition.yaml.tmpl for the Blue teams (docs/multi-team.md).

The template holds one Blue team on 10.0.10.x. This writes it to stdout with one Blue team per entry of the team list:
team 1 is "Blue" (scoreboard login blueuser1), team k is "Blue<k>" (blueuser<k>), each with only the services its network
has (a mini network has no Samba, file server, AD or workstations), its own addresses and its own service passwords.
The __RANGE_*__ tokens are filled from each team's range.env here; only __WHITE_PASSWORD__, __RED_PASSWORD__ and
__BLUE_PASSWORD__ (team 1) / __BLUE_PASSWORD_<k>__ are left for deploy.sh to fill on the scoring box.

  render-competition.py competition.yaml.tmpl "<id>:<prefix>:<network>:<range.env path>" ...
With one full team the output equals the template with its tokens filled, nothing else changed.
"""
import re, sys

NET = {  # octet -> which networks have the box
    "30": ("full", "standard"), "50": ("full",), "60": ("full", "standard"), "15": ("full", "standard"), "25": ("full",),
}


def env_of(path):
    d = {}
    for line in open(path):
        m = re.match(r"^([A-Z_0-9]+)=(.*)$", line.rstrip("\n"))
        if m: d[m.group(1)] = m.group(2)
    return d


def main():
    tmpl = open(sys.argv[1]).read()
    teams = [a.split(":", 3) for a in sys.argv[2:]] or [["1", "10.0.10", "full", ""]]
    m = re.search(r"^- name: Blue\n.*?(?=^# No red-team flags)", tmpl, re.S | re.M)
    head, block, tail = tmpl[:m.start()], m.group(0), tmpl[m.end():]
    ent = re.split(r"(?m)^(?=  - name: range-)", block)  # [team header + services:, service, service ...]
    top, services = ent[0], ent[1:]
    out = [head]
    for tid, prefix, network, envpath in teams:
        env = env_of(envpath) if envpath else {}
        t = top
        if tid != "1":
            t = t.replace("- name: Blue\n", "- name: Blue%s\n" % tid).replace("blueuser1", "blueuser%s" % tid).replace("__BLUE_PASSWORD__", "__BLUE_PASSWORD_%s__" % tid)
        body = t
        for s in services:
            host = re.search(r"host: 10\.0\.10\.(\d+)", s).group(1)
            if host in NET and network not in NET[host]: continue
            body += s
        body = body.replace("10.0.10.", prefix + ".").replace("IP-10-0-10-", "IP-" + prefix.replace(".", "-") + "-")
        if envpath:
            for k, v in env.items(): body = body.replace("__%s__" % k, v)
        out.append(body)
    out.append(tail)
    sys.stdout.write("".join(out))


main()
