#!/usr/bin/env python3
"""Spectator overview: spoiler control. What spectators must never see (planted secrets, answer-key
wording, passwords), from /etc/overview/never-show.txt. scoring/deploy.sh writes that file from the
setup's and each scenario's spectator-never-show.txt plus the secrets the build knows. See
docs/spectator-plan.md, stage 1.

One rule per line ("#" starts a comment):
    text: <words>     any occurrence becomes [hidden], case ignored (a bare line means the same)
    re: <regex>       the same, for a regular expression
    event: <regex>    an event whose text matches is dropped entirely
    field: <key>      that key is removed wherever it appears
    nosnap: <box id>  never take a picture of that box

The collector scrubs everything it writes and the web app scrubs everything it serves again, so one
missed path is not enough to leak.
"""
import os, re

FILE = os.environ.get("OVERVIEW_NEVER_SHOW", "/etc/overview/never-show.txt")
HIDDEN = "[hidden]"


class Rules:
    def __init__(self, text=""):
        self.patterns, self.events, self.fields, self.nosnap = [], [], set(), set()
        for raw in text.splitlines():
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            kind, sep, val = line.partition(":")
            kind, val = kind.strip().lower(), val.strip()
            if not sep or kind not in ("text", "re", "event", "field", "nosnap"):
                kind, val = "text", line
            if not val:
                continue
            try:
                if kind == "text" and len(val) >= 3:      # shorter words would hide half the page
                    self.patterns.append(re.compile(re.escape(val), re.I))
                elif kind == "re":
                    self.patterns.append(re.compile(val))
                elif kind == "event":
                    self.events.append(re.compile(val))
            except re.error:
                continue          # a bad pattern is skipped, not fatal: the rest still apply
            if kind == "field":
                self.fields.add(val)
            elif kind == "nosnap":
                self.nosnap.add(val)

    def __bool__(self):
        return bool(self.patterns or self.events or self.fields or self.nosnap)

    def text(self, s):
        for p in self.patterns:
            s = p.sub(HIDDEN, s)
        return s

    def drop_event(self, e):
        t = e.get("text", "") if isinstance(e, dict) else ""
        return any(p.search(t) for p in self.events)

    def scrub(self, obj):
        """A copy of obj with hidden fields removed, hidden words replaced and matching events dropped."""
        if isinstance(obj, str):
            return self.text(obj)
        if isinstance(obj, list):
            return [self.scrub(x) for x in obj if not (isinstance(x, dict) and "text" in x and "kind" in x and self.drop_event(x))]
        if isinstance(obj, dict):
            return {self.text(k) if isinstance(k, str) else k: self.scrub(v) for k, v in obj.items() if k not in self.fields}
        return obj


_cache = {"mtime": None, "rules": Rules()}


def load(path=None):
    """The rules, re-read when the file changes. A missing file means no rules."""
    path = path or FILE
    try:
        m = os.stat(path).st_mtime
    except OSError:
        _cache.update(mtime=None, rules=Rules())
        return _cache["rules"]
    if m != _cache["mtime"]:
        try:
            _cache.update(mtime=m, rules=Rules(open(path).read()))
        except OSError:
            pass
    return _cache["rules"]
