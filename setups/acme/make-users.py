#!/usr/bin/env python3
"""Generate setups/acme/users.csv and docs/acmee-staff.md from one roster.

ACMEE has around a hundred accounts across ten boxes and the domain, too many to
change by hand, so teams learn to rotate passwords in bulk (chpasswd on Linux, a
PowerShell loop over Get-ADUser on Windows). Rules kept here:

  * every password is unique, and every login except the per-box Windows
    Administrator is unique, so nothing works on more than one box;
  * the HR roster lists people and their status (current or left), never which
    box their account is on;
  * the roster and the player credential list are a trusted source: what they
    say is true. Some of it is still wrong on the boxes on purpose (listed in the
    answer key): staff marked as left are still enabled, and a few people marked
    Admin: No have admin rights;
  * some accounts are on neither list (unknown accounts, standard and admin);
    their note starts with "unlisted" and range-creds.sh leaves them out.

Deterministic (fixed seed): re-running gives the same file. Usage:
    python3 setups/acme/make-users.py
"""
import csv
import os
import random

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
rng = random.Random(1949)

FIRST = """Aaron Abigail Adrian Aisha Alex Alicia Amir Ana Andre Angela Anil Ben Bianca Brandon
Brooke Caleb Carla Carlos Chen Chloe Chris Dana Daniel Darius Deb Devon Diego Dmitri Elena Eli
Emma Eric Esther Farah Felix Fiona Gabe Gina Grant Hana Hector Imani Iris Ivan Jada Jamal Jen
Joel Jorge Julia Kai Karen Kenji Kim Lars Leah Leo Lina Luis Maya Marco Maria Mei Miguel Nadia
Nate Nina Noah Olga Omar Owen Paige Pedro Priya Quinn Raj Rosa Ruth Sam Sara Sean Sofia Tara
Theo Tom Uma Victor Wei Will Yara Yusuf Zoe""".split()
LAST = """Abbott Acosta Adler Alvarez Baker Banks Barlow Becker Bishop Brennan Brooks Burke Cho Cohen
Collins Cruz Dalton Dawson Diaz Doyle Ellis Evans Farley Fischer Flores Foster Garza Gibson Gomez
Grant Haas Hale Harper Hayes Huang Ibarra Ingram Jensen Joshi Kaur Keller Khan Kim Klein Lam Lang
Larsen Lopez Lowe Malik Marsh Medina Meyer Moreno Murphy Nash Nguyen Novak Okafor Olsen Ortiz
Park Patel Pierce Quinn Ramos Reyes Rhodes Rivera Roth Russo Saito Santos Schultz Shah Silva
Stone Sullivan Tanaka Torres Vance Vargas Wagner Walsh Ward Weber Wong Yates Young Zhang""".split()
WORDS = """anvil rocket magnet canyon cactus mesa boulder coyote desert pebble mustang falcon tumble
dynamite skates jetpack catapult spring tornado comet thunder sunset buckeye chili tortilla
pepper rodeo saddle lasso bandit hammer forge tinker gadget widget sprocket gizmo bolt rivet
piston ember cinder glacier summit harbor lantern meadow orchard quarry ranger shadow willow
monkey dragon tiger buster ginger cookie pumpkin muffin peanut butter bubbles sparky lucky
rascal pickles biscuit nugget waffles sunshine princess football baseball soccer hockey""".split()
SEASONS = ["Spring", "Summer", "Autumn", "Winter"]

used_pw, used_user = set(), set()


def password():
    """Weak but unique: the kind of password people really pick."""
    while True:
        w = rng.choice(WORDS)
        style = rng.randrange(6)
        if style == 0:
            p = w.capitalize() + str(rng.randint(1, 99))
        elif style == 1:
            p = rng.choice(SEASONS) + str(rng.randint(2019, 2026)) + rng.choice(["", "!", "#"])
        elif style == 2:
            p = w + str(rng.randint(100, 9999))
        elif style == 3:
            p = w.capitalize() + rng.choice(["!", "@", "#", "$"]) + str(rng.randint(10, 99))
        elif style == 4:
            p = "Acmee" + str(rng.randint(100, 999))
        else:
            p = w + rng.choice(WORDS).capitalize() + str(rng.randint(1, 9))
        if p not in used_pw:
            used_pw.add(p)
            return p


def username(first, last):
    for u in (first[0] + last, first + "." + last, first[0] + first[1] + last):
        u = u.lower()[:20]
        if u not in used_user:
            used_user.add(u)
            return u
    raise SystemExit("ran out of usernames")


def person():
    while True:
        f, l = rng.choice(FIRST), rng.choice(LAST)
        u = username(f, l)
        if u:
            return f + " " + l, u


rows = []      # box,user,password,admin,note
staff = []     # name, department, title, username, status


def account(box, user, admin=False, note=""):
    assert "," not in note, note   # the CSV readers split on commas
    used_user.add(user)
    rows.append([box, user, password(), "yes" if admin else "no", note])


def employee(box, dept, title, admin=False, status="current", name=None, user=None):
    if user:
        used_user.add(user)
    else:
        name, user = person()
    note = dept + ("; LEFT the company and still enabled" if status != "current" else "")
    if admin and dept != "IT":
        note += "; admin rights it should not have"
    rows.append([box, user, password(), "yes" if admin else "no", note])
    # approved admin: IT staff whose job is administration; planted extra admins are not approved
    staff.append([name, dept, title, user, status, admin and dept == "IT"])


# --- fixed accounts -----------------------------------------------------------
for i in range(1, 9):   # one jump box login per Blue player (a team of 8; range-teams.py makes t<k>blue<i> for the other teams)
    account("bastion", "blue%d" % i, note="jump box login for one Blue player")
account("web", "webdev", admin=True, note="FOOTHOLD: the one box players get credentials for")
for box, admin in [("dns", "netadmin"), ("mysql", "dbadmin"), ("samba", "fsops"),
                   ("mail", "mailadmin"), ("mongo", "mongoadmin")]:
    account(box, admin, admin=True, note="IT role account")
for box in ("fs", "ws1", "ws2", "dc"):
    account(box, "Administrator", admin=True,
            note="domain administrator" if box == "dc" else "local administrator")
account("fs", "fsbackup", admin=True, note="backup operator")
account("ws1", "kiosk1", note="front desk kiosk")
account("ws2", "kiosk2", note="front desk kiosk")
for box in ("fs", "ws1", "ws2"):
    account(box, "scanner" + box[-1] if box != "fs" else "scanfs", note="scan-to-folder account")
    account(box, "support" + (box[-1] if box != "fs" else "fs"), note="IT support local login")

# --- domain users (one home box each) ------------------------------------------
employee("domain:dc", "IT", "IT Director", admin=True, name="Ada Lovelace", user="alovelace")
employee("domain:dc", "IT", "Systems Administrator", admin=True)
employee("domain:dc", "IT", "Help Desk Technician")
employee("domain:dc", "IT", "Security Engineer", admin=True)
employee("domain:ws1", "Finance", "Controller", name="Alan Turing", user="aturing")
employee("domain:ws2", "HR", "HR Manager", name="Grace Hopper", user="ghopper")
employee("domain:fs", "Engineering", "Lead Engineer", name="D. Price", user="dprice")
for home, dept, titles in [
    ("ws1", "Finance", ["Accountant", "Accounts Payable", "Accounts Receivable", "Payroll Specialist",
                        "Financial Analyst", "Billing Clerk", "Accountant"]),
    ("ws1", "Sales", ["Sales Manager", "Account Executive", "Account Executive", "Sales Rep", "Sales Rep",
                      "Sales Rep", "Inside Sales", "Sales Coordinator"]),
    ("ws2", "HR", ["Recruiter", "HR Generalist", "Benefits Coordinator", "Training Lead", "HR Assistant"]),
    ("ws2", "Legal", ["General Counsel", "Paralegal", "Contracts Manager", "Compliance Officer"]),
    ("ws2", "Marketing", ["Marketing Manager", "Copywriter", "Designer", "Social Media", "Product Marketing",
                          "Events Coordinator"]),
    ("fs", "Engineering", ["Rocket Engineer", "Anvil Engineer", "Test Engineer", "Test Engineer",
                           "Quality Engineer", "Drafter", "Safety Engineer", "Materials Engineer",
                           "Field Engineer", "Engineering Intern", "Product Designer"]),
]:
    for t in titles:
        employee("domain:" + home, dept, t)
# planted: former staff still enabled, and a salesperson in Domain Admins
employee("domain:ws1", "Finance", "Accountant", status="left 2026-09")
employee("domain:ws1", "Sales", "Sales Rep", status="left 2026-10")
employee("domain:fs", "Engineering", "Test Engineer", status="left 2026-08")
employee("domain:ws1", "Sales", "Regional Sales Director", admin=True)

# --- local Linux staff accounts -----------------------------------------------
for box, dept, titles in [
    ("dns", "IT", ["Network Engineer", "Network Engineer", "Network Technician", "IT Intern"]),
    ("web", "Customer Returns", ["Returns Clerk", "Returns Clerk", "Returns Lead", "Web Developer",
                                  "Web Developer", "Content Editor", "Customer Support", "Customer Support"]),
    ("mysql", "IT", ["Database Administrator", "Data Analyst", "Data Analyst", "Report Writer",
                     "Report Writer", "BI Developer"]),
    ("samba", "HR", ["HR Clerk", "HR Clerk", "Records Clerk", "Office Manager", "Office Assistant",
                     "Receptionist"]),
    ("mail", "Customer Support", ["Help Desk Agent", "Help Desk Agent", "Help Desk Agent",
                                  "Support Lead", "Customer Support", "Customer Support", "Mail Room",
                                  "Executive Assistant"]),
    ("mongo", "Engineering", ["Software Engineer", "Software Engineer", "Software Engineer",
                              "DevOps Engineer", "QA Engineer"]),
]:
    for i, t in enumerate(titles):
        employee(box, dept, t, admin=(dept == "IT" and i == 0))
# approved IT admins on the servers they look after
employee("samba", "IT", "Systems Administrator", admin=True)
employee("mail", "IT", "Mail Administrator", admin=True)
employee("mongo", "IT", "Database Administrator", admin=True)
employee("web", "Customer Returns", "Returns Clerk", admin=True)   # planted: sudo for a clerk
employee("mail", "Marketing", "Newsletter Editor", admin=True)      # planted: sudo, wrong department
employee("mongo", "Engineering", "Engineering Intern", admin=True)  # planted: sudo for an intern
employee("web", "Customer Returns", "Returns Clerk", status="left 2026-10")
employee("mail", "Customer Support", "Help Desk Agent", status="left 2026-07")
employee("mongo", "Engineering", "Contractor", status="left 2026-11")

# --- unlisted accounts: on the boxes, on no list Blue gets ----------------------
def unlisted(box, user, admin=False, why=""):
    account(box, user, admin=admin, note="unlisted" + ("; " + why if why else ""))


unlisted("web", "sysbackup", admin=True, why="sudo and no owner")
unlisted("dns", "tmpuser", why="leftover test login")
unlisted("mysql", "test", why="leftover test login")
unlisted("samba", "scanner", why="old copier login")
unlisted("mail", "postmaster2", admin=True, why="sudo and no owner")
unlisted("mongo", "deploy", admin=True, why="sudo and no owner")
unlisted("domain:dc", "adm_temp", admin=True, why="Domain Admins and no owner")
unlisted("domain:ws1", "svc_print", why="looks like a service account but is not one")
unlisted("domain:ws2", "jdoe", why="no owner")
unlisted("ws1", "helpdesk", admin=True, why="local administrator and no owner")
unlisted("ws2", "guest1", why="no owner")

with open(os.path.join(HERE, "users.csv"), "w", newline="") as f:
    w = csv.writer(f, lineterminator="\n")
    w.writerow(["box", "user", "password", "admin", "note"])
    w.writerows(rows)

order = {"IT": 0, "Finance": 1, "Sales": 2, "HR": 3, "Legal": 4, "Marketing": 5,
         "Engineering": 6, "Customer Returns": 7, "Customer Support": 8}
staff.sort(key=lambda s: (order[s[1]], s[0].split()[-1], s[0]))
with open(os.path.join(ROOT, "docs", "acmee-staff.md"), "w") as f:
    f.write("# ACMEE staff roster\n\n"
            "From HR. Every person who has, or had, an account. HR does not track which\n"
            "systems people sign in to; IT is supposed to.\n\n"
            "**Admin** is what IT approved: Yes means administrator rights (sudo on\n"
            "Linux, Domain Admins in the domain) on the systems the person's job needs.\n"
            "No means a standard account only. Nobody who has left keeps any access.\n\n"
            "| Name | Department | Title | Username | Status | Admin |\n|---|---|---|---|---|---|\n")
    for name, dept, title, user, status, approved in staff:
        f.write("| %s | %s | %s | `%s` | %s | %s |\n" % (name, dept, title, user, status.capitalize(),
                                                      "Yes" if approved else "No"))
print("%d accounts, %d people, %d unlisted" % (len(rows), len(staff), sum(r[4].startswith("unlisted") for r in rows)))
