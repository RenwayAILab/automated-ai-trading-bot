#!/usr/bin/env python3
# Part of RenwayAiLab
"""Move stale logs/jsonl/momentum/trade_log.jsonl/logs/jsonl/swing/trade_log_swing.jsonl entries into an archive
file, so the live log a cycle reads "fresh" every run doesn't grow forever.

Safety rule (deliberately conservative -- never archives anything a live
cycle might still need, and deliberately does NOT try to reconstruct
open/closed position state from the log's own buy/sell entries -- a
take-profit tier only sells a FRACTION of a position, so "most recent order
for symbol X is a sell" does NOT mean X is fully closed; reconstructing that
correctly would require the same live get_equity_positions state the trading
pipelines themselves always pull fresh, which this offline script has no
access to and should not guess at):
  A symbol X is eligible to archive only once EVERY entry for X (any stage --
  risk_check, stop_loss, take_profit, conviction_trim, order, reconciliation,
  ...) is more than --retention-days (default 30) calendar days old. Put the
  other way: if X has ANY entry within the retention window, ALL of X's
  history is kept, no matter how old the oldest entry is -- a genuinely open
  position gets a fresh stop_loss/take_profit log line every single cycle
  it's held, so "nothing logged for X in the last N days" is a reliable proxy
  for "X is closed (or was never opened)", without needing to parse order
  semantics at all. 30 days is the longest lookback any task spec actually
  uses today (the wash-sale-avoidance guard's own trailing 30-day window) --
  raise --retention-days if a future spec ever needs a longer window.
  cycle_summary entries (no "symbol" field) are archived once older than the
  retention window on their own, same cutoff, since they're narrative-only,
  never a decision input for any check -- EXCEPT a cycle_summary with
  "mode": "dry_run", which is NEVER archived, regardless of age. Validated
  against a real incident: the only dry_run cycle_summary lines in
  logs/jsonl/momentum/trade_log.jsonl aged past the
  30-day cutoff and were archived by a routine --apply run, which dropped
  the live file's dry-run cycle count to 0 -- below
  momentum_trade_rules.json's execution.dry_run_min_cycles_before_live -- and
  silently closed the live-order gate for an entire trading day, blocking
  real stop-loss triggers and approved buys. That gate
  check counts distinct dates with a dry_run cycle_summary line in the LIVE
  file forever, not within any rolling window, so these lines are a decision
  input after all -- the "narrative-only" assumption above was wrong for
  this one entry type. Carrying a handful of these tiny lines forever costs
  nothing; silently re-closing a validated live-order gate is a real risk.

Never deletes data -- archived lines are appended to the archive file
verbatim (same JSON, one line each) before being removed from the live file.
Idempotent: re-running with nothing newly eligible is a no-op.
"""
import argparse
import json
import sys
from datetime import date, datetime, timedelta


def most_recent_date_by_symbol(entries):
    latest = {}
    for e in entries:
        sym = e.get("symbol")
        if not sym:
            continue
        d = parse_date(e["date"])
        if sym not in latest or d > latest[sym]:
            latest[sym] = d
    return latest


def parse_date(s):
    return datetime.strptime(s, "%Y-%m-%d").date()


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("live_log", help="path to logs/jsonl/momentum/trade_log.jsonl or logs/jsonl/swing/trade_log_swing.jsonl")
    p.add_argument("archive_log", help="path to the archive file to append eligible entries to")
    p.add_argument("--retention-days", type=int, default=30,
                    help="keep entries dated within this many days of today in the live file (default 30)")
    p.add_argument("--today", default=None,
                    help="override today's date (YYYY-MM-DD) for testing; defaults to the real date")
    p.add_argument("--apply", action="store_true",
                    help="actually rewrite the files; without this, only report what would move")
    args = p.parse_args()

    today = parse_date(args.today) if args.today else date.today()
    cutoff = today - timedelta(days=args.retention_days)

    with open(args.live_log) as f:
        lines = [line for line in f if line.strip()]
    entries = [json.loads(line) for line in lines]

    latest_by_symbol = most_recent_date_by_symbol(entries)
    active_syms = {sym for sym, d in latest_by_symbol.items() if d >= cutoff}

    keep, archive = [], []
    for line, e in zip(lines, entries):
        sym = e.get("symbol")
        entry_date = parse_date(e["date"])
        if e.get("stage") == "cycle_summary" and e.get("mode") == "dry_run":
            keep.append(line)
        elif sym and sym in active_syms:
            keep.append(line)
        elif entry_date >= cutoff:
            keep.append(line)
        else:
            archive.append(line)

    print(f"{args.live_log}: {len(entries)} total, {len(archive)} eligible to archive "
          f"(cutoff {cutoff.isoformat()}, {len(active_syms)} symbols active within the window: {sorted(active_syms)})")

    if not args.apply:
        print("Dry run -- pass --apply to actually move entries.")
        return

    if not archive:
        print("Nothing to archive.")
        return

    with open(args.archive_log, "a") as f:
        for line in archive:
            f.write(line if line.endswith("\n") else line + "\n")

    with open(args.live_log, "w") as f:
        for line in keep:
            f.write(line if line.endswith("\n") else line + "\n")

    print(f"Archived {len(archive)} entries to {args.archive_log}; {len(keep)} remain in {args.live_log}.")


if __name__ == "__main__":
    main()
