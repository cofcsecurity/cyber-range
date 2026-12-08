"""Stage 3: SSM fan-out is chunked, staggered, and linear in the number of boxes (no per-box polling)."""
import importlib.util
import os

import pytest

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
spec = importlib.util.spec_from_file_location("ssm_fanout", os.path.join(REPO, "scoring/overview/ssm_fanout.py"))
fan = importlib.util.module_from_spec(spec); spec.loader.exec_module(fan)


class Throttle(Exception):
    response = {"Error": {"Code": "ThrottlingException"}}


class FakeSSM:
    def __init__(self, n, fail_first=0):
        self.calls = {"send": 0, "list": 0, "get": 0}
        self.sent, self.fail = {}, fail_first
        self.n_done = 0

    def send_command(self, InstanceIds, **kw):
        if self.fail:
            self.fail -= 1; raise Throttle()
        assert len(InstanceIds) <= 50
        self.calls["send"] += 1; cid = "c%d" % self.calls["send"]; self.sent[cid] = list(InstanceIds)
        return {"Command": {"CommandId": cid}}

    def get_paginator(self, name):
        assert name == "list_command_invocations"
        outer = self
        class P:
            def paginate(self, CommandId):
                outer.calls["list"] += 1
                ids = outer.sent[CommandId]
                yield {"CommandInvocations": [{"InstanceId": i, "Status": "Success"} for i in ids[:25]]}
                yield {"CommandInvocations": [{"InstanceId": i, "Status": "Success"} for i in ids[25:]]}
        return P()

    def get_command_invocation(self, CommandId, InstanceId):
        self.calls["get"] += 1
        return {"StandardOutputContent": "out-" + InstanceId}


def run(n, **kw):
    ssm = FakeSSM(n, **kw); ids = ["i-%d" % k for k in range(n)]; naps = []
    out = fan.run(ssm, ids, "AWS-RunShellScript", ["x"], sleep=naps.append, now=lambda: 0)
    return ssm, out, naps


@pytest.mark.parametrize("n", [1, 49, 50, 51, 300, 1260])
def test_chunked_and_complete(n):
    ssm, out, naps = run(n)
    assert len(out) == n and all(v == ("Success", "out-" + k) for k, v in out.items())
    assert ssm.calls["send"] == -(-n // 50)


def test_api_calls_linear_not_per_box_per_poll():
    ssm, out, naps = run(1260)
    chunks = -(-1260 // 50)
    assert ssm.calls["list"] == chunks            # one status read per chunk (all done on the first poll)
    assert ssm.calls["get"] == 1260               # one output read per box, once
    assert ssm.calls["send"] + ssm.calls["list"] + ssm.calls["get"] < 1260 + 3 * chunks


def test_sends_are_staggered():
    ssm, out, naps = run(300)
    assert naps.count(fan.STAGGER_SEC) == 5       # 6 chunks, 5 pauses


def test_throttle_is_retried_with_backoff():
    ssm, out, naps = run(10, fail_first=2)
    assert len(out) == 10 and 1.0 in naps and 2.0 in naps


def test_other_errors_not_swallowed_by_retry():
    def boom(): raise ValueError("bad")
    with pytest.raises(ValueError): fan.retry(boom)


def test_callers_use_the_helper():
    for f in ("collector.py", "coach_capture.py"):
        t = open(os.path.join(REPO, "scoring/overview", f)).read()
        assert "ssm_fanout.run(" in t
        assert "get_command_invocation(CommandId=cid, InstanceId=iid)" not in t   # no per-box polling loops left


def test_provision_batch_flags_and_pruned_wait():
    t = open(os.path.join(REPO, "scripts/provision-range.sh")).read()
    assert '"${1:-}" = --batch' in t and "PROVISION_STAGGER" in t and "lp+=(" in t
