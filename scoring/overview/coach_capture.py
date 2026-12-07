#!/usr/bin/env python3
"""WHITE TEAM coach view, capture side (docs/coach-view.md). Every ~20 s asks each Blue Linux box, over AWS SSM, for
the shell output its staff logins produced since the last ask (provision/whiteteam-shell.sh copies it to
/var/log/whiteteam), clears it on the box, strips the terminal escapes and appends it, with the time, to
/var/lib/overview-coach/shell/<box id>.jsonl. The coach page serves it no newer than the coach delay allows.
Read-only on the range: the only command sent reads and empties the whiteteam log files."""
import base64, json, os, re, sys, time

DIR = os.environ.get("COACH_DIR", "/var/lib/overview-coach")
BOXES_FILE = os.environ.get("OVERVIEW_BOXES", "/etc/overview/boxes.tsv")
REGION = os.environ.get("AWS_REGION", "us-east-1")
EVERY, KEEP_SEC, MAX_CHUNK = 20, 3 * 3600, 16000

PULL = r'''# WHITE TEAM coach view: read and empty the shell logs (docs/coach-view.md)
for f in /var/log/whiteteam/*.log; do
  [ -s "$f" ] || continue
  u=$(basename "$f" .log)
  d=$(tail -c 16000 "$f" | base64 -w0 2>/dev/null || tail -c 16000 "$f" | base64 | tr -d '\n')
  truncate -c -s 0 "$f"
  echo "@@$u:$d"
done
true
'''
ANSI = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[()][A-Za-z0-9]|\x1b[=>]|\x1b.")


def clean(raw):
    """Terminal output -> readable text: escapes out, carriage returns and backspaces applied line by line."""
    text = ANSI.sub("", raw.decode("utf-8", "replace"))
    out = []
    for line in text.split("\n"):
        line = line.rstrip("\r")   # CRLF line ends are not an overwrite
        buf = []
        for ch in line:
            if ch == "\b":
                if buf: buf.pop()
            elif ch == "\r":
                buf = []
            elif ch >= " " or ch == "\t":
                buf.append(ch)
        out.append("".join(buf))
    return "\n".join(out).strip("\n")


def parse(stdout):
    """'@@user:base64' lines -> [(user, text)]"""
    res = []
    for line in stdout.splitlines():
        if not line.startswith("@@") or ":" not in line: continue
        u, _, b = line[2:].partition(":")
        if not re.fullmatch(r"[A-Za-z0-9._-]{1,32}", u): continue
        try: t = clean(base64.b64decode(b))
        except Exception: continue
        if t.strip(): res.append((u, t))
    return res


def blue_linux_boxes():
    """{ip: box id} for the Blue Linux boxes in boxes.tsv"""
    out = {}
    try: lines = open(BOXES_FILE).read().splitlines()
    except OSError: return out
    for l in lines:
        f = [x.strip() for x in l.split("|")] + ["-"] * 9
        if f[3] == "blue" and f[4] == "linux" and f[2] not in ("", "-") and re.fullmatch(r"[a-z0-9][a-z0-9_-]{0,23}", f[0]):
            out[f[2]] = f[0]
    return out


def append(box, user, text, ts):
    d = os.path.join(DIR, "shell"); os.makedirs(d, exist_ok=True)
    p = os.path.join(d, box + ".jsonl")
    with open(p, "a") as fh: fh.write(json.dumps({"ts": ts, "user": user, "text": text}) + "\n")
    try:
        if os.path.getsize(p) > 4_000_000:   # keep it bounded: drop what is older than KEEP_SEC
            rows = [json.loads(x) for x in open(p) if x.strip()]
            rows = [r for r in rows if r["ts"] > time.time() - KEEP_SEC]
            open(p, "w").write("".join(json.dumps(r) + "\n" for r in rows))
    except (OSError, ValueError): pass


def main():
    import boto3
    ssm, ec2 = boto3.client("ssm", region_name=REGION), boto3.client("ec2", region_name=REGION)
    while True:
        t0 = time.time()
        try:
            want = blue_linux_boxes()
            ids = {}
            for r in ec2.describe_instances(Filters=[{"Name": "instance-state-name", "Values": ["running"]}, {"Name": "tag:Project", "Values": ["cyber-range"]}])["Reservations"]:
                for i in r["Instances"]:
                    if i.get("PrivateIpAddress") in want: ids[i["InstanceId"]] = want[i["PrivateIpAddress"]]
            online = set()
            for page in ssm.get_paginator("describe_instance_information").paginate(Filters=[{"Key": "PingStatus", "Values": ["Online"]}]):
                online |= {i["InstanceId"] for i in page["InstanceInformationList"]}
            ids = {i: b for i, b in ids.items() if i in online}
            if ids:
                cid = ssm.send_command(InstanceIds=list(ids), DocumentName="AWS-RunShellScript", Parameters={"commands": [PULL]}, TimeoutSeconds=30,
                                       Comment="whiteteam coach view: read shell logs")["Command"]["CommandId"]
                pending, deadline = list(ids), time.time() + 40
                while pending and time.time() < deadline:
                    time.sleep(3); still = []
                    for iid in pending:
                        try: r = ssm.get_command_invocation(CommandId=cid, InstanceId=iid)
                        except Exception: still.append(iid); continue
                        if r["Status"] in ("Pending", "InProgress", "Delayed"): still.append(iid); continue
                        if r["Status"] in ("Success", "Failed"):  # output of the files that could be read still counts
                            for u, t in parse(r.get("StandardOutputContent", "")): append(ids[iid], u, t, int(time.time()))
                    pending = still
        except Exception as e:
            print("coach capture failed:", e, file=sys.stderr)
        time.sleep(max(2, EVERY - (time.time() - t0)))


if __name__ == "__main__":
    main()
