#!/usr/bin/env python3
"""Write the DEPLOYED copy of the guard or of a sample, with this box's names and without the giveaways (organizer laptop only).

  stage-implant.py names  --team T --box B --scenario SC          shell assignments for scripts/implant-lib.sh
  stage-implant.py guard  --team T --box B --scenario SC --in sim/guard.py --out FILE
  stage-implant.py sample --team T --box B --scenario SC --in sample.py --out FILE
  stage-implant.py guard-ps1 | ps --team T --box B --scenario SC --in FILE.ps1 --out FILE [--json]    Windows: the PowerShell guard, or a scenario script

The seed is read from .range-implant-seed (made on first use, 600, git-ignored). The repo's sim/guard.py and the scenario sources stay
readable and unchanged; the staged copy has the same logic with: no docstrings or comments, this box's paths (flag, env, manifest dir,
journal, marker, shared guard), and this box's names for the identifiers a sample uses on the guard (sim/implant_names.py API). The
output is checked: it still parses, and it holds none of the strings that would name the whole set (GIVEAWAYS). Exit 1 if it does.
"""
import argparse, ast, json, os, re, secrets, shlex, sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(REPO, "sim"))
import implant_names  # noqa: E402

GIVEAWAYS = ("range-implants", "range_implants", "planted range", "Containment guard", "scenario-stop", "sim/guard", "cyber-range", "guard.py",
             "guard.env", "Guard.ps1", "RRE")
OLD = {  # the repo's paths -> the key of this box's name
    "/etc/range-implants/blue-supernet": "marker", "/etc/range-implants/STOP": "flag", "/etc/range-implants/guard.env": "env",
    "/etc/range-implants/manifest.d": "manifest_dir", "/var/lib/range-implants/journal": "journal",
    "/usr/local/lib/range-implants/guard.py": "shared_guard",
}


def seed(path=None):
    path = path or os.environ.get("IMPLANT_SEED_FILE") or os.path.join(REPO, ".range-implant-seed")
    if not os.path.exists(path):
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w") as f: f.write(secrets.token_hex(24) + "\n")
    return open(path).read().strip()


def sh_names(n):
    out = []
    for k in implant_names.KEYS:
        if k != "api": out.append("IMPL_%s=%s" % (k.upper(), n[k]))
    for k, v in win_names(n).items(): out.append("IMPL_WIN_%s=%s" % (k.upper(), shlex.quote(v)))
    return "\n".join(out)


class Stage(ast.NodeTransformer):
    def __init__(self, n, kind):
        self.n, self.kind, self.api = n, kind, n["api"]

    def _doc(self, node):
        if node.body and isinstance(node.body[0], ast.Expr) and isinstance(getattr(node.body[0], "value", None), ast.Constant) \
                and isinstance(node.body[0].value.value, str):
            node.body = node.body[1:] or [ast.Pass()]
        return node

    def visit_Module(self, node):
        self._doc(node); return self.generic_visit(node)

    def visit_FunctionDef(self, node):
        self._doc(node)
        if self.kind == "guard" and node.name in self.api: node.name = self.api[node.name]
        return self.generic_visit(node)
    visit_AsyncFunctionDef = visit_FunctionDef

    def visit_ClassDef(self, node):
        self._doc(node); return self.generic_visit(node)

    def visit_arg(self, node):
        if self.kind == "guard" and node.arg in self.api: node.arg = self.api[node.arg]
        return node

    def visit_Name(self, node):
        if self.kind == "guard" and node.id in self.api: node.id = self.api[node.id]
        elif self.kind == "sample" and node.id == "guard": node.id = self.n["lib_mod"]
        return node

    def visit_Attribute(self, node):
        self.generic_visit(node)
        if self.kind == "sample" and isinstance(node.value, ast.Name) and node.value.id == self.n["lib_mod"] and node.attr in self.api:
            node.attr = self.api[node.attr]
        return node

    def visit_keyword(self, node):
        self.generic_visit(node)
        if node.arg in self.api and node.arg.islower(): node.arg = self.api[node.arg]
        return node

    def visit_Import(self, node):
        for a in node.names:
            if self.kind == "sample" and a.name == "guard": a.name, a.asname = self.n["lib_mod"], None
        return node

    def visit_Constant(self, node):
        if isinstance(node.value, str):
            v = node.value
            for old in sorted(OLD, key=len, reverse=True): v = v.replace(old, self.n[OLD[old]])
            v = re.sub(re.escape(self.n["manifest_dir"]) + r"/tier-\d+\.conf", self.n["manifest_dir"] + "/" + self.n["manifest_file"], v)
            v = v.replace("guard.env", os.path.basename(self.n["env"])).replace("guard.py", os.path.basename(self.n["shared_guard"]))
            v = re.sub(r"\bguard: ", self.n["lib_mod"] + ": ", v)
            node.value = v
        return node


def stage(src, n, kind):
    tree = Stage(n, kind).visit(ast.parse(src))
    ast.fix_missing_locations(tree)
    out = ast.unparse(tree) + "\n"
    bad = [g for g in GIVEAWAYS if g in out]
    if bad: raise SystemExit("stage-implant: the staged %s still holds %s; fix the source or the rewrite" % (kind, bad))
    ast.parse(out)
    return out


# ---- Windows (PowerShell) ----------------------------------------------------------------------------------------------------------------
WIN_OLD = ["blue-supernet", "STOP", "guard.env", "manifest.d", "journal"]


def win_names(n):
    """Windows paths for one box, derived from the Linux names: one directory under C:\\ProgramData, files named from the same key."""
    b = lambda k: os.path.basename(n[k])
    d = "C:\\ProgramData\\" + b("etc")
    return {"dir": d, "marker": d + "\\" + b("marker"), "flag": d + "\\" + b("flag"), "env": d + "\\" + b("env"),
            "manifest_dir": d + "\\" + b("manifest_dir"), "journal": d + "\\" + b("journal"),
            "guard": d + "\\" + b("shared_guard") + ".ps1", "alias": "".join(w.capitalize() for w in re.split(r"\W+", n["lib_mod"]) if w)}


def ps_strip(src, deep=False):
    """Drop PowerShell comments (# to end of line, <# ... #>) outside strings and here-strings; blank lines go too. Never touches code."""
    out, i, n, line_start = [], 0, len(src), True
    while i < n:
        c = src[i]
        if src.startswith("<#", i):
            j = src.find("#>", i + 2); i = n if j < 0 else j + 2; continue
        if c == "#" and (i == 0 or src[i - 1] in " \t\n;({,|="):
            j = src.find("\n", i); i = n if j < 0 else j; continue
        if c == "@" and i + 1 < n and src[i + 1] in "'\"" and src[i + 2:i + 3] in ("\n", "\r"):
            q = src[i + 1]; j = src.find("\n" + q + "@", i); j = n if j < 0 else j + 3
            blk = src[i:j]
            if q == "'" and deep:   # a script carried as a literal (the scenario scripts write their payloads this way): strip it too
                head = blk[:3]; body = blk[3:-3]; blk = head + ps_strip(body, True).rstrip("\n") + blk[-3:]
            out.append(blk); i = j; continue
        if c in "'\"":
            j = i + 1
            while j < n:
                if src[j] == "`" and c == '"': j += 2; continue
                if src[j] == c:
                    if j + 1 < n and src[j + 1] == c: j += 2; continue
                    break
                j += 1
            out.append(src[i:j + 1]); i = j + 1; continue
        out.append(c); i += 1
    lines = [l.rstrip() for l in "".join(out).split("\n")]
    return "\n".join(l for l in lines if l.strip()) + "\n"


def stage_ps(src, n, kind):
    w = win_names(n); alias = w["alias"]
    for old in WIN_OLD:
        new = {"blue-supernet": w["marker"], "STOP": w["flag"], "guard.env": w["env"], "manifest.d": w["manifest_dir"], "journal": w["journal"]}[old]
        src = src.replace("C:\\ProgramData\\range-implants\\" + old, new)
    src = src.replace("C:\\ProgramData\\range-implants", w["dir"]).replace("Guard.ps1", alias + ".ps1").replace("guard.env", os.path.basename(w["env"]))
    src = src.replace("manifest.d", os.path.basename(w["manifest_dir"])).replace("guard: ", alias + ": ")
    src = re.sub(r"Guard(?=[A-Z])|(?<=[a-z-])Guard\b|\$script:Guard", lambda m: m.group(0).replace("Guard", alias), src) if kind == "guard-ps1" else src
    out = ps_strip(src, kind == "ps")
    bad = [g for g in GIVEAWAYS if g in out]
    if bad: raise SystemExit("stage-implant: the staged %s still holds %s; fix the source or the rewrite" % (kind, bad))
    return out


def win_all(teams, scenarios, seed_file=None):
    """Stage every Windows scenario script that names the guard's directory, once per team, into .range-staged/ (read by windows-accounts.tf)."""
    if not teams: raise SystemExit("stage-implant: no teams given (--teams is empty)")
    sd = seed(seed_file); count = 0
    for sc in scenarios:
        d = os.path.join(REPO, "setups", "acme", "scenarios", sc, "windows")
        if not os.path.isdir(d): continue
        for f in sorted(os.listdir(d)):
            src = open(os.path.join(d, f)).read()
            if "range-implants" not in src: continue
            for t in teams:
                out = stage_ps(src, implant_names.names(sd, t, f[:-4], sc), "ps")
                dst = os.path.join(REPO, ".range-staged", "team-" + t, sc); os.makedirs(dst, exist_ok=True)
                fd = os.open(os.path.join(dst, f), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
                with os.fdopen(fd, "w") as fh: fh.write(out)
                count += 1
    print("staged %d Windows script(s)" % count)


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("what", choices=("names", "guard", "sample", "guard-ps1", "ps", "win-all"))
    ap.add_argument("--team", default="1"); ap.add_argument("--box"); ap.add_argument("--teams", default=""); ap.add_argument("--scenarios", default=""); ap.add_argument("--scenario")
    ap.add_argument("--in", dest="inp"); ap.add_argument("--out"); ap.add_argument("--seed-file"); ap.add_argument("--json", action="store_true")
    a = ap.parse_args(argv)
    if a.what == "win-all": return win_all(a.teams.split(), a.scenarios.split(), a.seed_file)
    if not (a.box and a.scenario): ap.error("--box and --scenario are needed")
    n = implant_names.names(seed(a.seed_file), a.team, a.box, a.scenario)
    if a.what == "names":
        print(sh_names(n)); return
    if a.what in ("guard-ps1", "ps"):
        out = stage_ps(open(a.inp).read(), n, a.what)
        if a.json: print(json.dumps({"src": out})); return
    else:
        out = stage(open(a.inp).read(), n, a.what)
    fd = os.open(a.out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o644)
    with os.fdopen(fd, "w") as f: f.write(out)


if __name__ == "__main__":
    main()
