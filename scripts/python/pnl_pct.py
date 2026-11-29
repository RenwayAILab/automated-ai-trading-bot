#!/usr/bin/env python3
# Part of RenwayAiLab
"""Compute daily/weekly P&L % against the account's live total_value and the loss-limit halt decision.

Per config/strategies/momentum_trade_rules.json/tasks/MOMENTUM_EXECUTION_TASK.md spec: daily_pnl_pct and
weekly_pnl_pct are denominated against the account's current get_portfolio total_value, never against
get_realized_pnl's own total_rate_of_return (which is denominated against capital in the closed trades,
a different and smaller base).

Denominating against a frozen starting_capital_usd (net deposits minus withdrawals) instead of live
total_value would pin the loss-limit's dollar threshold to money originally put in rather than scaling
with the account's real size -- a realized-loss day that's a small percent of the real account could
trip the halt because it reads as a much larger percent of a long-outgrown deposited-capital figure.
Using live total_value keeps the % meaningful as the account grows from trading gains, not just from
new deposits -- same basis position_sizing.py uses for sizing.
"""
import argparse
import json
import sys


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--daily-realized-usd", type=float, required=True,
                    help="get_realized_pnl span=day total_returns (0 if no trades today)")
    p.add_argument("--weekly-realized-usd", type=float, required=True,
                    help="get_realized_pnl span=week total_returns (0 if no trades this week)")
    p.add_argument("--account-value-usd", type=float, required=True,
                    help="this cycle's fresh get_portfolio total_value for the account")
    p.add_argument("--daily-limit-pct", type=float, required=True,
                    help="config/strategies/momentum_trade_rules.json loss_limits.daily_loss_limit_pct_of_account")
    p.add_argument("--weekly-limit-pct", type=float, required=True,
                    help="config/strategies/momentum_trade_rules.json loss_limits.weekly_loss_limit_pct_of_account")
    args = p.parse_args()

    if args.account_value_usd <= 0:
        print(json.dumps({"error": "account_value_usd must be positive"}), file=sys.stderr)
        sys.exit(1)

    daily_pnl_pct = args.daily_realized_usd / args.account_value_usd
    weekly_pnl_pct = args.weekly_realized_usd / args.account_value_usd

    daily_breach = (-daily_pnl_pct) >= args.daily_limit_pct
    weekly_breach = (-weekly_pnl_pct) >= args.weekly_limit_pct

    reasons = []
    if daily_breach:
        reasons.append(f"daily drawdown {(-daily_pnl_pct):.4%} >= daily limit {args.daily_limit_pct:.4%}")
    if weekly_breach:
        reasons.append(f"weekly drawdown {(-weekly_pnl_pct):.4%} >= weekly limit {args.weekly_limit_pct:.4%}")

    print(json.dumps({
        "daily_pnl_pct": round(daily_pnl_pct, 6),
        "weekly_pnl_pct": round(weekly_pnl_pct, 6),
        "entries_halted": daily_breach or weekly_breach,
        "halt_reason": "; ".join(reasons) if reasons else None,
    }))


if __name__ == "__main__":
    main()
