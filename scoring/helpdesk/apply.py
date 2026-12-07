"""Runs INSIDE the scoring web container (stdin = JSON {service, username, password}).

Updates the account the check logs in with; the engine re-reads accounts every
round. Installed root-owned by deploy.sh and run only through
/usr/local/sbin/helpdesk-apply, the one command the helpdesk user may sudo.
"""
import json, sys
from scoring_engine.db import db
from scoring_engine.models.account import Account
from scoring_engine.models.service import Service
from scoring_engine.models.team import Team
from scoring_engine.web import create_app
d = json.load(sys.stdin)
with create_app().app_context():
    team = db.session.query(Team).filter(Team.name == d.get("team", "Blue")).first()
    if team is None:
        print("no such team"); sys.exit(2)
    svc = db.session.query(Service).filter(Service.name == d["service"], Service.team_id == team.id).first()
    if svc is None:
        print("no such service"); sys.exit(2)
    accts = db.session.query(Account).filter(Account.service_id == svc.id, Account.username == d["username"]).all()
    if not accts:
        print("no account %r on %s" % (d["username"], d["service"])); sys.exit(3)
    for a in accts:
        a.password = d["password"]
    db.session.commit()
    print("updated %d account(s)" % len(accts))
