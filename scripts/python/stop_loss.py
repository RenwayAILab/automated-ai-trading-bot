#!/usr/bin/env python3
# Part of RenwayAiLab
"""Compute the stop-loss reference price, stop_pct, and trigger decision
for one or more positions, per config/strategies/momentum_trade_rules.json/tasks/MOMENTUM_EXECUTION_TASK.md Step 5.

Sample standard deviation (ddof=1) is used for the volatility_scaled stdev,
the standard convention for a sample of daily returns (matches Excel
STDEV/pandas .std() default).

Two modes, sharing the exact same compute_stop_loss() logic so results
are always identical either way:

- Single-position CLI mode (default): pass --average-cost/--current-price/
  etc. as before, one position per invocation. Unchanged since this
  script's original version.
- Batch mode (--batch): process multiple positions in one process/one
  Bash call -- repeated
  one-Bash-call-per-symbol invocations were found to be the dominant driver of
  excessive turn count (and therefore token cost) in monitor/swing/momentum
  execution cycles. Global policy flags (--mode, --hard-stop-pct, etc.) still
  come from the CLI and apply to every position by default; a JSON array
  of per-position objects is read from stdin, one per position, each
  able to override any global flag by name (e.g. a swing position on the
  short side passing its own "hard_stop_pct") when that position's value
  genuinely differs from the sleeve-wide default. Required per-position
  keys: "symbol", "average_cost", "current_price". Optional per-position
  keys mirror the CLI flags below (snake_case, e.g. "daily_closes":
  [...], "take_profit_tier_fired": true, "daily_highs": [...],
  "trailing_high_since": "...", "trading_days_held": N, plus any
  global-flag override).
"""
import argparse
import json
import statistics
import sys

# Sanity bounds for --daily-highs, validated against a real incident: two
# real swing positions had their stop checks fed daily-highs values that
# get_equity_historicals shows were never real prices for either stock in
# the holding window -- the upstream data pull silently produced bogus
# numbers instead of failing the way the daily_closes path already does
# (compare the graceful "only N usable bars" fallback below), and both
# positions were sold on stop triggers that correct data would not have
# fired. These bounds are deliberately generous (not tuned to catch either
# incident's own over-cost magnitude, which a loose multiple can't
# distinguish from a real volatile rally) -- they exist as a backstop
# against a different scale of error (e.g. a wrong symbol's price entirely),
# while the --trading-days-held count check below is the one actually aimed
# at this incident's likely cause (a data pull returning the wrong number of
# bars).
DAILY_HIGH_SANITY_MAX_MULTIPLE = 2.5
DAILY_HIGH_SANITY_MIN_MULTIPLE = 0.3


def parse_float_list(s):
    if not s:
        return []
    return [float(x) for x in s.split(",")]


def compute_stop_loss(
    average_cost,
    current_price,
    mode,
    hard_stop_pct=None,
    post_tier_hard_stop_pct=None,
    volatility_multiplier=None,
    min_stop_pct=None,
    max_stop_pct=None,
    fallback_stop_pct=None,
    post_tier_min_stop_pct=None,
    post_tier_max_stop_pct=None,
    min_bars=10,
    daily_closes=None,
    take_profit_tier_fired=False,
    daily_highs=None,
    trailing_high_since=None,
    trading_days_held=None,
    profit_trail_activation_pct=None,
    profit_trail_hard_stop_pct=None,
    profit_trail_min_stop_pct=None,
    profit_trail_max_stop_pct=None,
):
    """Pure computation, no argparse/stdin/stdout -- both the single-CLI
    path and the batch path call this so results can never diverge
    between the two invocation styles."""
    daily_closes = daily_closes or []
    daily_highs = daily_highs or []

    if mode == "fixed" and hard_stop_pct is None:
        return {"error": "hard_stop_pct is required when mode is fixed"}
    if mode == "volatility_scaled" and None in (
        volatility_multiplier, min_stop_pct, max_stop_pct, fallback_stop_pct,
    ):
        return {"error": "volatility_multiplier/min_stop_pct/max_stop_pct/"
                          "fallback_stop_pct are all required when mode is volatility_scaled"}
    if take_profit_tier_fired and not daily_highs:
        return {"error": "daily_highs is required when take_profit_tier_fired is set"}
    if profit_trail_activation_pct is not None and not take_profit_tier_fired and not daily_highs:
        return {"error": "daily_highs is required when profit_trail_activation_pct is set"}

    # daily_highs input-sanity checks (see note above) --
    # only meaningful when daily_highs is actually going to be used below.
    if daily_highs and (take_profit_tier_fired or profit_trail_activation_pct is not None):
        if trading_days_held is not None and len(daily_highs) != trading_days_held:
            return {"error": (
                f"daily_highs has {len(daily_highs)} value(s) but trading_days_held "
                f"is {trading_days_held} -- expected the same count (settled bars from "
                f"entry through yesterday, plus one folded-in intraday high for today). "
                f"Treat this like a failed data pull rather than trusting a mismatched "
                f"daily_highs list."
            )}
        bad = [
            h for h in daily_highs
            if h > average_cost * DAILY_HIGH_SANITY_MAX_MULTIPLE
            or h < average_cost * DAILY_HIGH_SANITY_MIN_MULTIPLE
        ]
        if bad:
            return {"error": (
                f"daily_highs contains value(s) implausible against average_cost "
                f"{average_cost} (outside [{DAILY_HIGH_SANITY_MIN_MULTIPLE}x, "
                f"{DAILY_HIGH_SANITY_MAX_MULTIPLE}x]): {bad}. Treat this like a failed "
                f"data pull rather than trusting a corrupted daily_highs list."
            )}

    # Reference price
    profit_trail_activated = False
    if take_profit_tier_fired:
        stop_reference_basis = "trailing_high"
        stop_reference_price = max(daily_highs + [current_price])
    elif profit_trail_activation_pct is not None:
        running_high = max(daily_highs + [current_price])
        gain_from_cost = (running_high - average_cost) / average_cost
        if gain_from_cost >= profit_trail_activation_pct:
            profit_trail_activated = True
            stop_reference_basis = "trailing_high_profit_trail"
            stop_reference_price = running_high
        else:
            stop_reference_basis = "average_cost"
            stop_reference_price = average_cost
    else:
        stop_reference_basis = "average_cost"
        stop_reference_price = average_cost

    drawdown_pct = (stop_reference_price - current_price) / stop_reference_price

    result = {
        "stop_reference_basis": stop_reference_basis,
        "stop_reference_price": round(stop_reference_price, 6),
        "drawdown_pct": round(drawdown_pct, 6),
    }
    if trailing_high_since:
        result["trailing_high_since"] = trailing_high_since
    if profit_trail_activation_pct is not None and not take_profit_tier_fired:
        result["profit_trail_activated"] = profit_trail_activated

    stop_pct = None

    if mode == "fixed":
        # fixed mode always reports a stop_pct, regardless of drawdown sign
        if take_profit_tier_fired and post_tier_hard_stop_pct is not None:
            stop_pct = post_tier_hard_stop_pct
            result["stop_pct_clamp"] = "post_tier"
        elif profit_trail_activated and profit_trail_hard_stop_pct is not None:
            stop_pct = profit_trail_hard_stop_pct
            result["stop_pct_clamp"] = "profit_trail"
        else:
            stop_pct = hard_stop_pct
            result["stop_pct_clamp"] = "standard"
        result["stop_pct_used"] = round(stop_pct, 6)
    elif drawdown_pct <= 0:
        # volatility_scaled: skip the stdev computation on a gain, it could never trigger anyway
        result["stop_pct_used"] = None
        result["notes"] = "gain, stop not computed"
    else:  # volatility_scaled, drawdown positive
        if len(daily_closes) < min_bars:
            stop_pct = fallback_stop_pct
            result["stop_pct_used"] = round(stop_pct, 6)
            result["fallback_reason"] = (
                f"only {len(daily_closes)} usable bars available, below the {min_bars} minimum"
            )
        else:
            closes = daily_closes
            returns = [(closes[i] - closes[i - 1]) / closes[i - 1] for i in range(1, len(closes))]
            stdev = statistics.stdev(returns)  # sample stdev, ddof=1
            if take_profit_tier_fired and post_tier_max_stop_pct is not None:
                clamp_lo = (post_tier_min_stop_pct
                            if post_tier_min_stop_pct is not None else min_stop_pct)
                clamp_hi = post_tier_max_stop_pct
                result["stop_pct_clamp"] = "post_tier"
            elif profit_trail_activated and profit_trail_max_stop_pct is not None:
                clamp_lo = (profit_trail_min_stop_pct
                            if profit_trail_min_stop_pct is not None else min_stop_pct)
                clamp_hi = profit_trail_max_stop_pct
                result["stop_pct_clamp"] = "profit_trail"
            else:
                clamp_lo, clamp_hi = min_stop_pct, max_stop_pct
                result["stop_pct_clamp"] = "standard"
            stop_pct = max(clamp_lo, min(clamp_hi, volatility_multiplier * stdev))
            result["stdev_20d"] = round(stdev, 6)
            result["stop_pct_used"] = round(stop_pct, 6)

    triggered = stop_pct is not None and drawdown_pct >= stop_pct
    result["triggered"] = triggered
    result["action"] = "sell_full_position" if triggered else "hold_monitor"

    return result


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--average-cost", type=float, help="required unless --batch")
    p.add_argument("--current-price", type=float, help="required unless --batch")
    p.add_argument("--mode", choices=["fixed", "volatility_scaled"], required=True,
                    help="global policy flag, applies to every position in --batch mode too "
                         "unless a position overrides it")

    p.add_argument("--hard-stop-pct", type=float,
                    help="required when --mode fixed")
    p.add_argument("--post-tier-hard-stop-pct", type=float, default=None,
                    help="fixed-mode stop_pct to use once a take-profit tier has fired this "
                         "holding period (defaults to --hard-stop-pct when omitted) -- tightens "
                         "the trail so locked-in gains on the remaining shares are not "
                         "round-tripped on an ordinary pullback")

    p.add_argument("--volatility-multiplier", type=float,
                    help="required when --mode volatility_scaled")
    p.add_argument("--min-stop-pct", type=float,
                    help="required when --mode volatility_scaled")
    p.add_argument("--max-stop-pct", type=float,
                    help="required when --mode volatility_scaled")
    p.add_argument("--fallback-stop-pct", type=float,
                    help="required when --mode volatility_scaled")
    p.add_argument("--post-tier-min-stop-pct", type=float, default=None,
                    help="volatility_scaled clamp floor to use once a take-profit tier has fired "
                         "this holding period (defaults to --min-stop-pct when omitted)")
    p.add_argument("--post-tier-max-stop-pct", type=float, default=None,
                    help="volatility_scaled clamp ceiling to use once a take-profit tier has fired "
                         "this holding period -- tightens the trail so locked-in gains are not "
                         "round-tripped (falls back to --max-stop-pct when omitted)")
    p.add_argument("--min-bars", type=int, default=10,
                    help="minimum usable daily-close bars before falling back (default 10)")
    p.add_argument("--daily-closes", type=parse_float_list, default=[],
                    help="split-adjusted daily closes, oldest first, non-interpolated bars only, "
                         "up to and including yesterday. Only needed when mode=volatility_scaled "
                         "and drawdown is positive.")

    p.add_argument("--take-profit-tier-fired", action="store_true",
                    help="set if any take-profit tier has fired this holding period")
    p.add_argument("--daily-highs", type=parse_float_list, default=[],
                    help="daily high_price bars from the holding period's entry date through "
                         "yesterday. Required when --take-profit-tier-fired or "
                         "--profit-trail-activation-pct is set.")
    p.add_argument("--trailing-high-since", default=None,
                    help="entry date of the current holding period, passed through for logging")
    p.add_argument("--trading-days-held", type=int, default=None,
                    help="trading days held this holding period (see "
                         "DAILY_HIGH_SANITY note above) -- when set alongside --daily-highs, "
                         "the script requires len(daily_highs) == trading_days_held and returns "
                         "an error otherwise, since the calling task's own convention is to pull "
                         "settled bars from entry through yesterday (trading_days_held - 1 bars) "
                         "plus one folded-in intraday high for today (trading_days_held total). "
                         "Optional -- omit to skip this specific check (the magnitude sanity check "
                         "above still applies).")

    p.add_argument("--profit-trail-activation-pct", type=float, default=None,
                    help="gain-from-average-cost threshold, evaluated against the running high "
                         "(max of --daily-highs and --current-price) rather than --current-price "
                         "itself, that activates a tightened trailing stop BEFORE any take-profit "
                         "tier has fired. Lets a position that ran up and gave it back get "
                         "stopped out above breakeven instead of round-tripping all the way back "
                         "to the standard (average-cost) stop with no protection in between. "
                         "Ignored once --take-profit-tier-fired is set (that clamp always wins).")
    p.add_argument("--profit-trail-hard-stop-pct", type=float, default=None,
                    help="fixed-mode stop_pct to use once the profit-trail has activated "
                         "(defaults to --hard-stop-pct when omitted)")
    p.add_argument("--profit-trail-min-stop-pct", type=float, default=None,
                    help="volatility_scaled clamp floor to use once the profit-trail has activated "
                         "(defaults to --min-stop-pct when omitted)")
    p.add_argument("--profit-trail-max-stop-pct", type=float, default=None,
                    help="volatility_scaled clamp ceiling to use once the profit-trail has "
                         "activated (defaults to --max-stop-pct when omitted)")

    p.add_argument("--batch", action="store_true",
                    help="read a JSON array of per-position objects from stdin instead of a "
                         "single position from CLI flags -- see this script's own docstring")

    args = p.parse_args()

    global_kwargs = dict(
        mode=args.mode,
        hard_stop_pct=args.hard_stop_pct,
        post_tier_hard_stop_pct=args.post_tier_hard_stop_pct,
        volatility_multiplier=args.volatility_multiplier,
        min_stop_pct=args.min_stop_pct,
        max_stop_pct=args.max_stop_pct,
        fallback_stop_pct=args.fallback_stop_pct,
        post_tier_min_stop_pct=args.post_tier_min_stop_pct,
        post_tier_max_stop_pct=args.post_tier_max_stop_pct,
        min_bars=args.min_bars,
        profit_trail_activation_pct=args.profit_trail_activation_pct,
        profit_trail_hard_stop_pct=args.profit_trail_hard_stop_pct,
        profit_trail_min_stop_pct=args.profit_trail_min_stop_pct,
        profit_trail_max_stop_pct=args.profit_trail_max_stop_pct,
    )

    if args.batch:
        try:
            positions = json.load(sys.stdin)
        except json.JSONDecodeError as e:
            print(json.dumps({"error": f"invalid batch JSON on stdin: {e}"}), file=sys.stderr)
            sys.exit(1)

        results = []
        for pos in positions:
            symbol = pos.get("symbol", "?")
            if "average_cost" not in pos or "current_price" not in pos:
                results.append({"symbol": symbol, "error": "average_cost and current_price are required per position"})
                continue
            kwargs = dict(global_kwargs)
            # a position may override any global flag by name
            for key in list(kwargs.keys()):
                if key in pos:
                    kwargs[key] = pos[key]
            kwargs["average_cost"] = pos["average_cost"]
            kwargs["current_price"] = pos["current_price"]
            kwargs["daily_closes"] = pos.get("daily_closes", [])
            kwargs["take_profit_tier_fired"] = pos.get("take_profit_tier_fired", False)
            kwargs["daily_highs"] = pos.get("daily_highs", [])
            kwargs["trailing_high_since"] = pos.get("trailing_high_since")
            kwargs["trading_days_held"] = pos.get("trading_days_held")
            res = compute_stop_loss(**kwargs)
            results.append({"symbol": symbol, **res})

        print(json.dumps(results))
        return

    if args.average_cost is None or args.current_price is None:
        print(json.dumps({"error": "--average-cost and --current-price are required unless --batch"}), file=sys.stderr)
        sys.exit(1)

    result = compute_stop_loss(
        average_cost=args.average_cost,
        current_price=args.current_price,
        daily_closes=args.daily_closes,
        take_profit_tier_fired=args.take_profit_tier_fired,
        daily_highs=args.daily_highs,
        trailing_high_since=args.trailing_high_since,
        trading_days_held=args.trading_days_held,
        **global_kwargs,
    )
    if "error" in result:
        print(json.dumps(result), file=sys.stderr)
        sys.exit(1)
    print(json.dumps(result))


if __name__ == "__main__":
    main()
