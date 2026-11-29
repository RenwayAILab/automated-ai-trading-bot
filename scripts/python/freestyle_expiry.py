#!/usr/bin/env python3
# Part of RenwayAiLab
"""Decide whether a freestyle position has hit its own predetermined
expiry date, per FREESTYLE_TRACK_TASK.md.

Unlike scripts/python/time_exit.py (a uniform max-holding-period cap shared by
every swing position), each freestyle position carries its OWN
expires_date set at entry time -- tied to that idea's specific catalyst
window (an earnings date, an event date, a "give it N days to confirm"
judgment call), not a fixed sleeve-wide holding period. This script just
compares today's date against that one stored value.

Always executes when triggered, regardless of P&L -- a good remaining
thesis doesn't extend an expiry any more than it cancels a stop-loss;
if the window needs to be longer, that's a deliberate edit to
operations/pending/freestyle_positions.json, not something this script decides.
"""
import argparse
import json
import sys
from datetime import date


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--expires-date", required=True, help="ISO date (YYYY-MM-DD) this position expires")
    p.add_argument("--today", required=True, help="ISO date (YYYY-MM-DD), today")
    args = p.parse_args()

    try:
        expires = date.fromisoformat(args.expires_date)
        today = date.fromisoformat(args.today)
    except ValueError as e:
        print(json.dumps({"error": f"invalid date: {e}"}), file=sys.stderr)
        sys.exit(1)

    days_remaining = (expires - today).days
    triggered = today >= expires

    print(json.dumps({
        "expires_date": args.expires_date,
        "today": args.today,
        "days_remaining": days_remaining,
        "triggered": triggered,
        "action": "sell_full_position" if triggered else "hold_monitor",
    }))


if __name__ == "__main__":
    main()
