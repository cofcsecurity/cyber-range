"""The help desk: sign-in, who sees what, access-recovery tickets, the recovery budget and the cost export.

Passwords here are made up for each test run; nothing talks to a range.
"""
import re
import secrets
from urllib.parse import urlsplit

import pytest

from conftest import load

BLUE_PW, GOLD_PW = secrets.token_hex(8), secrets.token_hex(8)


@pytest.fixture
def hd(tmp_path, monkeypatch):
    def make(**env):
        base = {"HELPDESK_DB": str(tmp_path / "hd.db"), "HD_BLUE_PASSWORD": BLUE_PW, "HD_GOLD_PASSWORD": GOLD_PW,
                "RECOVERY_COST_LOG": str(tmp_path / "cost.log"), "HELPDESK_SECRET": "test"}
        for k, v in {**base, **env}.items():
            monkeypatch.setenv(k, v)
        m = load("scoring/helpdesk/app.py", "helpdesk_app")
        m.app.config["TESTING"] = True
        return m
    return make


def signin(c, user, pw, nxt=None):
    return c.post("/login" + ("?next=" + nxt if nxt else ""), data={"username": user, "password": pw})


def recovery(c, box="web", acct="webdev"):
    return c.post("/tickets/new", data={"category": "access-recovery", "box": box, "rec_user": acct})


def test_sign_in(hd):
    c = hd().app.test_client()
    assert signin(c, "blueteam", "wrong").status_code == 403
    r = signin(c, "blueteam", BLUE_PW)
    assert r.status_code == 302 and r.headers["Location"].endswith("/tickets")


@pytest.mark.parametrize("nxt", ["//example.com/x", "/%5Cexample.com", "https://example.com/", "/%5C%5Cexample.com"])
def test_no_open_redirect(hd, nxt):
    c = hd().app.test_client()
    r = signin(c, "blueteam", BLUE_PW, nxt)
    loc = urlsplit(r.headers["Location"])
    assert r.status_code == 302 and loc.netloc in ("", "localhost") and "example.com" not in loc.netloc


def test_next_keeps_a_local_path(hd):
    c = hd().app.test_client()
    r = signin(c, "blueteam", BLUE_PW, "/tickets/new")
    assert r.headers["Location"].endswith("/tickets/new")


def test_blue_cannot_reach_gold_pages(hd):
    c = hd().app.test_client()
    signin(c, "blueteam", BLUE_PW)
    assert c.get("/admin").status_code == 403
    assert c.get("/admin/recovery-cost.csv").status_code == 403
    assert c.post("/admin/reset", data={"target": "goldteam"}).status_code == 403


@pytest.mark.parametrize("acct", ["root", "ubuntu", "web dev", "x';reboot;'", "$(id)", ""])
def test_recovery_refuses_organizer_and_unsafe_account_names(hd, acct):
    c = hd().app.test_client()
    signin(c, "blueteam", BLUE_PW)
    assert recovery(c, acct=acct).status_code == 400


def test_recovery_ticket_gets_a_delay_that_grows(hd):
    m = hd(RECOVERY_DELAY_MIN="10")
    c = m.app.test_client()
    signin(c, "blueteam", BLUE_PW)
    assert recovery(c).status_code == 302 and recovery(c).status_code == 302
    with m.app.app_context():
        rows = m.db().execute("SELECT due_at, status FROM tickets ORDER BY id").fetchall()
    assert [r["status"] for r in rows] == ["open", "open"]
    assert 4 * 60 <= rows[1]["due_at"] - rows[0]["due_at"] <= 6 * 60     # REHIT_BUMP_MIN for the second one


def test_recovery_budget(hd):
    m = hd(RECOVERY_BUDGET="1")
    c = m.app.test_client()
    signin(c, "blueteam", BLUE_PW)
    recovery(c); recovery(c, box="mail", acct="mailadmin")
    with m.app.app_context():
        st = [r["status"] for r in m.db().execute("SELECT status FROM tickets ORDER BY id")]
    assert st == ["open", "rejected"]


def test_unknown_box_and_windows_without_the_lifeline(hd):
    c = hd(ENABLE_WIN_LIFELINE="0").app.test_client()
    signin(c, "blueteam", BLUE_PW)
    assert recovery(c, box="dc", acct="Administrator").status_code == 400
    assert recovery(c, box="nope").status_code == 400
    c2 = hd(ENABLE_WIN_LIFELINE="1").app.test_client()
    signin(c2, "blueteam", BLUE_PW)
    assert recovery(c2, box="dc", acct="Administrator").status_code == 302


def test_scoring_password_applied_and_not_kept(hd, monkeypatch):
    m = hd()
    monkeypatch.setattr(m, "apply_to_scoring", lambda s, u, p, team="Blue": (True, "ok"))
    c = m.app.test_client()
    signin(c, "blueteam", BLUE_PW)
    c.post("/tickets/new", data={"category": "scoring-credential", "service": "range-mysql", "acct_user": "range_user", "new_password": "short"})
    c.post("/tickets/new", data={"category": "scoring-credential", "service": "range-mysql", "acct_user": "range_user", "new_password": secrets.token_hex(8)})
    with m.app.app_context():
        rows = m.db().execute("SELECT status, new_password FROM tickets ORDER BY id").fetchall()
    assert [(r["status"], r["new_password"]) for r in rows] == [("rejected", ""), ("applied", "")]


def test_blue_sees_only_its_own_tickets(hd):
    m = hd()
    with m.app.test_request_context():
        m.db().execute("INSERT INTO tickets (requester, category, subject) VALUES ('otherteam', 'question', 'x')")
        m.db().commit()
    c = m.app.test_client()
    signin(c, "blueteam", BLUE_PW)
    assert c.get("/tickets/1").status_code == 403
    g = m.app.test_client()
    signin(g, "goldteam", GOLD_PW)
    assert g.get("/tickets/1").status_code == 200


def test_gold_adds_a_person_who_joins_the_team(hd):
    m = hd()
    g = m.app.test_client()
    signin(g, "goldteam", GOLD_PW)
    r = g.post("/admin/person", data={"name": "alice", "team": "blueteam", "do": "add"}, follow_redirects=True)
    pw = re.search(r"password (\S+) \(shown once\)", r.get_data(as_text=True)).group(1)
    c = m.app.test_client()
    assert signin(c, "alice", pw).status_code == 302
    recovery(c)
    with m.app.app_context():
        t = m.db().execute("SELECT requester, author FROM tickets").fetchone()
    assert (t["requester"], t["author"]) == ("blueteam", "alice")


def test_recovery_cost_csv(hd, tmp_path):
    (tmp_path / "cost.log").write_text("1700000000|1|web|webdev|10\n1700000100|2|mail|mailadmin|10\n")
    g = hd().app.test_client()
    signin(g, "goldteam", GOLD_PW)
    body = g.get("/admin/recovery-cost.csv").get_data(as_text=True).splitlines()
    assert body[0] == "epoch,ticket,box,account,points" and body[-1] == "total,,,,20"
