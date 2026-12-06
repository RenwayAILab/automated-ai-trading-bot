"""Dry-run trade ledger -- builds operations/dry_run/ from the sleeves' own trade logs.

Part of RenwayAiLab. Pure stdlib, no broker calls: it only reads what each
sleeve already logged. Every `"stage": "order"` line that was a would-be
trade (`would_execute: true` and not actually placed -- i.e. mode `dry_run`,
or `live_blocked_insufficient_cycles`) becomes one ledger row:

  buy  -> quantity + price = the logged `quote_ask`  (a buy fills near the ask)
  sell -> quantity + price = the logged `quote_bid`  (a sell fills near the bid)

Sources: momentum + swing trade logs, plus operations/dry_run/momentum_paper_exits.jsonl
(paper stop-loss/take-profit sells and bid-priced marks for momentum, written by
tasks/MOMENTUM_PAPER_EXITS_TASK.md).

Outputs (operations/ is gitignored -- local-only, never commit):
  operations/dry_run/ledger.jsonl    append-only, one row per would-be order,
                                     deduped by source line, safe to re-run
  operations/dry_run/positions.json  rebuilt from the full ledger every run:
                                     open paper positions per sleeve (average
                                     cost at ask) and realized paper P&L
                                     (sell bid minus average cost)

Usage (from repo root):  python scripts/python/dry_run_ledger.py [--repo PATH]
"""

import argparse
import json
import os
from datetime import datetime

# (sleeve, log) pairs. momentum_paper_exits.jsonl is written by
# tasks/MOMENTUM_PAPER_EXITS_TASK.md: momentum's own spec only evaluates
# exits on REAL shares, so in dry_run its paper positions would otherwise
# never be sold. That task also writes "stage": "mark" lines (bid-priced
# snapshots) used below for unrealized P&L.
SOURCES = [
    ("momentum", "logs/jsonl/momentum/trade_log.jsonl"),
    ("swing", "logs/jsonl/swing/trade_log_swing.jsonl"),
    ("momentum", "operations/dry_run/momentum_paper_exits.jsonl"),
]
SLEEVES = sorted({s for s, _ in SOURCES})
PAPER_EXITS = "operations/dry_run/momentum_paper_exits.jsonl"
SWING_LOG = "logs/jsonl/swing/trade_log_swing.jsonl"


def num(v):
    try:
        return float(v)
    except (TypeError, ValueError):
        return None


def read_jsonl(path):
    rows = []
    if not os.path.exists(path):
        return rows
    with open(path, encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            line = line.strip()
            if not line:
                continue
            try:
                rows.append(json.loads(line))
            except json.JSONDecodeError:
                print(f"warning: {path}:{n} is not valid JSON -- skipped")
    return rows


def is_would_be_order(e):
    # Momentum Execution marks paper orders with would_execute: true. Swing (tasks/SWING_TASK.md)
    # logs them as mode: "dry_run", placed: false, with no would_execute field -- accepted too
    # (fix 2026-12-04: swing's first paper buys, SNOW/RKT, were silently missing from the ledger).
    return (
        e.get("stage") == "order"
        and (e.get("would_execute") is True or e.get("mode") == "dry_run")
        and e.get("placed") is not True
        and e.get("action") in ("buy", "sell")
    )


def ct_timestamp(rel, e):
    """Ledger timestamps are America/Chicago, matching both sleeves' own trade logs
    (tasks/*.md stamp with TZ='America/Chicago'). momentum_paper_exits.jsonl lines
    written before 2026-12-02 were stamped in America/Los_Angeles; those lack
    "tz": "America/Chicago" and are shifted +2h here (PT and CT share DST dates).
    Without this, a 07:46 PT paper sell sorted BEFORE an 08:51 CT (06:51 PT) buy."""
    ts = e.get("timestamp")
    if rel != PAPER_EXITS or e.get("tz") == "America/Chicago" or not ts:
        return ts
    try:
        h, m, s = (int(x) for x in ts.split(":"))
    except ValueError:
        return ts
    return f"{h + 2:02d}:{m:02d}:{s:02d}"  # market-hours only, never crosses midnight


def to_ledger_row(sleeve, e, rel=None):
    action = e["action"]
    price_key = "quote_ask" if action == "buy" else "quote_bid"
    price = num(e.get(price_key))
    qty = num(e.get("quantity"))
    if qty is None:
        qty = num(e.get("estimated_quantity"))
    amount = num(e.get("dollar_amount"))
    if qty is None and amount is not None and price:
        qty = amount / price
    if amount is None and qty is not None and price is not None:
        amount = qty * price
    reason = e.get("sell_reason") or e.get("reason") or e.get("position_action")
    return {
        "date": e.get("date"),
        "timestamp": ct_timestamp(rel, e),
        "timestamp_tz": "America/Chicago",
        "sleeve": sleeve,
        "symbol": e.get("symbol"),
        "action": action,
        "quantity": round(qty, 6) if qty is not None else None,
        "price": price,
        "price_basis": "ask" if action == "buy" else "bid",
        "amount_usd": round(amount, 2) if amount is not None else None,
        "mode": e.get("mode"),
        "reason": reason,
        "proposal_date": e.get("proposal_date"),
        "missing": [k for k, v in (("quantity", qty), ("price", price)) if v is None] or None,
        "source": f"{sleeve}|{e.get('date')}|{e.get('timestamp')}|{e.get('symbol')}|{action}",
    }


def build_positions(ledger, marks=None):
    marks = marks or {}
    pos, realized, warnings = {}, [], []
    for r in sorted(ledger, key=lambda r: (r["date"] or "", r["timestamp"] or "")):
        key = (r["sleeve"], r["symbol"])
        qty, price = r["quantity"], r["price"]
        if qty is None or price is None:
            warnings.append(f"{r['source']}: missing {r['missing']} -- not applied to positions")
            continue
        p = pos.setdefault(key, {"sleeve": r["sleeve"], "symbol": r["symbol"], "quantity": 0.0,
                                 "avg_cost": 0.0, "first_buy_date": r["date"],
                                 "first_buy_timestamp": r["timestamp"]})
        if r["action"] == "buy":
            if p["quantity"] <= 1e-9:
                p["first_buy_date"] = r["date"]
                p["first_buy_timestamp"] = r["timestamp"]
            total = p["quantity"] * p["avg_cost"] + qty * price
            p["quantity"] += qty
            p["avg_cost"] = total / p["quantity"]
        else:
            sold = min(qty, p["quantity"])
            if qty - sold > 1e-6:
                warnings.append(f"{r['source']}: sells {qty} but only {p['quantity']:.6f} held on paper -- "
                                f"excess ignored (position not opened in this ledger)")
            if sold > 0:
                pnl = (price - p["avg_cost"]) * sold
                realized.append({"date": r["date"], "sleeve": r["sleeve"], "symbol": r["symbol"],
                                 "quantity": round(sold, 6), "avg_cost": round(p["avg_cost"], 4),
                                 "sell_price": price, "pnl_usd": round(pnl, 2),
                                 "pnl_pct": round(price / p["avg_cost"] - 1, 4) if p["avg_cost"] else None,
                                 "reason": r["reason"]})
                p["quantity"] -= sold
    open_pos = []
    for p in pos.values():
        if p["quantity"] <= 1e-6:
            continue
        o = {**p, "quantity": round(p["quantity"], 6), "avg_cost": round(p["avg_cost"], 4),
             "cost_basis_usd": round(p["quantity"] * p["avg_cost"], 2)}
        m = marks.get((p["sleeve"], p["symbol"]))
        if m and num(m.get("quote_bid")) and m.get("date", "") >= p["first_buy_date"]:
            bid = num(m["quote_bid"])
            o.update(last_mark_date=m.get("date"), last_mark_timestamp=m.get("timestamp"), last_bid=bid,
                     market_value_usd=round(p["quantity"] * bid, 2),
                     unrealized_pnl_usd=round(p["quantity"] * (bid - p["avg_cost"]), 2),
                     unrealized_pnl_pct=round(bid / p["avg_cost"] - 1, 4) if p["avg_cost"] else None)
        open_pos.append(o)
    by_sleeve = {}
    for s in sorted({r["sleeve"] for r in ledger} | set(SLEEVES)):
        rs = [x for x in realized if x["sleeve"] == s]
        op = [x for x in open_pos if x["sleeve"] == s]
        by_sleeve[s] = {
            "buys": sum(1 for r in ledger if r["sleeve"] == s and r["action"] == "buy"),
            "sells": sum(1 for r in ledger if r["sleeve"] == s and r["action"] == "sell"),
            "open_positions": len(op),
            "open_cost_basis_usd": round(sum(x["cost_basis_usd"] for x in op), 2),
            "realized_pnl_usd": round(sum(x["pnl_usd"] for x in rs), 2),
            "unrealized_pnl_usd": round(sum(x.get("unrealized_pnl_usd", 0) for x in op), 2),
            "unmarked_positions": sum(1 for x in op if "last_bid" not in x),
            "closed_wins": sum(1 for x in rs if x["pnl_usd"] > 0),
            "closed_losses": sum(1 for x in rs if x["pnl_usd"] < 0),
        }
    return {
        "generated_at": datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
        "note": "Paper positions only, rebuilt from ledger.jsonl. Prices are pre-trade quotes "
                "(buy=ask, sell=bid), not fills. Unrealized P&L uses the latest bid-priced 'mark' line "
                "from momentum_paper_exits.jsonl, or the latest swing stop_loss current_price (last trade), "
                "where one exists. Swing also keeps its own book in operations/tests/dry_run_positions.json.",
        "summary": by_sleeve,
        "open_positions": sorted(open_pos, key=lambda x: (x["sleeve"], x["symbol"])),
        "realized": realized,
        "warnings": warnings,
    }


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--repo", default=".", help="repo root (default: current directory)")
    args = ap.parse_args()
    root = os.path.abspath(args.repo)
    out_dir = os.path.join(root, "operations", "dry_run")
    os.makedirs(out_dir, exist_ok=True)
    ledger_path = os.path.join(out_dir, "ledger.jsonl")

    ledger = read_jsonl(ledger_path)
    seen = {r["source"] for r in ledger}
    # Restatements (added 2026-12-02): {"<source key>": {"drop": true} | {"amount_usd": X,
    # "quantity": Y}, "note": "..."}. Used to restate paper buys that Momentum Execution made
    # before its dry-run paper-book overlay existed (it re-bought repeat proposals as new
    # positions). Applied whenever a row is first built, so the trade logs stay untouched and
    # a rebuild from scratch (delete ledger.jsonl) reproduces the restated book.
    overrides_path = os.path.join(out_dir, "ledger_overrides.json")
    overrides = {}
    if os.path.exists(overrides_path):
        with open(overrides_path, encoding="utf-8") as f:
            overrides = {k: v for k, v in json.load(f).items() if not k.startswith("_")}
    new_rows = []
    for sleeve, rel in SOURCES:
        for e in read_jsonl(os.path.join(root, rel)):
            if is_would_be_order(e):
                row = to_ledger_row(sleeve, e, rel)
                if row["source"] in seen:
                    continue
                seen.add(row["source"])
                ov = overrides.get(row["source"])
                if ov and ov.get("drop"):
                    continue
                if ov:
                    row.update(original_amount_usd=row["amount_usd"], original_quantity=row["quantity"],
                               amount_usd=ov["amount_usd"], quantity=ov["quantity"], restated=ov.get("note", True))
                new_rows.append(row)

    new_rows.sort(key=lambda r: (r["date"] or "", r["timestamp"] or ""))
    if new_rows:
        with open(ledger_path, "a", encoding="utf-8", newline="\n") as f:
            for r in new_rows:
                f.write(json.dumps(r) + "\n")
    ledger += new_rows

    marks = {}
    for e in read_jsonl(os.path.join(root, PAPER_EXITS)):
        if e.get("stage") == "mark" and e.get("symbol"):
            e = {**e, "timestamp": ct_timestamp(PAPER_EXITS, e)}
            k = ("momentum", e["symbol"])
            if (e.get("date", ""), e.get("timestamp", "")) >= (marks.get(k, {}).get("date", ""), marks.get(k, {}).get("timestamp", "")):
                marks[k] = e
    # Swing marks: its own stop_loss lines carry current_price (last trade), each swing cycle.
    for e in read_jsonl(os.path.join(root, SWING_LOG)):
        if e.get("stage") == "stop_loss" and e.get("symbol") and num(e.get("current_price")) is not None:
            k = ("swing", e["symbol"])
            if (e.get("date", ""), e.get("timestamp", "")) >= (marks.get(k, {}).get("date", ""), marks.get(k, {}).get("timestamp", "")):
                marks[k] = {**e, "quote_bid": e["current_price"]}
    positions = build_positions(ledger, marks)
    with open(os.path.join(out_dir, "positions.json"), "w", encoding="utf-8", newline="\n") as f:
        json.dump(positions, f, indent=2)
        f.write("\n")

    print(f"ledger: +{len(new_rows)} new row(s), {len(ledger)} total -> {ledger_path}")
    for r in new_rows:
        print(f"  {r['date']} {r['timestamp']} {r['sleeve']:8} {r['action']:4} {r['symbol']:6} "
              f"qty={r['quantity']} @ {r['price']} ({r['price_basis']}) ${r['amount_usd']}")
    for s, v in positions["summary"].items():
        print(f"{s}: {v}")
    for w in positions["warnings"]:
        print(f"warning: {w}")


if __name__ == "__main__":
    main()
