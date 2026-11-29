#!/usr/bin/env python3
# Part of RenwayAiLab
"""Compute tiered take-profit firing for one or more positions, per
config/strategies/momentum_trade_rules.json/tasks/MOMENTUM_EXECUTION_TASK.md Step 5.

Gain tiers are evaluated in ascending gain_pct order; a tier already
fired this holding period is skipped, and a tier whose gain_pct is now
met is fired against the position's quantity as it stands after any
earlier tier fired in this same cycle has already reduced it.

The optional 52-week-high exit is evaluated AFTER the gain tiers, once
per holding period, against the quantity left after this cycle's gain
tiers. It is anchored to a price level (proximity to the trailing
252-trading-day high), not to a gain percentage.

Two modes, sharing the exact same compute_take_profit() logic so results
are always identical either way:

- Single-position CLI mode (default): pass --average-cost/--current-price/
  --quantity/--tiers/etc. as before, one position per invocation.
  Unchanged since this script's original version.
- Batch mode (--batch): process multiple positions in one process/one
  Bash call, for the same reason as stop_loss.py's own
  batch mode (see its docstring) -- a JSON array of per-position objects
  is read from stdin, one per position. Required per-position keys:
  "symbol", "average_cost", "current_price", "quantity", "tiers" (same
  "gain_pct:sell_fraction,..." string format as --tiers, already
  resolved per that position's own conviction). Optional per-position
  keys: "already_fired" (JSON array of gain_pct floats already fired
  this holding period), "high_52wk_trigger", "high_52wk_already_fired",
  plus "high_52wk_proximity_pct"/"high_52wk_sell_fraction" if they ever
  need to differ from the CLI's global defaults (they don't today --
  every position in a cycle shares config/strategies/momentum_trade_rules.json's single
  high_52wk_exit config).
"""
import argparse
import json
import sys


def parse_tiers(s):
    tiers = []
    for part in s.split(","):
        gain_pct_str, sell_fraction_str = part.split(":")
        tiers.append({"gain_pct": float(gain_pct_str), "sell_fraction": float(sell_fraction_str)})
    tiers.sort(key=lambda t: t["gain_pct"])
    return tiers


def parse_float_set(s):
    if not s:
        return set()
    return {float(x) for x in s.split(",")}


def compute_take_profit(
    average_cost,
    current_price,
    quantity,
    tiers,
    already_fired=None,
    high_52wk_trigger=None,
    high_52wk_proximity_pct=None,
    high_52wk_sell_fraction=None,
    high_52wk_already_fired=False,
):
    """Pure computation, no argparse/stdin/stdout -- both the single-CLI
    path and the batch path call this so results can never diverge
    between the two invocation styles. `tiers` is a list of
    {"gain_pct", "sell_fraction"} dicts (already sorted or not -- sorted
    here); `already_fired` is an iterable of gain_pct floats."""
    if average_cost <= 0:
        return {"error": "average_cost must be positive"}

    already_fired = set(already_fired or [])
    tiers = sorted(tiers, key=lambda t: t["gain_pct"])

    gain_pct = (current_price - average_cost) / average_cost

    tiers_status = []
    fired_this_cycle = []
    running_qty = quantity

    for tier in tiers:
        tier_already_fired = any(abs(tier["gain_pct"] - f) < 1e-9 for f in already_fired)
        if tier_already_fired:
            tiers_status.append({"gain_pct": tier["gain_pct"], "fired": True})
            continue
        if gain_pct >= tier["gain_pct"]:
            quantity_before = running_qty
            quantity_sold = quantity_before * tier["sell_fraction"]
            running_qty -= quantity_sold
            fired_this_cycle.append({
                "tier_gain_pct": tier["gain_pct"],
                "sell_fraction": tier["sell_fraction"],
                "quantity_before": round(quantity_before, 6),
                "quantity_sold": round(quantity_sold, 6),
            })
            tiers_status.append({"gain_pct": tier["gain_pct"], "fired": True})
        else:
            tiers_status.append({"gain_pct": tier["gain_pct"], "fired": False})

    # 52-week-high exit -- evaluated after the gain tiers, against the running quantity
    high_52wk_exit = {"applicable": high_52wk_trigger is not None, "triggered": False}
    if high_52wk_trigger is not None:
        if None in (high_52wk_proximity_pct, high_52wk_sell_fraction):
            return {"error": "high_52wk_proximity_pct and high_52wk_sell_fraction "
                              "are required with high_52wk_trigger"}
        threshold_price = high_52wk_proximity_pct * high_52wk_trigger
        high_52wk_exit.update({
            "reference_price": round(high_52wk_trigger, 6),
            "proximity_pct": high_52wk_proximity_pct,
            "threshold_price": round(threshold_price, 6),
            "sell_fraction": high_52wk_sell_fraction,
            "already_fired": high_52wk_already_fired,
        })
        if not high_52wk_already_fired and current_price >= threshold_price:
            quantity_before = running_qty
            quantity_sold = quantity_before * high_52wk_sell_fraction
            running_qty -= quantity_sold
            high_52wk_exit.update({
                "triggered": True,
                "quantity_before": round(quantity_before, 6),
                "quantity_sold": round(quantity_sold, 6),
            })

    triggered = len(fired_this_cycle) > 0 or high_52wk_exit["triggered"]

    return {
        "gain_pct": round(gain_pct, 6),
        "tiers_status": tiers_status,
        "fired_this_cycle": fired_this_cycle,
        "high_52wk_exit": high_52wk_exit,
        "triggered": triggered,
        "action": "sell_partial_position" if triggered else "hold_monitor",
    }


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--average-cost", type=float, help="required unless --batch")
    p.add_argument("--current-price", type=float, help="required unless --batch")
    p.add_argument("--quantity", type=float, help="position quantity as it stands right now, "
                    "before this cycle's tiers are evaluated -- required unless --batch")
    p.add_argument("--tiers", type=parse_tiers,
                    help="gain_pct:sell_fraction pairs, e.g. '0.15:0.25,0.30:0.25,0.50:0.25' -- the "
                         "caller has already resolved sell_fraction from "
                         "config/strategies/momentum_trade_rules.json take_profit.tiers[i].sell_fraction_by_conviction "
                         "for this position's current Momentum Scan conviction. Required unless --batch.")
    p.add_argument("--already-fired", type=parse_float_set, default=set(),
                    help="comma-separated gain_pct values already fired this holding period "
                         "(from a logs/jsonl/momentum/trade_log.jsonl lookup), e.g. '0.15'")

    p.add_argument("--high-52wk-trigger", type=float, default=None,
                    help="the trailing 252-trading-day high (split-adjusted daily highs, "
                         "cross-checked against get_equity_fundamentals.high_52_weeks); "
                         "presence of this arg enables the 52-week-high exit")
    p.add_argument("--high-52wk-proximity-pct", type=float, default=None,
                    help="fire the 52wk exit when current_price >= this * --high-52wk-trigger "
                         "(1.0 = at/above the prior high; 0.98 = ~2%% into the approach)")
    p.add_argument("--high-52wk-sell-fraction", type=float, default=None,
                    help="fraction of the post-gain-tier quantity to sell when the 52wk exit fires")
    p.add_argument("--high-52wk-already-fired", action="store_true",
                    help="set if the 52wk exit has already fired this holding period")

    p.add_argument("--batch", action="store_true",
                    help="read a JSON array of per-position objects from stdin instead of a "
                         "single position from CLI flags -- see this script's own docstring")

    args = p.parse_args()

    if args.batch:
        try:
            positions = json.load(sys.stdin)
        except json.JSONDecodeError as e:
            print(json.dumps({"error": f"invalid batch JSON on stdin: {e}"}), file=sys.stderr)
            sys.exit(1)

        results = []
        for pos in positions:
            symbol = pos.get("symbol", "?")
            missing = [k for k in ("average_cost", "current_price", "quantity", "tiers") if k not in pos]
            if missing:
                results.append({"symbol": symbol, "error": f"missing required field(s): {', '.join(missing)}"})
                continue
            res = compute_take_profit(
                average_cost=pos["average_cost"],
                current_price=pos["current_price"],
                quantity=pos["quantity"],
                tiers=parse_tiers(pos["tiers"]) if isinstance(pos["tiers"], str) else pos["tiers"],
                already_fired=pos.get("already_fired", []),
                high_52wk_trigger=pos.get("high_52wk_trigger", args.high_52wk_trigger),
                high_52wk_proximity_pct=pos.get("high_52wk_proximity_pct", args.high_52wk_proximity_pct),
                high_52wk_sell_fraction=pos.get("high_52wk_sell_fraction", args.high_52wk_sell_fraction),
                high_52wk_already_fired=pos.get("high_52wk_already_fired", False),
            )
            results.append({"symbol": symbol, **res})

        print(json.dumps(results))
        return

    if None in (args.average_cost, args.current_price, args.quantity, args.tiers):
        print(json.dumps({"error": "--average-cost, --current-price, --quantity, and --tiers "
                                    "are all required unless --batch"}), file=sys.stderr)
        sys.exit(1)

    result = compute_take_profit(
        average_cost=args.average_cost,
        current_price=args.current_price,
        quantity=args.quantity,
        tiers=args.tiers,
        already_fired=args.already_fired,
        high_52wk_trigger=args.high_52wk_trigger,
        high_52wk_proximity_pct=args.high_52wk_proximity_pct,
        high_52wk_sell_fraction=args.high_52wk_sell_fraction,
        high_52wk_already_fired=args.high_52wk_already_fired,
    )
    if "error" in result:
        print(json.dumps(result), file=sys.stderr)
        sys.exit(1)
    print(json.dumps(result))


if __name__ == "__main__":
    main()
