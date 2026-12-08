#!/usr/bin/env python3
"""5-hour usage window notice for cswap-poll.sh (Q-1335-NOTICE).

Reads $STATE/status.json written by step 1, checks the active account's fiveHour usage,
and prints one Telegram-ready line when pct >= threshold (env CSWAP_5H_NOTICE_PCT, default 90)
and < 100.  Sends at most one line per 5-hour window (identified by resetsAt); state is
persisted in $STATE/5h-notice.json.

Env vars (all optional):
  CSWAP_5H_NOTICE_PCT  threshold percentage (default 90)
  CSWAP_5H_NOW         epoch seconds override for "now" (tests only)

Usage: python3 cswap-5h-notice.py <state_dir>
Prints the notice line to stdout (empty = nothing to send).  Exit 0 always.
"""
import json, os, sys, time
from datetime import datetime, timezone

def main():
    state_dir = sys.argv[1]
    threshold = float(os.environ.get("CSWAP_5H_NOTICE_PCT") or "90")
    now_epoch = os.environ.get("CSWAP_5H_NOW") or ""
    now_ts = float(now_epoch) if now_epoch else time.time()

    try:
        status = json.load(open(os.path.join(state_dir, "status.json")))
    except Exception:
        return

    acct = next((a for a in status.get("accounts", []) if a.get("active")), None)
    if not acct:
        return

    fh = (acct.get("usage") or {}).get("fiveHour")
    if not fh or not isinstance(fh, dict):
        return

    pct = fh.get("pct")
    resets_at = fh.get("resetsAt")
    if pct is None or resets_at is None:
        return
    pct = float(pct)

    # State file: tracks sent window (resetsAt) and first sighting (epoch, pct) for pace.
    notice_file = os.path.join(state_dir, "5h-notice.json")
    notice = {}
    try:
        notice = json.load(open(notice_file))
    except Exception:
        pass

    # New window → reset state.
    if notice.get("resetsAt") != resets_at:
        notice = {"resetsAt": resets_at, "firstEpoch": now_ts, "firstPct": pct, "sent": False}

    # Record first sighting if not yet present.
    if "firstEpoch" not in notice:
        notice["firstEpoch"] = now_ts
        notice["firstPct"] = pct

    # Below threshold or at 100 → persist state (for pace) but no notice.
    if pct < threshold or pct >= 100:
        json.dump(notice, open(notice_file, "w"))
        return

    # Already sent for this window.
    if notice.get("sent"):
        json.dump(notice, open(notice_file, "w"))
        return

    # Compute resumes-at in local time.
    local_dt = datetime.fromisoformat(resets_at).astimezone()
    resumes_hhmm = local_dt.strftime("%H:%M")

    # Compute pace estimate.
    elapsed = now_ts - notice["firstEpoch"]
    pct_delta = pct - notice["firstPct"]
    if elapsed > 0 and pct_delta > 0:
        pace = pct_delta / elapsed
        full_epoch = now_ts + (100 - pct) / pace
        full_dt = datetime.fromtimestamp(full_epoch, tz=timezone.utc).astimezone()
        stops_part = "about " + full_dt.strftime("%H:%M") + " at the current pace"
    else:
        stops_part = "when it is full (soon)"

    msg = "5-hour window at %.0f %% — work stops %s, and resumes at %s." % (pct, stops_part, resumes_hhmm)
    notice["sent"] = True
    json.dump(notice, open(notice_file, "w"))
    print(msg)

if __name__ == "__main__":
    main()
