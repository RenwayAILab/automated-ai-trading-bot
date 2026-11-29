#!/usr/bin/env python3
# Part of RenwayAiLab
"""Decide whether one or more swing candidates that crossed their raw
signal threshold (tasks/SWING_TASK.md Step 2) are actually worth trading, per
config/strategies/swing_trade_rules.json's conviction_filter block -- the conservative
"sit idle rather than force a low-conviction trade" gate.

Two independent checks, BOTH must pass:

1. Margin check -- a signal that only barely crosses its configured
   threshold is noise-prone. Caller computes best_margin_ratio as the
   max, over every condition that triggered this cycle (price move,
   volume spike, or underlying drop), of actual_value / threshold_value
   -- this script just compares that single number against
   required_margin_multiplier.

2. Volatility-vs-target feasibility check -- estimates whether the
   symbol has historically moved enough, over a window the size of the
   max holding period, to plausibly reach its own take-profit target at
   all. Uses the standard sqrt-of-time scaling of daily return stdev
   (an approximation, not a guarantee) -- a quiet name that barely
   trips a threshold is a low-expected-value trade even though it
   technically qualifies, because it's unlikely to reach target before
   the time-exit forces a flat/breakeven exit anyway.

Fails safe: insufficient price history to compute volatility means the
volatility check fails (sit idle), not an unlimited pass.

Two modes, sharing the exact same compute_conviction_filter() logic so
results are always identical either way:

- Single-candidate CLI mode (default): pass --best-margin-ratio/
  --daily-closes/etc. as before, one candidate per invocation.
  Unchanged since this script's original version.
- Batch mode (--batch): process every candidate that triggered a signal
  this cycle in one process/one Bash call, for the same
  reason as stop_loss.py's own batch mode (see its docstring) -- a JSON
  array of per-candidate objects is read from stdin. Required
  per-candidate keys: "symbol", "best_margin_ratio", "daily_closes",
  "target_pct" (this candidate's own long/short target_pct -- the only
  field that ever varies by side). --required-margin-multiplier,
  --min-bars, --max-holding-trading-days, and
  --min-volatility-to-target-ratio stay CLI globals, shared by every
  candidate in the batch, since they're single values in
  config/strategies/swing_trade_rules.json.
"""
import argparse
import json
import statistics
import sys


def parse_float_list(s):
    if not s:
        return []
    return [float(x) for x in s.split(",")]


def compute_conviction_filter(
    best_margin_ratio,
    required_margin_multiplier,
    daily_closes,
    min_bars,
    max_holding_trading_days,
    target_pct,
    min_volatility_to_target_ratio,
):
    """Pure computation, no argparse/stdin/stdout -- both the single-CLI
    path and the batch path call this so results can never diverge
    between the two invocation styles."""
    result = {
        "best_margin_ratio": round(best_margin_ratio, 6),
        "required_margin_multiplier": required_margin_multiplier,
    }

    margin_check_passed = best_margin_ratio >= required_margin_multiplier
    result["margin_check_passed"] = margin_check_passed

    if len(daily_closes) < min_bars:
        result["volatility_check_passed"] = False
        result["notes"] = f"only {len(daily_closes)} usable bars available, below the {min_bars} minimum -- fails safe (sit idle)"
    else:
        closes = daily_closes
        returns = [(closes[i] - closes[i - 1]) / closes[i - 1] for i in range(1, len(closes))]
        stdev_daily = statistics.stdev(returns)  # sample stdev, ddof=1
        projected_n_day_move_pct = stdev_daily * (max_holding_trading_days ** 0.5)
        volatility_target_ratio = projected_n_day_move_pct / target_pct if target_pct else 0.0
        volatility_check_passed = volatility_target_ratio >= min_volatility_to_target_ratio

        result.update({
            "stdev_daily": round(stdev_daily, 6),
            "max_holding_trading_days": max_holding_trading_days,
            "projected_n_day_move_pct": round(projected_n_day_move_pct, 6),
            "target_pct": target_pct,
            "volatility_target_ratio": round(volatility_target_ratio, 6),
            "min_volatility_to_target_ratio": min_volatility_to_target_ratio,
            "volatility_check_passed": volatility_check_passed,
        })

    passed = margin_check_passed and result["volatility_check_passed"]
    result["passed"] = passed
    result["action"] = "trade" if passed else "sit_idle"

    if not passed:
        reasons = []
        if not margin_check_passed:
            reasons.append(
                f"signal margin {best_margin_ratio:.2f}x is below the required {required_margin_multiplier:.2f}x "
                f"-- barely crossed its threshold, treated as noise"
            )
        if not result["volatility_check_passed"]:
            if "volatility_target_ratio" in result:
                reasons.append(
                    f"projected {max_holding_trading_days}-day move ({result['projected_n_day_move_pct']:.2%}) is only "
                    f"{result['volatility_target_ratio']:.2f}x the {target_pct:.2%} target, below the required "
                    f"{min_volatility_to_target_ratio:.2f}x -- unlikely to reach target before the time-exit"
                )
            else:
                reasons.append(result.get("notes", "insufficient price history"))
        result["reason"] = "; ".join(reasons)

    return result


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--best-margin-ratio", type=float,
                    help="max over all triggered conditions this cycle of (actual_value / threshold_value). "
                         "Required unless --batch.")
    p.add_argument("--required-margin-multiplier", type=float, required=True)

    p.add_argument("--daily-closes", type=parse_float_list, default=[],
                    help="split-adjusted daily closes, oldest first, up to and including yesterday. "
                         "Required per-candidate unless --batch.")
    p.add_argument("--min-bars", type=int, default=6,
                    help="minimum usable daily-close bars before the volatility check fails safe (default 6, "
                         "i.e. at least 5 daily returns)")
    p.add_argument("--max-holding-trading-days", type=int, required=True)
    p.add_argument("--target-pct", type=float,
                    help="this candidate's own take_profit target_pct (long_target_pct or short_target_pct). "
                         "Required unless --batch.")
    p.add_argument("--min-volatility-to-target-ratio", type=float, required=True)

    p.add_argument("--batch", action="store_true",
                    help="read a JSON array of per-candidate objects from stdin instead of a "
                         "single candidate from CLI flags -- see this script's own docstring")

    args = p.parse_args()

    if args.batch:
        try:
            candidates = json.load(sys.stdin)
        except json.JSONDecodeError as e:
            print(json.dumps({"error": f"invalid batch JSON on stdin: {e}"}), file=sys.stderr)
            sys.exit(1)

        results = []
        for c in candidates:
            symbol = c.get("symbol", "?")
            missing = [k for k in ("best_margin_ratio", "daily_closes", "target_pct") if k not in c]
            if missing:
                results.append({"symbol": symbol, "error": f"missing required field(s): {', '.join(missing)}"})
                continue
            res = compute_conviction_filter(
                best_margin_ratio=c["best_margin_ratio"],
                required_margin_multiplier=c.get("required_margin_multiplier", args.required_margin_multiplier),
                daily_closes=c["daily_closes"],
                min_bars=c.get("min_bars", args.min_bars),
                max_holding_trading_days=c.get("max_holding_trading_days", args.max_holding_trading_days),
                target_pct=c["target_pct"],
                min_volatility_to_target_ratio=c.get("min_volatility_to_target_ratio", args.min_volatility_to_target_ratio),
            )
            results.append({"symbol": symbol, **res})

        print(json.dumps(results))
        return

    if None in (args.best_margin_ratio, args.target_pct) or not args.daily_closes:
        print(json.dumps({"error": "--best-margin-ratio, --daily-closes, and --target-pct "
                                    "are all required unless --batch"}), file=sys.stderr)
        sys.exit(1)

    result = compute_conviction_filter(
        best_margin_ratio=args.best_margin_ratio,
        required_margin_multiplier=args.required_margin_multiplier,
        daily_closes=args.daily_closes,
        min_bars=args.min_bars,
        max_holding_trading_days=args.max_holding_trading_days,
        target_pct=args.target_pct,
        min_volatility_to_target_ratio=args.min_volatility_to_target_ratio,
    )
    print(json.dumps(result))


if __name__ == "__main__":
    main()
