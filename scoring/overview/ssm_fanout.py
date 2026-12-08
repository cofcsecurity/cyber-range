"""Run one shell snippet on many instances through SSM without O(N) API calls per poll.

SSM takes at most 50 instance ids per send_command and throttles per account, so a range of
hundreds of boxes is sent in chunks of CHUNK, a short stagger apart, and each chunk's results are
read with ONE paginated list_command_invocations call per poll for the status, and one get_command_invocation per
finished instance for its output (list_ truncates output to 2500 characters; get_ gives the full text). A throttled call is retried with growing back-off. API calls per cycle: N/50 sends + (N/50 x polls) status reads + N output reads: linear in N, never N x polls.
"""
import time

CHUNK = 50          # SSM's own limit on InstanceIds per send_command
STAGGER_SEC = 0.5   # pause between chunk sends
DONE_STATES = ("Success", "Failed", "Cancelled", "TimedOut")


def chunks(ids, n=CHUNK):
    ids = list(ids)
    return [ids[i:i + n] for i in range(0, len(ids), n)]


def retry(fn, tries=4, base=1.0, sleep=time.sleep):
    """Call fn(); back off and retry on a throttling error, raise anything else (or the last throttle)."""
    for k in range(tries):
        try:
            return fn()
        except Exception as e:  # botocore ClientError has .response; a stub may not
            code = getattr(e, "response", {}).get("Error", {}).get("Code", "") if hasattr(e, "response") else str(e)
            if "Throttl" not in code and "TooManyRequests" not in code or k == tries - 1:
                raise
            sleep(base * (2 ** k))


def run(ssm, ids, doc, commands, comment="", wait=40, poll=3, timeout_sec=30, sleep=time.sleep, now=time.time):
    """-> {instance_id: (status, stdout)} for the instances that finished in time."""
    sent = []
    for n, part in enumerate(chunks(ids)):
        if n:
            sleep(STAGGER_SEC)
        kw = {"Comment": comment[:100]} if comment else {}
        try:
            r = retry(lambda: ssm.send_command(InstanceIds=part, DocumentName=doc, Parameters={"commands": commands},
                                               TimeoutSeconds=timeout_sec, **kw), sleep=sleep)
            sent.append((r["Command"]["CommandId"], set(part)))
        except Exception as e:
            print("ssm send failed:", e)
    out, deadline = {}, now() + wait
    open_cmds = list(sent)
    while open_cmds and now() < deadline:
        sleep(poll)
        still = []
        for cid, want in open_cmds:
            try:
                rows = []
                pager = ssm.get_paginator("list_command_invocations")
                for page in pager.paginate(CommandId=cid):
                    rows += page["CommandInvocations"]
            except Exception:
                still.append((cid, want)); continue
            pending = set(want)
            for inv in rows:
                if inv["Status"] in DONE_STATES and inv["InstanceId"] in want:
                    pending.discard(inv["InstanceId"])
                    try:
                        full = retry(lambda: ssm.get_command_invocation(CommandId=cid, InstanceId=inv["InstanceId"]), sleep=sleep)
                        out[inv["InstanceId"]] = (inv["Status"], full.get("StandardOutputContent", ""))
                    except Exception:
                        out[inv["InstanceId"]] = (inv["Status"], "")
            if pending:
                still.append((cid, pending))
        open_cmds = still
    return out
