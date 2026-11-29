#!/usr/bin/env python3
# Part of RenwayAiLab
"""Compute breakout-pullback (or breakdown-bounce) watchlist state for one
or more candidates, per tasks/SWING_TASK.md Step 2 -- "flag the breakout,
buy the pullback," not the spike itself.

Design (validated against several real breakout/breakdown cases'
price/volume history before being built):

1. A candidate is FLAGGED (added to the watchlist, not bought) when a
   price move AND a volume spike both confirm together -- see Step 2a's
   own flagging logic, this script isn't involved yet at that point.
2. Every cycle after flagging, this script updates the running extreme
   price seen since flagging -- the HIGH for an upward breakout, the LOW
   for a downward breakdown (`direction`, see point 6 below) -- and
   computes how far price has retraced back toward the pre-move baseline,
   AS A FRACTION OF THE TOTAL MOVE from that baseline to the extreme --
   not a fixed percentage. This is what makes the entry zone scale
   itself: a small move gets a shallow retracement zone, a huge move gets
   a deep one, both landing near a standard 38.2%-61.8% technical
   retracement band.
3. Entry triggers only when ALL of these hold in the same cycle:
   - retracement_pct is within [effective_min_retracement, max_retracement]
     -- see point 3a below for effective_min_retracement
   - stabilized: current_price > prior_close (today ticked up) -- this
     check is IDENTICAL for both directions, not mirrored, because the
     trade being entered is a LONG position either way: for an upward
     breakout's pullback phase, an up-day confirms the correction (which
     was a decline) has ended and price is turning back toward the
     original uptrend; for a downward breakdown's bounce phase, an
     up-day confirms the bounce (which IS the setup being bought) is
     still genuinely underway, not just a one-tick dead-cat blip. Same
     literal formula, different role in the story, because "buy long on
     an up-day" is true in both cases.
   - volume has calmed back down: current_volume <= volume_calm_multiple
     * avg_volume_30d (not still elevated/panicky) -- also identical for
     both directions. A downward breakdown's volume characteristically dries
     up once price reaches a bottom-like level (sellers exhausted) --
     this is the SAME dynamic the upward model already uses (volume
     calming after a breakout's initial frenzy), not a new formula.
3a. **Volume-decline floor relaxation** (validated against real cases
    before being added): a big, liquid, low-beta name can have
    a genuine, real move with a much smaller total size than a
    speculative small-cap -- 38.2% of a small move is a very
    shallow absolute retracement, and near the band's edge the price-only
    test alone can be a coin-flip. Volume dying off from its own peak
    (the flagging day's own volume) is an independent, genuine signal
    that the initial buying/selling frenzy has passed, even before price
    has retraced as much as the standard band expects -- true for a
    volume spike on a breakout OR a breakdown alike, same mechanism, no
    direction-specific change needed. So: if `peak_volume` is provided
    and current_volume has declined to `volume_decline_trigger_pct`
    (default 50%) or more off that peak, `effective_min_retracement`
    drops to `relaxed_min_retracement` (default 15%) instead of the
    normal `min_retracement` (38.2%) -- the ceiling, invalidation, and
    stabilization requirement are never relaxed, only the floor.
4. Invalidated (drop from watchlist, never buy) if retracement_pct
   exceeds invalidation_retracement -- the move has essentially fully
   round-tripped back to its pre-move baseline. For an upward breakout
   this means the thesis is dead (don't buy a failed breakout on its way
   further down); for a downward breakdown this means the discount is
   gone (the bounce has already erased the whole decline, so there's no
   real "buy the dip" entry left to take -- chasing it here is just
   buying back at the pre-crash price with no edge).
5. Expired (drop from watchlist, never buy) if days_watched reaches
   max_days_watched without ever triggering -- the retracement never came
   cleanly within a reasonable window.
6. **Direction**: `direction`
   is `"up"` (default, existing behavior, unchanged) or `"down"`. For
   `"up"`, `breakout_high` tracks the running HIGH since flagging and
   `baseline_price` is the pre-breakout (lower) anchor -- buy the
   pullback down off a spike. For `"down"`, the SAME `breakout_high`
   field instead tracks the running LOW since flagging (kept as one field
   name rather than a separate `breakdown_low` to avoid forking the
   watchlist-file schema) and `baseline_price` is the pre-breakdown
   (higher) anchor -- buy the bounce up off a crash, once it's retraced
   38.2%-61.8% of the decline, the same confidence-building logic as the
   upward model, mirrored: don't buy the falling knife itself, buy a
   confirmed bounce off it. Every other check (stabilized, volume_calm,
   the 3a relaxation, invalidation, expiry) is IDENTICAL in formula for
   both directions -- only which extreme is tracked and the sign of the
   retracement calculation differ. tasks/SWING_TASK.md's own Step 2 is
   wired up to call this in `direction="down"` mode too, with its own
   flagging trigger for a downward price move.

Two modes, sharing the exact same compute_breakout_pullback() logic so
results are always identical either way:

- Single-candidate CLI mode (default): one candidate per invocation.
- Batch mode (--batch): process every watchlist candidate in one
  process/one Bash call -- a JSON array of per-candidate objects read
  from stdin. Required per-candidate keys: "symbol", "baseline_price",
  "breakout_high" (the value carried in from the watchlist file, BEFORE
  this cycle's update -- the running HIGH for direction="up", or the
  running LOW for direction="down"), "current_price", "current_volume",
  "avg_volume_30d", "prior_close", "days_watched". Optional per-candidate
  keys: "direction" ("up" or "down", defaults to "up" if omitted -- fully
  backward compatible with every existing watchlist entry, which has no
  such field today) and "peak_volume" (the flagging day's own volume --
  enables the volume-decline floor relaxation in point 3a; omit to
  disable it for that candidate and use the normal min_retracement floor
  only). Global threshold flags stay on the CLI and apply to every
  candidate, overridable per-candidate by name if a value ever needs to
  differ.
"""
import argparse
import json
import sys


def compute_breakout_pullback(
    baseline_price,
    breakout_high,
    current_price,
    current_volume,
    avg_volume_30d,
    prior_close,
    days_watched,
    direction="up",
    min_retracement=0.382,
    max_retracement=0.618,
    invalidation_retracement=0.786,
    volume_calm_multiple=1.3,
    max_days_watched=20,
    peak_volume=None,
    volume_decline_trigger_pct=0.5,
    relaxed_min_retracement=0.15,
):
    """Pure computation, no argparse/stdin/stdout -- both the single-CLI
    path and the batch path call this so results can never diverge
    between the two invocation styles."""
    if baseline_price <= 0:
        return {"error": "baseline_price must be positive"}
    if direction not in ("up", "down"):
        return {"error": f"direction must be 'up' or 'down', got {direction!r}"}

    if direction == "up":
        new_extreme = max(breakout_high, current_price)
        total_move = new_extreme - baseline_price
        if total_move <= 0:
            # current_price/breakout_high never actually exceeded baseline --
            # shouldn't happen if flagging required a genuine upward move, but
            # fail safe rather than divide by zero or report a nonsense fraction.
            return {
                "error": "breakout_high does not exceed baseline_price -- "
                         "this candidate was never a genuine upward breakout"
            }
        retracement_pct = (new_extreme - current_price) / total_move
    else:
        new_extreme = min(breakout_high, current_price)
        total_move = baseline_price - new_extreme
        if total_move <= 0:
            # mirror of the up-case check: the tracked low never actually
            # fell below baseline -- this wasn't a genuine downward move.
            return {
                "error": "breakout_high (the tracked low) does not fall below "
                         "baseline_price -- this candidate was never a genuine "
                         "downward breakdown"
            }
        retracement_pct = (current_price - new_extreme) / total_move

    volume_decline_pct = None
    effective_min_retracement = min_retracement
    if peak_volume is not None and peak_volume > 0:
        volume_decline_pct = (peak_volume - current_volume) / peak_volume
        if volume_decline_pct >= volume_decline_trigger_pct:
            effective_min_retracement = min(min_retracement, relaxed_min_retracement)

    in_band = effective_min_retracement <= retracement_pct <= max_retracement
    invalidated = retracement_pct > invalidation_retracement
    expired = days_watched >= max_days_watched
    stabilized = current_price > prior_close
    volume_calm = current_volume <= volume_calm_multiple * avg_volume_30d

    triggered = in_band and stabilized and volume_calm and not invalidated and not expired

    if triggered:
        action = "enter_pullback" if direction == "up" else "enter_bounce"
    elif invalidated:
        action = "invalidated_remove"
    elif expired:
        action = "expired_remove"
    else:
        action = "hold_watching"

    result = {
        "direction": direction,
        "breakout_high": round(new_extreme, 6),
        "total_move_pct": round(total_move / baseline_price, 6),
        "retracement_pct": round(retracement_pct, 6),
        "effective_min_retracement": effective_min_retracement,
        "in_band": in_band,
        "stabilized": stabilized,
        "volume_calm": volume_calm,
        "invalidated": invalidated,
        "expired": expired,
        "days_watched": days_watched,
        "triggered": triggered,
        "action": action,
    }
    if volume_decline_pct is not None:
        result["volume_decline_pct"] = round(volume_decline_pct, 6)
    return result


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--baseline-price", type=float, help="required unless --batch")
    p.add_argument("--breakout-high", type=float,
                    help="required unless --batch -- the running HIGH since flagging for "
                         "--direction up, or the running LOW for --direction down")
    p.add_argument("--current-price", type=float, help="required unless --batch")
    p.add_argument("--current-volume", type=float, help="required unless --batch")
    p.add_argument("--avg-volume-30d", type=float, help="required unless --batch")
    p.add_argument("--prior-close", type=float, help="required unless --batch")
    p.add_argument("--days-watched", type=int, help="trading days since this candidate was flagged, "
                    "required unless --batch")
    p.add_argument("--direction", choices=("up", "down"), default="up",
                    help="'up' (default): buy the pullback off an upward breakout. "
                         "'down': buy the bounce off a downward breakdown.")

    p.add_argument("--min-retracement", type=float, default=0.382)
    p.add_argument("--max-retracement", type=float, default=0.618)
    p.add_argument("--invalidation-retracement", type=float, default=0.786)
    p.add_argument("--volume-calm-multiple", type=float, default=1.3)
    p.add_argument("--max-days-watched", type=int, default=20)
    p.add_argument("--peak-volume", type=float, default=None,
                    help="the flagging day's own volume -- optional, enables the volume-decline "
                         "floor relaxation (point 3a in this script's docstring). Omit to disable "
                         "it and use --min-retracement only.")
    p.add_argument("--volume-decline-trigger-pct", type=float, default=0.5,
                    help="relax the retracement floor once current volume has declined this much "
                         "off --peak-volume (default 0.5 = 50%% decline)")
    p.add_argument("--relaxed-min-retracement", type=float, default=0.15,
                    help="the relaxed floor used once --volume-decline-trigger-pct is met")

    p.add_argument("--batch", action="store_true",
                    help="read a JSON array of per-candidate objects from stdin instead of a "
                         "single candidate from CLI flags -- see this script's own docstring")

    args = p.parse_args()

    global_kwargs = dict(
        direction=args.direction,
        min_retracement=args.min_retracement,
        max_retracement=args.max_retracement,
        invalidation_retracement=args.invalidation_retracement,
        volume_calm_multiple=args.volume_calm_multiple,
        max_days_watched=args.max_days_watched,
        peak_volume=args.peak_volume,
        volume_decline_trigger_pct=args.volume_decline_trigger_pct,
        relaxed_min_retracement=args.relaxed_min_retracement,
    )

    if args.batch:
        try:
            candidates = json.load(sys.stdin)
        except json.JSONDecodeError as e:
            print(json.dumps({"error": f"invalid batch JSON on stdin: {e}"}), file=sys.stderr)
            sys.exit(1)

        results = []
        for c in candidates:
            symbol = c.get("symbol", "?")
            required = ("baseline_price", "breakout_high", "current_price",
                        "current_volume", "avg_volume_30d", "prior_close", "days_watched")
            missing = [k for k in required if k not in c]
            if missing:
                results.append({"symbol": symbol, "error": f"missing required field(s): {', '.join(missing)}"})
                continue
            kwargs = dict(global_kwargs)
            for key in list(kwargs.keys()):
                if key in c:
                    kwargs[key] = c[key]
            res = compute_breakout_pullback(
                baseline_price=c["baseline_price"],
                breakout_high=c["breakout_high"],
                current_price=c["current_price"],
                current_volume=c["current_volume"],
                avg_volume_30d=c["avg_volume_30d"],
                prior_close=c["prior_close"],
                days_watched=c["days_watched"],
                **kwargs,
            )
            results.append({"symbol": symbol, **res})

        print(json.dumps(results))
        return

    required_args = (args.baseline_price, args.breakout_high, args.current_price,
                      args.current_volume, args.avg_volume_30d, args.prior_close, args.days_watched)
    if None in required_args:
        print(json.dumps({"error": "--baseline-price, --breakout-high, --current-price, "
                                    "--current-volume, --avg-volume-30d, --prior-close, and "
                                    "--days-watched are all required unless --batch"}), file=sys.stderr)
        sys.exit(1)

    result = compute_breakout_pullback(
        baseline_price=args.baseline_price,
        breakout_high=args.breakout_high,
        current_price=args.current_price,
        current_volume=args.current_volume,
        avg_volume_30d=args.avg_volume_30d,
        prior_close=args.prior_close,
        days_watched=args.days_watched,
        **global_kwargs,
    )
    if "error" in result:
        print(json.dumps(result), file=sys.stderr)
        sys.exit(1)
    print(json.dumps(result))


if __name__ == "__main__":
    main()
