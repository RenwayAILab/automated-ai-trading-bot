#!/usr/bin/env python3
# Part of RenwayAiLab
"""Decide whether a swing position has hit its mechanical holding-period
cap, per config/strategies/swing_trade_rules.json's time_exit block.

Caller (Claude) computes --trading-days-held from the count of daily
get_equity_historicals bars strictly between the entry date and today
(inclusive of today if today is itself a trading day) -- this
automatically accounts for weekends/holidays since historicals only
returns bars for actual trading days. --calendar-days-held is a plain
date subtraction, computed here from --entry-date/--today directly.

Always executes when triggered, regardless of P&L -- a good setup
doesn't cancel a time-based exit, same principle as a stop-loss.

Exception: a
position that has already banked at least one take-profit tier this
holding period is exempt from the time-based exit entirely (see
--any-tier-fired). The holding-period cap exists to stop capital
sitting idle in a setup that never played out; a position that has
already fired a tier has, by definition, played out at least partly,
so it's let run under take_profit/stop_loss governance instead of
being force-closed on a clock.
"""
import argparse
import json
import sys
from datetime import date


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--entry-date", required=True, help="ISO date (YYYY-MM-DD) this holding period began")
    p.add_argument("--today", required=True, help="ISO date (YYYY-MM-DD), today")
    p.add_argument("--trading-days-held", type=int, required=True,
                    help="count of daily historicals bars from entry date through today, inclusive")
    p.add_argument("--max-holding-trading-days", type=int, required=True)
    p.add_argument("--max-holding-calendar-days", type=int, required=True)
    p.add_argument("--any-tier-fired", action="store_true",
                    help="set when at least one take-profit tier has already fired for this "
                         "position this holding period (per logs/jsonl/swing/trade_log_swing.jsonl) -- "
                         "when set, the time-based exit is skipped entirely regardless of days held")
    args = p.parse_args()

    try:
        entry = date.fromisoformat(args.entry_date)
        today = date.fromisoformat(args.today)
    except ValueError as e:
        print(json.dumps({"error": f"invalid date: {e}"}), file=sys.stderr)
        sys.exit(1)

    calendar_days_held = (today - entry).days

    if args.any_tier_fired:
        print(json.dumps({
            "entry_date": args.entry_date,
            "today": args.today,
            "trading_days_held": args.trading_days_held,
            "calendar_days_held": calendar_days_held,
            "max_holding_trading_days": args.max_holding_trading_days,
            "max_holding_calendar_days": args.max_holding_calendar_days,
            "any_tier_fired": True,
            "triggered": False,
            "trigger_reason": None,
            "action": "hold_monitor",
        }))
        return

    trading_trigger = args.trading_days_held >= args.max_holding_trading_days
    calendar_trigger = calendar_days_held >= args.max_holding_calendar_days
    triggered = trading_trigger or calendar_trigger

    trigger_reason = None
    if triggered:
        # trading-day cap is the intended, tighter binding constraint in the normal case;
        # calendar only fires first around low-trading-day weeks (e.g. holidays)
        trigger_reason = "trading_days" if trading_trigger else "calendar_days"

    print(json.dumps({
        "entry_date": args.entry_date,
        "today": args.today,
        "trading_days_held": args.trading_days_held,
        "calendar_days_held": calendar_days_held,
        "max_holding_trading_days": args.max_holding_trading_days,
        "max_holding_calendar_days": args.max_holding_calendar_days,
        "any_tier_fired": False,
        "triggered": triggered,
        "trigger_reason": trigger_reason,
        "action": "sell_full_position" if triggered else "hold_monitor",
    }))


if __name__ == "__main__":
    main()
