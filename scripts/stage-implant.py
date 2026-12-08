#!/usr/bin/env python3
"""Write the DEPLOYED copy of the guard or of a sample, with this box's names and without the giveaways (organizer laptop only).

  stage-implant.py names  --team T --box B --scenario SC          shell assignments for scripts/implant-lib.sh
  stage-implant.py guard  --team T --box B --scenario SC --in sim/guard.py --out FILE
  stage-implant.py sample --team T --box B --scenario SC --in sample.py --out FILE

The seed is read from .range-implant-seed (made on first use, 600, git-ignored). The repo's sim/guard.py and the scenario sources stay
readable and unchanged; the staged copy has the same logic with: no docstrings or comments, this box's paths (flag, env, manifest dir,
journal, marker, shared guard), and this box's names for the identifiers a sample uses on the guard (sim/implant_names.py API). The
output is checked: it still parses, and it holds none of the strings that would name the whole set (GIVEAWAYS). Exit 1 if it does.
"""
import argparse, ast, os, re, secrets, sys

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


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("what", choices=("names", "guard", "sample"))
    ap.add_argument("--team", default="1"); ap.add_argument("--box", required=True); ap.add_argument("--scenario", required=True)
    ap.add_argument("--in", dest="inp"); ap.add_argument("--out"); ap.add_argument("--seed-file")
    a = ap.parse_args(argv)
    n = implant_names.names(seed(a.seed_file), a.team, a.box, a.scenario)
    if a.what == "names":
        print(sh_names(n)); return
    out = stage(open(a.inp).read(), n, a.what)
    fd = os.open(a.out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o644)
    with os.fdopen(fd, "w") as f: f.write(out)


if __name__ == "__main__":
    main()
