# Incident report template

The model incident report for the range. Graders use it to score the final
"Incident Report" inject; it is not handed out with that inject. After the event,
share it with players so they can write the next one this way.

It follows the usual structure of a real incident report (NIST SP 800-61 phases:
detection and analysis, containment, eradication and recovery, lessons learned).
Copy everything below the line into a document and fill it in. Keep it factual:
times, systems, accounts, evidence. Say "unknown" rather than guess.

---

# Incident Report: [short name, e.g. "Website admin panel takeover"]

| | |
|---|---|
| Organization | ACMEE Corporation |
| Report date | |
| Prepared by | [team name, authors] |
| Incident window | [first known malicious activity] to [contained] |
| Status | Open / Contained / Closed |
| Severity | Low / Medium / High / Critical, and one line on why |

## 1. Executive summary

Four or five sentences for someone who reads nothing else: what happened, when,
what it affected, whether customer or staff data was exposed, what was done, and
what the company needs to decide or fund.

## 2. Timeline

All times in one time zone; say which. Include detection and response events, not
only the attacker's.

| Time | System | Event | Source of evidence |
|---|---|---|---|
| | | First sign of the attacker | |
| | | How it was detected, by whom | |
| | | Access gained | |
| | | Movement to another system | |
| | | Contained | |
| | | Service restored | |

## 3. How the attacker got in

The entry point and the weakness behind it (a vulnerable page, a default
password, a leaked file, a reused credential). How you know: the log lines,
request, file or account that shows it.

## 4. What the attacker did

Per system: what they accessed, changed, created or took. Accounts they used or
added, files they dropped, persistence they left, data they read or sent out.

## 5. Impact

- **Data:** what personal or business data was read, changed or taken, with
  numbers where possible (rows, records, files). Whether customers must be told.
- **Services:** which were degraded or down, and for how long.
- **Credentials:** which passwords, keys or session secrets must be treated as
  known to the attacker.

## 6. Indicators of compromise

| Type | Value | Where seen |
|---|---|---|
| IP address | | |
| Account | | |
| File path / hash | | |
| Process / service | | |
| URL / request | | |

## 7. Response

- **Containment:** what was done first to stop it, and when.
- **Eradication:** what was removed (accounts, keys, files, services, scheduled
  jobs, code) and how you checked it was gone.
- **Recovery:** what was restored or rotated (passwords, keys, the session
  secret), and how you confirmed the services work.

## 8. Root cause and lessons learned

Why this was possible (not only the bug, but why it was there: no review, default
config, no inventory). What went well in the response and what slowed it down.

## 9. Recommendations

Numbered, highest priority first. For each: what, who owns it, rough effort.

1.
2.
3.

## Appendix: evidence

Screenshots, log excerpts and command output referenced above, each labelled with
the system, time and the command that produced it.
