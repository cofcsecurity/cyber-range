#!/usr/bin/env python3
"""Scoring load model for N Blue teams: how many checks a round holds, how many workers it needs, how long a round must be.

  scoring_load.py <competition.yaml>            workers and round time for the services in that file
  scoring_load.py --teams 300 --services 6      the same from counts (no file)

A round runs every check of every team once. One worker runs THREADS checks at a time and a check takes about AVG_SEC
(a stuck one is cut at TIMEOUT_SEC). Workers are sized so a round fits ROUND_SEC with HEADROOM spare; if even MAX_WORKERS
cannot, the round is lengthened (in 30 s steps) instead of dropping checks. Nothing here depends on a team count.
Prints shell assignments (WORKER_REPLICAS, ROUND_SEC, CHECKS) for deploy.sh. All numbers are models until a live run
measures them (docs/scale-plan.md).
"""
import argparse
import math
import re
import sys

AVG_SEC, TIMEOUT_SEC, THREADS, ROUND_SEC, HEADROOM, MAX_WORKERS = 3.0, 20.0, 4, 60, 0.6, 12


def plan(checks, avg=AVG_SEC, threads=THREADS, round_sec=ROUND_SEC, headroom=HEADROOM, max_workers=MAX_WORKERS):
    """-> (workers, round_sec) for this many checks per round"""
    if checks <= 0:
        return 1, round_sec
    need = checks * avg / (round_sec * threads * headroom)
    workers = max(1, math.ceil(need))
    if workers <= max_workers:
        return workers, round_sec
    # at the worker cap: stretch the round until the cap fits, in 30 s steps
    secs = checks * avg / (max_workers * threads * headroom)
    return max_workers, int(math.ceil(secs / 30.0) * 30)


def count_checks(path):
    """one check per service per Blue team: the `- name: range-*` service entries under each Blue* team"""
    text = open(path).read()
    n, team = 0, None
    for line in text.splitlines():
        m = re.match(r"^- name: (\S+)", line)
        if m:
            team = m.group(1)
        elif re.match(r"^  - name: range-", line) and team and team.startswith("Blue"):
            n += 1
    return n


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("file", nargs="?")
    ap.add_argument("--teams", type=int)
    ap.add_argument("--services", type=int, default=6)
    ap.add_argument("--max-workers", type=int, default=MAX_WORKERS)
    a = ap.parse_args(argv)
    checks = a.teams * a.services if a.teams is not None else count_checks(a.file) if a.file else 0
    w, r = plan(checks, max_workers=a.max_workers)
    print("CHECKS=%d\nWORKER_REPLICAS=%d\nROUND_SEC=%d" % (checks, w, r))


if __name__ == "__main__":
    main()
