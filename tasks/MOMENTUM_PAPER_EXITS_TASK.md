# Momentum Paper Exits — Dry-Run Stop-Loss / Take-Profit on Paper Positions (Automated Intraday Task)

Added 2026-11-28 for the first dry-run week on the Windows deployment.
Run by `scripts/windows/momentum_paper_exits_run.ps1` (mirror:
`scripts/shell/momentum_paper_exits_run.sh`) at **7:45am and 12:45pm PT,
weekdays**. That's after each Momentum Execution cycle (6:50am, 12:15pm)
has had time to finish, and the 12:45pm run is before the 1:05pm
DryRunLedger task and the 1:00pm close.

**Why this exists.** `tasks/MOMENTUM_EXECUTION_TASK.md` Step 5 only
evaluates stop-loss/take-profit against **real** shares
(`get_equity_positions` + its own ownership check, which explicitly
ignores `dry_run` entries). So while `execution.mode` is `"dry_run"`,
momentum logs paper **buys** but never paper **sells**, and its paper
book would only ever grow. This task closes that gap. It applies the
same Step 5 exit rules, through the same scripts and the same config,
to the paper positions in `operations/dry_run/positions.json`, and it
writes the resulting would-be sells (priced at the **bid**) where
`scripts/python/dry_run_ledger.py` picks them up.

**This is a measurement tool, not a trading path.** It never places,
reviews, or cancels an order, never reads or writes
`logs/jsonl/momentum/trade_log.jsonl`, and never changes any config.

## Step 0 — Gate (every run)

1. Read `config/strategies/momentum_trade_rules.json` fresh. If
   `execution.mode` is **not** `"dry_run"`, stop immediately and append
   `{"date": ..., "timestamp": ..., "stage": "skipped", "reason": "execution.mode is <mode> -- paper exits only run in dry_run"}`
   to `operations/dry_run/momentum_paper_exits.jsonl`. Once live, real
   exits exist, and paper exits here would double-count.
2. Today's date: `TZ='America/Chicago' date +'%Y-%m-%d %A'` (same clock as Momentum Execution). If it's
   a weekend or listed in `market_calendar.closed_dates_<year>`, stop.
   Log nothing.
3. Refresh the paper book: `python scripts/python/dry_run_ledger.py`.
   This pulls any new paper buys from this morning's Momentum Execution
   cycle into `operations/dry_run/positions.json`.
4. Take every `open_positions` entry with `"sleeve": "momentum"`. **If
   there are none, stop here.** Append one
   `{"date", "timestamp", "stage": "cycle_summary", "open_paper_positions": 0}`
   line and make no Robinhood calls at all.

For each paper position, the inputs map as follows:
- average cost = `avg_cost`
- quantity = `quantity`
- holding-period entry date/time = `first_buy_date` / `first_buy_timestamp`
  (use these for `--trailing-high-since` and the intraday-high window)

## Step 1 — Fresh prices (one batched call)

One `get_equity_quotes` call for all paper symbols. Use
`last_trade_price` as `current_price` for the trigger evaluation (the
same "fresh quote" Step 5 uses). Record `bid_price` as `quote_bid`, the
price any paper sell is booked at. If `bid_price` is missing or 0, use
`last_trade_price` and note `"bid_unavailable": true`.

## Step 2 — Stop-loss check

Follow `tasks/MOMENTUM_EXECUTION_TASK.md` "Stop-loss check" exactly:
same `get_equity_historicals` inputs (daily closes, daily highs since
entry, today's intraday high folded in from the entry timestamp, and
`--trading-days-held`), same `python scripts/python/stop_loss.py ...`
invocation with the same config values. Batch the historicals pulls up
to 10 symbols per call. Only two substitutions apply:
- **Tier-fired history** comes from `operations/dry_run/momentum_paper_exits.jsonl`,
  never the real trade log. A tier has fired if this file has a
  `"stage": "take_profit", "triggered": true` line for this symbol
  dated on or after `first_buy_date`. That scope is this paper holding
  period.
- **Script failure or `{"error": ...}`**: log the stop_loss line with
  `"action": "check_manually"` and the error text, and skip this
  position this run. There's no entries-halt to set, since this task
  makes no entries.

## Step 3 — Take-profit check

Follow `tasks/MOMENTUM_EXECUTION_TASK.md` "Take-profit check" exactly,
with the 52-week-high exit included when enabled. Same
`python scripts/python/take_profit.py ...` invocation, and the same
already-fired lookup scoped to this file (substitution above). Use the
same prices and quantity as Step 2, from before any sell this run.

**Conviction for `--tiers`:** the symbol's `thesis` line in today's
`operations/pending/pending_proposals.jsonl`. If the symbol has no
thesis today, use the `conviction` on its most recent paper buy in
`logs/jsonl/momentum/trade_log.jsonl` (read-only). If neither exists,
use `"medium"` and note `"conviction_source": "default_medium"`.

If the stop-loss triggered in Step 2, the position is fully exited.
Skip take-profit sells for it, but still log the take_profit evaluation
line for the audit trail.

## Step 4 — Log (append-only to `operations/dry_run/momentum_paper_exits.jsonl`)

Every line gets `"date"`, a real `"timestamp"` (`TZ='America/Chicago' date +'%H:%M:%S'` --
Chicago time, the same clock Momentum Execution stamps its paper buys with, so the ledger
orders buys and sells correctly), `"tz": "America/Chicago"`, and `"paper": true`. Lines
written before 2026-12-02 used Pacific time and have no `"tz"`; `dry_run_ledger.py`
shifts those +2h. Per position, in this order:

1. The `"stage": "stop_loss"` line and `"stage": "take_profit"` line(s).
   Use the same fields `tasks/MOMENTUM_EXECUTION_TASK.md` logs for these,
   including `daily_highs`/`daily_highs_count`/`trading_days_held`.
2. For **each** sell decided (stop-loss full exit, each fired gain tier,
   52-week-high exit), one order line:
   `{"date", "timestamp", "symbol", "stage": "order", "mode": "dry_run", "action": "sell", "sell_reason": "stop_loss|take_profit|high_52wk_exit", "quantity": <quantity_sold, or full quantity for a stop>, "quote_bid": <bid>, "would_execute": true, "placed": false, "paper": true, "avg_cost": <avg_cost>}`.
   Give each order line a distinct timestamp. Wait at least 1 second
   between them, since the ledger dedupes on date+timestamp+symbol+action.
3. One mark line, after any sells:
   `{"date", "timestamp", "symbol", "stage": "mark", "quantity": <quantity remaining after this run's sells>, "avg_cost", "quote_bid", "last_trade_price", "market_value_usd", "unrealized_pnl_usd", "unrealized_pnl_pct", "paper": true}`.
   If the position was fully exited, write quantity 0.

Then one `{"date", "timestamp", "stage": "cycle_summary", "open_paper_positions": N, "paper_sells": N}` line.

## Step 5 — Refresh the ledger

Run `python scripts/python/dry_run_ledger.py` again so this run's paper
sells and marks land in `operations/dry_run/ledger.jsonl` and
`positions.json` right away. Don't wait for the 1:05pm task.

## Out of scope (deliberately)

These Step 5 sub-checks are **not** applied to paper positions:
- the SPY rally trim and the overnight gap trim
- conviction-trim, `exit_existing`, and rotation

They depend on real-account state (portfolio weights, Momentum Scan's
held-position theses) that a paper book doesn't have. So paper P&L here
measures entries plus the stop-loss/take-profit rules only. Say so if
you compare it against a live result.

## Hard rules

- Never call `review_equity_order`, `place_equity_order`, any cancel tool,
  or any other order/write tool.
- Never write `logs/jsonl/momentum/trade_log.jsonl`, `logs/jsonl/swing/*`,
  `operations/tests/dry_run_positions.json`, or any config file.
- Never hand-compute a stop or tier. If a script fails, log `check_manually`.
- `operations/` is gitignored and per-account. Never commit or push it.
