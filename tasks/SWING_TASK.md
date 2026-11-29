# Swing Strategy — Signal Scan, Risk Enforcement, Execution (Automated ~30-Minute Task)


A second, independent sleeve trading the **same live account** as
`tasks/MOMENTUM_SCAN_TASK.md`/`tasks/MOMENTUM_EXECUTION_TASK.md`, but with its own capital basis, its
own risk rules (`config/strategies/swing_trade_rules.json`), and its own log
(`logs/jsonl/swing/trade_log_swing.jsonl`). Holding period target: 1–5 trading days, at
most 7 calendar days — occasional same-day exits happen; same-day
round-trip activity is tracked for visibility (`day_trade_tracking`,
Step 3) but never gated on, since FINRA eliminated the Pattern Day
Trader framework effective 2026-06-04 and this pipeline never borrows
on margin (see `config/strategies/swing_trade_rules.json` `day_trade_tracking.note`).
Unlike the momentum strategy, entries here
are **mechanical/technical**, not research-driven theses — no news
search, no conviction rubric. One combined cycle handles scan, risk
checks, and execution together (no Momentum Scan/Execution split), since a 30-minute
cadence doesn't leave room for a separate proposal-then-verify handoff.

**Scheduling note**: this file defines the strategy's own logic, not
how often it's invoked. `CronCreate`-based scheduling is session-scoped
and auto-expires after 7 days regardless — it is not a substitute for a
durable external scheduler if you want this running unattended, day
after day, beyond a single session.

The live-order gate below (Step 4) — `config/strategies/swing_trade_rules.json`'s **own**,
independent `execution.mode` and `dry_run_min_cycles_before_live`,
never `config/strategies/momentum_trade_rules.json`'s — governs both sells (stop-loss,
time-exit, take-profit, rotation) and buys (new entries, rotation-in):
both place automatically, unconditionally, when the gate is open, same
as `tasks/MOMENTUM_EXECUTION_TASK.md`. **Buys execute autonomously** —
an earlier design logged `pending_human_approval` and required the
operator to place them manually in the app instead; removed after
that workflow's notification path proved unreliable for unattended
cron runs and cost real price slippage waiting to be noticed. Do not
add, remove, or loosen any gate condition on your own judgment.

**Token/tool-call efficiency -- a token-usage audit
found a single full cycle costing 3-23 million tokens, roughly 10-13% of
the operator's session budget per run, dominated by one-call-per-symbol
tool usage during Step 2's candidate scan rather than by anything Step
2's own logic requires):**
- `get_equity_quotes`, `get_equity_historicals`, and
  `get_equity_fundamentals` all accept **up to 10 symbols per call** —
  batch every candidate list this file pulls one of these for (Step 2a's
  watchlist+scan candidates, Step 2c's per-candidate volatility pull)
  into calls of up to 10 symbols each, instead of one call per symbol.
  This changes nothing about which values are used for which symbol,
  only how many round-trips it takes to gather them.
- `get_pnl_trade_history` returns every symbol's trades when `symbol` is
  omitted — for Step 2d's wash-sale guard, call it **once per linked
  account** (a `span` covering `wash_sale_avoidance.lookback_window_days`,
  no `symbol` filter) and check each candidate against that one result
  set locally, instead of once per candidate per account.
- `logs/jsonl/swing/trade_log_swing.jsonl` is large and grows daily (bounded going
  forward by `scripts/python/archive_trade_log.py`'s weekly LaunchAgent, but
  still substantial) — when a step needs a symbol's recent history
  (ownership split, take-profit-tier-fired lookup, day-trade tracking),
  use a targeted shell search (`grep '"symbol": "<SYM>"'
  logs/jsonl/swing/trade_log_swing.jsonl | tail -N`, or similar) via Bash instead of the
  Read tool on the whole file.
- Write `logs/jsonl/swing/trade_log_swing.jsonl`'s append, `logs/md/swing/trade_log_swing_recent.md`,
  and `operations/tests/dry_run_positions.json` (when applicable) with **one** Write/Edit
  call per file covering everything this cycle has to say, not one call
  per log line or section.
- **Use `--batch` mode** for `scripts/python/stop_loss.py`,
  `scripts/python/take_profit.py`, `scripts/python/conviction_filter.py`, and
  `scripts/python/breakout_pullback.py` (Step 2a.2's own watchlist check also
  uses batch mode) instead
  of one Bash call per position/candidate per script — measured: even
  after the fixes above, a full cycle still cost 10-13% of the
  operator's session budget, because Step 1's per-position stop-loss/
  take-profit and Step 2c's per-candidate conviction filter were still
  one Bash call each, and turn count drives cost roughly quadratically
  (every extra turn resends the accumulated conversation). All three
  scripts now accept `--batch`, reading a JSON array from stdin and
  returning a JSON array of results tagged with `"symbol"` — global
  policy flags stay on the CLI, overridable per-item when a value
  genuinely differs (e.g. long vs. short `hard_stop_pct`). See each
  script's own docstring/`--help` for the exact JSON shape. Gather every
  position's/candidate's inputs first (quotes, historicals, etc., using
  the batched multi-symbol pulls above), then make ONE `--batch` call
  per script per step, instead of looping per symbol. Verified
  byte-identical to the single-CLI mode when added.
- None of the above changes what gets scanned, gated, sized, triggered,
  or logged — only how many tool calls and how much file content it
  takes to get there.

## Step 0 — Load state (every run)

1. Read `config/strategies/swing_trade_rules.json` **fresh** — never cache. This
   sleeve does not declare its own `starting_capital_usd` — entry
   sizing and the loss-limit calc both reference
   `config/local/setup.json`'s shared `starting_capital_usd`, see
   Step 5's sizing call and Step 3.4's `pnl_pct.py` call. **Refuse to
   place any LIVE order** (Step 4) unless
   `starting_capital_usd_confirmed_by_deposit` is `true` — if
   `execution.mode` is `"live"` but that flag is still `false`, treat it
   exactly like the live-order gate being closed (log
   `live_blocked_capital_unconfirmed`, never `place_equity_order`),
   regardless of dry-run cycle count. This is a second, independent
   precondition on top of the live-order gate in Step 4, not a
   replacement for it — see that field's own note in
   `config/strategies/swing_trade_rules.json` for why it's vestigial but
   still checked.
2. Read `config/strategies/momentum_trade_rules.json` **fresh** too — needed for
   `day_trade_tracking`'s account-wide scan of `logs/jsonl/momentum/trade_log.jsonl`.
   Also read `config/local/setup.json` **fresh** (gitignored, per-deployment) —
   needed for `cross_sleeve_guard` (its `account_number` is the same account).
3. Determine today's date/day-of-week mechanically
   (`TZ='America/Chicago' date +'%Y-%m-%d %A'`).
4. Read `logs/jsonl/swing/trade_log_swing.jsonl` (if present; if missing/empty, this is
   the first-ever cycle — proceed with no open swing positions and no
   history).
4a. Read `operations/watchlist/swing_breakout_watchlist.json` **fresh** —
    its `candidates` array is Step 2a.2's own input for this cycle. If
    missing/empty, proceed with no watched candidates.
4b. Read `operations/blacklist/symbol_blacklist.json` **fresh** —
    its `symbols[].symbol` values are Step 2b.5's blacklist
    filter input for this cycle. If missing/empty, proceed with an empty
    blacklist (no candidate excluded on this basis).
4c. Read `operations/pending/pending_proposals.jsonl` **fresh** —
    its `"stage": "thesis"` lines (today's Momentum Scan run)
    are Step 2b.6's cross-sleeve risk-flag input for this cycle. If
    missing/empty, proceed as if no symbol has been flagged today.
5. **Dry-run cycle count**: raw count of `cycle_summary` lines in
   `logs/jsonl/swing/trade_log_swing.jsonl` with `mode: dry_run` — **not deduped by
   date**, unlike the momentum sleeve. This sleeve is meant to run many
   times a day, so every validated cycle counts. Must be
   `>= config/strategies/swing_trade_rules.json execution.dry_run_min_cycles_before_live`
   before the live-order gate (Step 4) can open.
6. **Determine this sleeve's currently-open positions.**
   - **When `execution.mode` is `"live"`**: Robinhood doesn't tag
     positions by strategy, so reconstruct it — for each symbol with a
     nonzero quantity in `get_equity_positions` (Step 1 pulls this
     fresh), check whether `logs/jsonl/swing/trade_log_swing.jsonl`'s most recent **placed**
     `order` entry (`"placed": true`, i.e. a real confirmed fill — never
     a stale `pending_human_approval: true, "placed": false` line, a
     legacy artifact from before buys executed autonomously) for that
     symbol is a `buy` not yet fully closed by a later
     swing `sell` (stop_loss/take_profit/time_exit) in the same log. If
     so, it's swing-owned — carry forward its `entry_date` (that `buy`
     order's `date`) and `entry_price` for Steps 1–2. A symbol with
     **no** matching swing `order` history at all is **not** swing-owned
     even if held — it belongs to the momentum sleeve (or was bought
     manually) and must never be touched by this pipeline (see
     `cross_sleeve_guard`).
   - **When `execution.mode` is `"dry_run"`**: a dry-run buy never
     places a real order, so it never appears in `get_equity_positions`
     at all — read `operations/tests/dry_run_positions.json` **fresh** instead (never
     cached across cycles). Its `positions` array **is** this sleeve's
     current swing-owned book, one entry per open simulated position,
     each already carrying `symbol`, `side`, `quantity`, `entry_price`,
     `entry_date` for Steps 1–2. Treat a missing file, or an empty
     `positions` array, as no open swing positions. This file is
     maintained by Step 4 below and must never be read or written once
     `execution.mode` is `"live"` — real `get_equity_positions` takes
     over entirely at that point, with no migration between the two.
7. **Market conditions check** — skip this sub-step entirely except on
   the day's **first** scheduled cycle (current time within
   `cadence.target_interval_minutes` of market open, the same test
   Step 3.0 uses for the open blackout); every later cycle the same day
   just reuses that first cycle's reading rather than re-detecting it
   (no current step consults it again, but a future one could pull it
   back out of today's `market_conditions` line in
   `logs/jsonl/swing/trade_log_swing.jsonl` rather than re-querying).
   1. **Trading-day gate.** If today (Step 0.3) is a Saturday or
      Sunday, or is listed in `config/strategies/momentum_trade_rules.json`'s `market_calendar`
      (`closed_dates_<year>`), the market is closed — log
      `{"stage": "market_conditions", "market_open": false, "reason": "<weekend | holiday: <date>>"}`
      plus this cycle's `cycle_summary`
      (`candidates_considered: 0, orders_reviewed: 0, orders_placed: 0`,
      noting the closure) and stop — skip Steps 1 through 4 entirely
      this cycle.
   2. **Live sanity check**, only if the calendar says the market
      should be open: pull `get_equity_quotes` for
      `market_conditions.benchmark_symbol`. If `quote.state` is not
      `"active"` or `quote.has_traded` is `false`, treat this exactly
      like a closed market (same log-and-stop as above, with
      `"reason": "benchmark quote not active despite calendar expecting an open market -- treating as closed, verify manually"`)
      — the calendar is the primary source; this is only a backstop
      against a stale or missing calendar entry.
   3. **Market regime read**, only if the market is open per both
      checks above and `market_conditions.enabled` is `true`: pull
      `market_conditions.trend_lookback_trading_days` trading days of
      `get_equity_historicals` for `benchmark_symbol` and classify
      `trend` (`"above_ma"`/`"below_ma"`) against its own simple moving
      average; pull `get_index_quotes` for
      `market_conditions.volatility_index_symbol` (resolve its
      instrument id via `get_indexes` once) and classify
      `volatility_regime` (`"calm"`/`"normal"`/`"elevated"`) per
      `volatility_calm_max`/`volatility_elevated_min`. Log
      `{"stage": "market_conditions", "market_open": true, "benchmark_symbol": ..., "benchmark_price": ..., "benchmark_ma": ..., "trend": ..., "volatility_index_symbol": ..., "volatility_value": ..., "volatility_regime": ...}`.
      **Informational only** — per `market_conditions.note` in
      `config/strategies/momentum_trade_rules.json`, no signal threshold, sizing, or stop/target
      value changes based on this reading today. If `enabled` is
      `false`, skip this regime read only — the trading-day gate in
      7.1–7.2 above always runs regardless — and proceed to Step 1 as
      normal.

## Step 1 — Position monitoring (always runs, every swing-owned open position)

**SPY rally trim check:** if `config/strategies/momentum_trade_rules.json`'s
`volatility_opportunism.spy_rally_trim.enabled` is `true`, pull a fresh
`get_equity_quotes` for `SPY` and compute `(current_price -
prior_close) / prior_close`. If this is `>=
spy_rally_trim.spy_move_threshold_pct` (1%), then for every
swing-owned position with `gain_pct > 0` vs. its own average cost
**and own `entry_date` NOT today** (same reasoning
and carve-out as `overnight_gap_trim`'s own same-day-entry
exclusion just below — see `config/strategies/momentum_trade_rules.json`'s
`overnight_gap_trim.same_day_entry_carve_out_note`: a position bought
today already had its entry price set under whatever market
conditions existed today, so an extra bonus trim for "the market is
up today" on top of that is punishing the entry decision itself, not
protecting a winner that's been running):
check today's own `logs/jsonl/swing/trade_log_swing.jsonl` for a prior
`"stage": "order"` entry for that symbol with `"sell_reason":
"spy_rally_trim"` dated today — skip if one already exists (fires at
most once per symbol per day). Otherwise sell
`spy_rally_trim.trim_sell_fraction` (12.5%) of the position's current
quantity, logged with `"sell_reason": "spy_rally_trim"`. Independent of
and additive to the stop_loss/time_exit/take_profit checks below —
never changes the position's own stop_loss band (see
`volatility_opportunism.spy_rally_trim`'s own note: tightening a
winner's stop on a rally day would cut off exactly the run this
system's core risk principle -- let profits run, cut losses short --
wants left alone). Never
fires on a position with `gain_pct <= 0`. Log `{"stage":
"spy_rally_trim_check", "spy_move_pct": ..., "triggered": true|false}`
once per cycle regardless of outcome.

**Overnight gap trim check, next:** if
`config/strategies/momentum_trade_rules.json`'s
`volatility_opportunism.overnight_gap_trim.enabled` is `true`, for
every swing-owned position, from the same fresh `get_equity_quotes`
pull used elsewhere this cycle, compute `(current_price -
prior_close) / prior_close` **for that position's own symbol** (not
SPY — this is a per-symbol gap check, unlike the SPY rally trim check
above). If this is `>= overnight_gap_trim.gap_threshold_pct` (12%)
**and** the position shows `gain_pct > 0` vs. its own average cost
**and this position's own `entry_date` is NOT today** (a
same-day entry's "gap" vs. `prior_close` reflects the
entry decision itself, not a genuine overnight move against an
already-held position; validated against a real case where a same-day
buy got immediately trimmed 70% because it had already gapped double
digits intraday before entry — not the scenario this check exists to catch):
check today's own `logs/jsonl/swing/trade_log_swing.jsonl` for a prior
`"stage": "order"` entry for that symbol with `"sell_reason":
"overnight_gap_trim"` dated today — skip if one already exists (fires
at most once per symbol per day). Otherwise sell
`overnight_gap_trim.trim_sell_fraction` (70%) of the position's
current quantity, logged with `"sell_reason": "overnight_gap_trim"`.
Independent of and additive to the stop_loss/time_exit/take_profit
checks below — never changes the position's own stop_loss band, same
reasoning as the SPY rally trim check above (the remaining 30% keeps
riding on its existing trail, in case the gap is a genuine multi-day
move rather than a same-day fade). Never fires on a position with
`gain_pct <= 0`. Log `{"stage": "overnight_gap_trim_check", "symbol":
..., "gap_pct": ..., "triggered": true|false}` once per symbol per
cycle regardless of outcome.

For each swing-owned position from Step 0.6:

1. Pull a fresh `get_equity_quotes` price.
2. Pull `get_equity_historicals` (`interval=day`, split-adjusted) from
   `entry_date` through today; the bar count is `trading_days_held`
   (this automatically excludes weekends/holidays, since historicals
   only returns bars for actual trading days).
3. **Stop-loss** (checked first — always highest priority). Uses
   `volatility_scaled` mode, matching `config/strategies/momentum_trade_rules.json`'s
   momentum sleeve exactly — see
   `config/strategies/swing_trade_rules.json` `stop_loss.mode_change_note` for the explicit
   tradeoff: this widens the stop band from a flat 3% to 5%-15%,
   deliberately accepted). Check `logs/jsonl/swing/trade_log_swing.jsonl` for whether any
   `"stage": "take_profit"` tier has fired for this symbol since this
   holding period began (same holding-period scoping as Step 1.5's own
   lookback).
   - **If one has**, pull daily `high_price` bars via
     `get_equity_historicals` (interval=day, split-adjusted) from
     `entry_date` through yesterday, and pass `--take-profit-tier-fired
     --daily-highs <comma-separated highs> --trailing-high-since
     <entry_date>` to the run below — this switches the stop's
     reference price from average cost to the trailing high (highest
     price since entry) and tightens the volatility clamp to
     `[stop_loss.post_tier_min_stop_pct, stop_loss.post_tier_max_stop_pct]`,
     so a partial take-profit's locked-in gain on the remaining shares
     isn't round-tripped back to a loss on an ordinary pullback.
   - **Else, if `config/strategies/swing_trade_rules.json`'s `stop_loss.profit_trail_activation_pct`
     is set**, pull the same daily `high_price` bars anyway (needed to
     know whether the running high since entry — including a prior
     day's intraday print this sleeve's own ~30-minute cycle cadence
     may not have sampled at its peak — ever cleared the activation
     bar) and pass `--profit-trail-activation-pct <that value>
     --profit-trail-min-stop-pct <stop_loss.profit_trail_min_stop_pct>
     --profit-trail-max-stop-pct <stop_loss.profit_trail_max_stop_pct>
     --daily-highs <comma-separated highs> --trailing-high-since
     <entry_date>`. This is a *lower* gain bar than the first
     take-profit tier: if the running high shows a gain over
     average_cost of at least this much, the stop reference switches to
     that running high early, with the tightened
     `[profit_trail_min_stop_pct, profit_trail_max_stop_pct]` clamp —
     this is what stops a position that ran up and gave it back from
     riding all the way down to the full volatility-scaled band with no
     protection in between (see `config/strategies/swing_trade_rules.json`'s copy of
     `config/strategies/momentum_trade_rules.json`'s own `stop_loss.profit_trail_note` for the
     trade that originally motivated this).
   - **Whenever either of the two daily-highs pulls above ran** (tier
     fired, or `profit_trail_activation_pct` set), **also fold in
     today's own developing high** (validated against a real case: a
     tracked trailing high stayed stuck at the prior day's settled
     close all morning even though the real intraday high today
     reached well above it before fading — the settled-bars pull above only
     covers full trading days through *yesterday*, so without this, a
     position making a fresh intraday high *today* and fading the same
     day has its stop computed against a reference silently missing
     that peak for the rest of the day, no matter how many times this
     check reruns; the stop fired meaningfully later than it should
     have, after a larger realized loss than the
     tightened clamp was meant to allow). Pull today's own `5minute`-
     interval bars from market open through now (same technique as
     Step 2a.1's own intraday-high handling) — **unless this holding
     period's own entry (`entry_date`) is today, in which case start the
     pull at that entry's own order timestamp instead of market open,
     never earlier (see `tasks/MOMENTUM_EXECUTION_TASK.md`'s own copy of this note for
     the real case that motivated it — a position
     bought intraday must never be stopped out against a peak that
     happened before it existed)** — and take the max `high_price`
     across whichever window applies; append this one value to the same
     `--daily-highs` list passed to the script below — this is purely a
     better input, not a script change: `stop_loss.py` already computes
     the running high as `max(daily_highs + [current_price])`, so
     folding today's real peak into that same list is all that's
     needed.
   - **If neither applies and the position is not currently showing a
     gain on average cost**, pull the last
     `stop_loss.volatility_lookback_trading_days` trading days of daily
     closes via `get_equity_historicals` (interval=day, split-adjusted;
     request ~30 calendar days back to cover weekends/holidays, drop any
     `interpolated: true` bars) for `--daily-closes` — skip this pull on
     a gain, same as momentum (the script itself also skips the
     computation in that case, since a non-positive drawdown can never
     meet a positive `stop_pct`). Whenever `--daily-highs` is passed
     below (tier fired, or `profit_trail_activation_pct` set), also
     pass `--trading-days-held <trading_days_held>` (Step 1.2's own
     value for this position this cycle) — the
     script now requires `len(daily_highs) == trading_days_held` and
     returns an error otherwise, treating a mismatched count as a
     failed data pull rather than trusting it (see the `stop_loss.py`
     module docstring for the real incident this closes: two positions
     were sold on a phantom trailing-high reference well
     above either stock's real settled high, and correct data
     would not have triggered either stop). Run
   `python3 scripts/python/stop_loss.py --average-cost <entry_price> --current-price <fresh quote> --mode volatility_scaled --volatility-multiplier <stop_loss.volatility_stdev_multiplier> --min-stop-pct <stop_loss.min_stop_pct> --max-stop-pct <stop_loss.max_stop_pct> --fallback-stop-pct <stop_loss.fallback_stop_pct> --min-bars 10 [--daily-closes <comma-separated closes>] [--take-profit-tier-fired --daily-highs <highs> --trailing-high-since <entry_date> --trading-days-held <trading_days_held> --post-tier-min-stop-pct <post_tier_min_stop_pct> --post-tier-max-stop-pct <post_tier_max_stop_pct>] [--profit-trail-activation-pct <profit_trail_activation_pct> --profit-trail-min-stop-pct <profit_trail_min_stop_pct> --profit-trail-max-stop-pct <profit_trail_max_stop_pct> --daily-highs <highs> --trailing-high-since <entry_date> --trading-days-held <trading_days_held>]`.
   Use the script's JSON output directly (`stop_reference_basis`,
   `stop_reference_price`, `drawdown_pct`, `stop_pct_used`, `stdev_20d`
   when computed, `stop_pct_clamp`, `profit_trail_activated`,
   `fallback_reason` when the fallback applied, `triggered`, `action`)
   rather than recomputing any of it — identical to
   `tasks/MOMENTUM_EXECUTION_TASK.md` Step 5's own stop-loss procedure, just against this
   sleeve's own position/log.

   **If the script fails to run, or returns `{"error": ...}`** (this
   now includes a `daily_highs` count/sanity-check
   failure, not just a crash) — do not guess a result: log
   `"stage": "stop_loss"` with `"stop_pct_used": null, "triggered":
   false, "action": "halt_entries_check_manually", "notes": "stop_loss.py
   failed to run — verify this position's stop manually before next
   cycle"` (include the script's own `error` text in `notes` when it
   returned one). Do not fall back to manual computation.

   **Whenever `--daily-highs` was passed this cycle** (same incident
   as above — the log previously had no
   record of what was actually fed into the script, which is why this
   went undetected until someone manually cross-checked
   `get_equity_historicals` after the fact), log the raw list and its
   count alongside the usual fields below, e.g. `"daily_highs": [...],
   "daily_highs_count": N, "trading_days_held": N` — regardless of
   whether the stop triggered — so a future anomaly is visible in the
   log itself without needing to re-derive it.

   If `triggered` is true, queue a full-position sell for Step 4 with
   `sell_reason: stop_loss`. Log `"stage": "stop_loss"` with the
   script's `stop_pct_used`, `stop_reference_basis`,
   `stop_reference_price`, `stop_pct_clamp`, `trailing_high_since` when
   trailing, `profit_trail_activated` whenever
   `--profit-trail-activation-pct` was passed (even when it didn't
   trigger), the script's own `"notes": "gain, stop not computed"`
   as-is when `stop_pct_used` is null, and `stdev_20d`/`fallback_reason`
   when present. Skip Steps 1.4–1.5 for this position this cycle.
4. **Time exit** (checked second, only if the stop didn't fire): first
   determine whether this position has already fired at least one
   take-profit tier this holding period — scan
   `logs/jsonl/swing/trade_log_swing.jsonl` for any `"stage":
   "take_profit"` line for this symbol, dated on or after `entry_date`,
   whose `tiers_status` shows `fired: true` for any tier (equivalently,
   any earlier `fired_this_cycle` entry for this symbol since
   `entry_date`) — if at least one match exists, this position is
   **exempt from the time exit entirely** this cycle and every cycle
   for the rest of this holding period (a tier that fired once stays
   fired; it doesn't need re-checking cycle to cycle). Run
   `python3 scripts/python/time_exit.py --entry-date <entry_date> --today <today> --trading-days-held <count from above> --max-holding-trading-days <time_exit.max_holding_trading_days> --max-holding-calendar-days <time_exit.max_holding_calendar_days> [--any-tier-fired if the lookup above found a fired tier]`.
   If `triggered` is true, queue a full-position sell for Step 4 with
   `sell_reason: time_exit`. Log `"stage": "time_exit"` with the
   script's fields (including `any_tier_fired`). Skip Step 1.5 for this
   position this cycle.
5. **Take-profit** (checked third, only if neither above fired) —
   **structurally matches `config/strategies/momentum_trade_rules.json`'s momentum sleeve
   exactly**: conviction-graded gain tiers plus a
   52-week-high exit, but with its own, lower gain thresholds than
   momentum's own tiers — see `config/strategies/swing_trade_rules.json`'s
   `take_profit.tiers` for the current values, set below momentum's
   deliberately, since this sleeve's much shorter holding window means
   banking gains and freeing a slot sooner matters more than waiting
   for a bigger move. Note that under these fractions no single tier
   ever fully
   empties a position — a holding period only ever ends via
   `stop_loss`, `time_exit`, or (rarely, since its own `sell_fraction`
   is 0.5) a `high_52wk_exit` that happens to zero out a tiny remaining
   balance; take-profit tiers alone just progressively trim it.

   **Determine this position's conviction** (needed to pick which
   column of `sell_fraction_by_conviction` applies — this sleeve has no
   Momentum Scan thesis to grade, so it's bridged from signal strength
   instead, see `config/strategies/swing_trade_rules.json` `take_profit.conviction_from_margin_ratio`):
   find this symbol's own `"stage": "conviction_filter"` entry in
   `logs/jsonl/swing/trade_log_swing.jsonl` dated at this holding period's own
   `entry_date` (the cycle that sized and entered it) and read its
   `best_margin_ratio`. Bucket it: `>= high_min_ratio` → `"high"`,
   `>= medium_min_ratio` → `"medium"`, otherwise → `"low"`. **If that
   entry can't be found** (fail safe, don't guess), use `"low"` — the
   most conservative (fastest-bailing) column — and note
   `"conviction_lookup_failed": true` on this cycle's `take_profit` log
   line.

   Check `logs/jsonl/swing/trade_log_swing.jsonl` for `"stage": "take_profit"` entries
   for this symbol at each tier's exact `gain_pct`, logged since this
   holding period began — collect the `gain_pct` values already fired.
   Separately, note whether a `"stage": "take_profit", "high_52wk_exit":
   true` line exists for this symbol since the position last reached
   zero (the 52-week-high exit fires at most once per holding period).

   **Build the `--tiers` string** from `take_profit.tiers`, pairing each
   entry's `gain_pct` with `sell_fraction_by_conviction[<the conviction
   determined above>]` — e.g. a `"medium"`-conviction position gives
   `"0.12:0.4,0.25:0.5,0.5:0.1"`. The `gain_pct` thresholds never change
   with conviction; only the fraction does, so this position's own
   already-fired tracking is never disturbed by anything (this sleeve
   has no mid-holding re-rating mechanism to disturb it with anyway).

   **52-week-high exit inputs** (only when
   `take_profit.high_52wk_exit.enabled` is `true`). Pull ~370 calendar
   days of daily `high_price` bars via `get_equity_historicals`
   (`interval=day`, split-adjusted, drop `interpolated: true` bars),
   take the max as `trailing_252d_high`; cross-check against this
   symbol's `get_equity_fundamentals` `high_52_weeks` and use the
   **lower** of the two if they diverge by more than 5% (guards against
   a bad tick or an unadjusted split in either source). Pass
   `--high-52wk-trigger <that value> --high-52wk-proximity-pct
   <take_profit.high_52wk_exit.proximity_pct> --high-52wk-sell-fraction
   <take_profit.high_52wk_exit.sell_fraction>`, plus
   `--high-52wk-already-fired` if the line noted above exists.

   Run:
   `python3 scripts/python/take_profit.py --average-cost <entry_price> --current-price <fresh quote> --quantity <quantity> --tiers <built per conviction, above> [--already-fired <comma-separated gain_pct values already fired this holding period>] [--high-52wk-trigger <px> --high-52wk-proximity-pct <pct> --high-52wk-sell-fraction <frac> [--high-52wk-already-fired]]`
   and use its JSON output (`gain_pct`, `tiers_status`,
   `fired_this_cycle`, `high_52wk_exit`, `triggered`, `action`) directly
   — the script already handles the ascending-order, cascading-quantity
   logic for when a single cycle's gain jumps past more than one
   not-yet-fired tier at once, computing each fired tier's
   `quantity_sold` against the running quantity as it stands after any
   earlier tier in the same cycle already reduced it, then evaluates the
   52-week-high exit last, against the quantity left after this cycle's
   gain tiers. All fired tiers execute unconditionally in Step 4 (see
   `config/strategies/swing_trade_rules.json` `day_trade_tracking.note`: same-day round
   trips are tracked for visibility only, never gated, since this
   pipeline never borrows on margin and FINRA eliminated the Pattern Day
   Trader framework 2026-06-04).

   **If the script fails to run**, treat it like a stop-loss script
   failure: log `"stage": "take_profit"` with `"triggered": false,
   "action": "halt_entries_check_manually", "notes": "take_profit.py
   failed to run — verify this position's tiers manually before next
   cycle"`. Do not fall back to manual computation.

   **If `fired_this_cycle` is non-empty** — queue one Step 4 sell per
   entry (already in ascending `tier_gain_pct` order), `sell_reason:
   take_profit`, selling exactly that entry's `quantity_sold`. Log one
   `"stage": "take_profit", "triggered": true, "action":
   "sell_partial_position"` line per entry with `"tier_gain_pct"`,
   `"sell_fraction"`, `"quantity_before"`, `"quantity_sold"` straight
   from it, plus the script's top-level `"gain_pct"` and
   `"tiers_status"` — the position **stays swing-owned** with its
   quantity reduced, not removed, for Steps 2–3 this cycle and every
   later cycle (no tier fraction reaches 1.0 under this ladder, so a
   take-profit tier alone never closes the holding period — see the
   note at the top of this step).

   **If `high_52wk_exit.triggered` is `true`** — execute that partial
   sell in Step 4 too (after any fired gain tiers this cycle, same as
   the script's cascade order), queued the same way. Log a `"stage":
   "take_profit", "high_52wk_exit": true, "triggered": true, "action":
   "sell_partial_position"` line with `"reference_price"`,
   `"threshold_price"`, `"proximity_pct"`, `"sell_fraction"`,
   `"quantity_before"`, `"quantity_sold"` straight from the
   `high_52wk_exit` object, plus the script's top-level `"gain_pct"`.

   **If nothing fired**, log one line with the script's `gain_pct`,
   `tiers_status`, and `high_52wk_exit` (for the audit trail of how
   close it was), `"triggered": false, "action": "hold_monitor"`.

## Step 2 — Signal scan for new entries

**This step must never be skipped entirely just because**
Step 3's capacity check (computed first, see below) showed no open long
**and** no open short slots (in practice, just "long side full," since
`max_concurrent_short` is `0`). That silently broke Step 3a's
opportunistic rotation on exactly the cycles it exists for: rotation
only ever fires when a side is at capacity, and it needs a fresh Step
2c-passed, Step 2d-cleared candidate to rotate into (see Step 3.1's own
note that "Step 3a below can still open a buy on a side showing zero
slots here, by first freeing one via a rotation sell") — but with Step 2
skipped, no such candidate was ever generated, so Step 3a always found
nothing to work with while positions sat full.

Skip this step entirely only if Step 3's capacity check shows no open
long **and** no open short slots **and** `rotation.enabled` is `false`
— with rotation off there truly is no way to act on a fully-blocked
side, matching `config/strategies/swing_trade_rules.json` `rotation.note`'s own
description of `enabled: false` as "fall back to sit-idle-on-full-capacity,
the original behavior." **When `rotation.enabled` is `true` (the
current setting), Step 2 always runs regardless of capacity** — full
capacity on a side is not a reason to stop scanning that side, it's the
precondition rotation needs Step 2 to keep feeding.

**2.0 — Volume-baseline sourcing.** Every volume-ratio check in this Step (`signal_thresholds.long_volume_spike_multiple` in 2a.1, `breakout_pullback.py`'s `volume_calm`/`volume_decline_pct` checks in 2a.2, and Step 3a's rotation re-scoring) needs one live-volume figure as its numerator against `average_volume_30_days`. Which day that figure comes from depends on whether this is today's first swing cycle or a later one — determine this mechanically from `logs/jsonl/swing/trade_log_swing.jsonl`, never by guessing from the clock:
- **This cycle is the trading day's first** (no `cycle_summary` logged yet today) — use **yesterday's own completed daily `volume`** (the most recent prior trading day's settled bar, from `get_equity_historicals` interval=day) as `latest_volume`/`current_volume`, instead of today's own `get_equity_fundamentals.volume`. Reason: this sleeve's first scheduled cycle (7:20am PT / 10:20am ET) fires only ~50 minutes into the regular session — today's own cumulative volume at that point is a small, unrepresentative fraction of a full day's total, which systematically understates every volume-ratio check and risks silently starving the morning cycle of real breakout/stabilization signals that would be obvious by midday.
- **This cycle is a later one today** (at least one `cycle_summary` already logged today) — use today's own live `get_equity_fundamentals.volume` as before. By the second scheduled cycle (11:50am PT / 2:50pm ET, ~5h20m into the session) today's accumulated volume is representative enough to compare directly against the 30-day average.
Applies to the numerator only — `average_volume_30_days` is unaffected, always the broker's own trailing-30-day figure regardless of cycle. A manual catch-up cycle run outside the normal 7:20am/11:50am schedule follows whichever branch matches whether a cycle has already logged today, not the clock time.

**Post-close watchlist-only job** (`scripts/shell/swing_watchlist_run.sh` / `lab.renwayai.swing-watchlist.plist`, fires 5:00pm PT weekdays): even with the sourcing rule above, both regular scheduled cycles check volume at most ~1 hour before the close, so a breakout whose volume spike builds mostly in the final trading hour can clear `long_volume_spike_multiple` only after both of today's checks already logged "not triggered" — validated against a real case where a candidate's volume ratio crossed the threshold only in the final trading hour, well after both regular cycles had already logged "not triggered" for the day. This job re-runs Steps 0 and 2a ONLY, well after the close, using today's by-then-final, fully-settled volume — never Step 1/2b/2c/2d/3/3a/4, since it can't and shouldn't place or review any order. It logs a distinct `"stage": "watchlist_only_run_note"` / `"cycle_type": "watchlist_only"` entry, never a normal `cycle_summary`, so it's never mistaken for a full signal/sizing cycle when read back by a daily report or anyone auditing the log. A symbol it flags is left for the next real scheduled cycle's own 2a.2/2c/2d/3/4 pass to actually size and buy, once a qualifying pullback develops — this job never executes anything itself.

**2a. Long side — breakout-pullback.** This
sleeve does not buy a breakout on the day it happens. Validated
against real historical price/volume examples before
being built: buying the spike itself was consistently buying at or near
the top of the move, right before an ordinary profit-taking pullback
that then tripped the stop before any real continuation. The fix is two
mechanical stages — **flag** the breakout (this subsection), then
**buy the pullback**, not the spike (2a.2 below) — using price+volume
data only, never news or discretion, same as before. `latest_volume` in
both subsections is sourced per 2.0 above (yesterday's completed volume
on the day's first cycle, today's own live volume on later cycles).

**Volume-decline floor relaxation** (validated
against real historical examples): the retracement band below (38.2%-61.8% of the
total move) is a fraction of the move's own size, so a small, liquid,
low-beta name's genuine breakout can be much smaller in percentage
terms than a speculative small-cap's, leaving the price-only test
sitting right on the band's edge, a near coin-flip. Volume dying off
from its own breakout-day peak is an independent signal that the
initial buying frenzy has genuinely passed, even before price has
retraced as much as the standard band expects — so once volume has
declined `breakout_pullback.volume_decline_trigger_pct` (50%) or more
off the flagging day's own volume, the retracement *floor* relaxes to
`breakout_pullback.relaxed_min_retracement_pct` (15%) instead of the
normal 38.2% — the ceiling, invalidation level, and stabilization
requirement are never relaxed, only the floor. Confirmed inert on a
real case before shipping (volume was already 50%+ off peak within a
day of its own breakout, yet stabilization alone still correctly
withheld entry until the same day the un-relaxed band would have fired
anyway) — this exists for names that need it without changing behavior
for names that don't.

**Known, accepted limitation:** this is a *single-wave* model — it
tracks one breakout-then-pullback per symbol at a time and does not yet
re-flag a fresh, independent breakout that happens while a symbol is
already on the watchlist. Hyper-volatile names with repeated
large-volume spikes in quick succession (a real 2026-09 example: MRNA,
which had four separate 20-50M-volume spike days within three weeks)
will not fit this model cleanly and may sit on the watchlist watching
an already-stale wave. Accepted for now — revisit if this turns out to
matter in practice; do not try to work around it by loosening the
retracement band or watchlist expiry, since those are calibrated
against the clean single-wave cases (CRWD, TEM, SNOW) that this model
does handle well.

**2a.1 — Flag new candidates.** Read `config/local/setup.json`'s
`universe.long_watchlist` directly (gitignored, per-deployment; a fixed
array, same single canonical source momentum's own Step 1 reads — no
watchlist/Robinhood call needed; see that field's own note).

**Supplementary daily-gainers source (not a Robinhood `run_scan` call
— see `universe.supplementary_scan_note`),
additive, not a replacement:** same procedure as `tasks/MOMENTUM_SCAN_TASK.md`
Step 1's own copy, including its market-cap AND volume pre-filter and
its `count=100` page-size tuning (same reasoning, same real test
results, same step-by-step per-ticker-reasoning phrasing requirement
— see that Step's own note for why a terse one-shot prompt AND a
larger `count=200` page were both tested and found unreliable) —
`WebFetch` `https://finance.yahoo.com/markets/stocks/gainers/?count=100&offset=0`
with a prompt that pre-filters by THIS file's own current
`universe.min_market_cap_usd` AND `universe.min_avg_daily_volume`
(both read fresh, substituted into the prompt text as real numbers)
against the page's own Market Cap and Avg Vol (3-month) columns,
requiring the model to reason through both conditions per-ticker
before producing its final list, same as momentum's own copy —
best-effort only, never a substitute for the authoritative
`get_equity_fundamentals`-based filters that still run on whatever
gets through. Parse into an ordered list, and on a failed/unparseable
fetch log `{"stage":
"screened", "passed_filters": false, "reason": "Yahoo gainers WebFetch
failed or returned unparseable content this cycle -- proceeding with
zero supplementary candidates, watchlist-sourced candidates
unaffected"}` and treat the source as empty for this cycle rather than
halting the run. Otherwise drop any returned symbol already on the
watchlist (it's already a candidate, not a second one). From what's
left, take up to `universe.supplementary_scan_max_candidates` —
Yahoo's own ranked order, no re-ranking needed — and mark each
`"source": "market_scan"` on its `screened`/`signal` lines
(watchlist-sourced candidates get `"source": "watchlist"`; the label
`market_scan` is kept as-is for continuity even though the actual
source changed — it has always meant "not from the curated
watchlist"). This cap is
**separate from and additive to** the watchlist's own candidate count —
scan results never compete with watchlist symbols for evaluation, and
there is no overall cap on the watchlist side itself (unlike
`config/strategies/momentum_trade_rules.json`'s `watchlist_max_candidates` — this sleeve just
scans every watchlist symbol every cycle).

Combine both sources, then drop any symbol already swing-owned (Step
0.6), currently held by the momentum sleeve (`cross_sleeve_guard` —
cross-reference against the `get_equity_positions` pull from Step 1,
filtered to symbols with no swing `order` history, i.e. momentum-owned),
or **already on `operations/watchlist/swing_breakout_watchlist.json`** (no re-flagging in
this single-wave model — see the limitation above; an already-watched
symbol is only ever processed by 2a.2 below, never re-flagged fresh
here). For what's left, pull `get_equity_fundamentals`
(`average_volume_30_days`, current price, `market_cap`) and apply
`universe.min_avg_daily_volume`, `universe.min_market_cap_usd`, and, if
`penny_stock_filter_enabled` is true, `penny_stock_price_threshold_usd`
— mechanical exclusions, same as `tasks/MOMENTUM_SCAN_TASK.md`'s Step 1 filters,
applied fresh every cycle (never cached from a prior cycle), to
**every** long-side candidate regardless of source. **`min_market_cap_usd`
guards against a real gap**: without it, small/mid-cap and EM-ADR
names could get bought
with no size-quality check at all; it is a pure floor here (exclude if
`market_cap < universe.min_market_cap_usd`), unlike `tasks/MOMENTUM_SCAN_TASK.md`'s
Step 1 which also enforces a ceiling (`max_market_cap_usd`) that this
sleeve does not need. Log exclusions the same way as the other two:
`"market cap $<X> below universe.min_market_cap_usd ($<threshold>) — excluded per universe filters"`.
**These three filters apply only here, to long-side candidates
(watchlist- or scan-sourced) — never to `short_etf_whitelist` members**
(see `universe_filter_scope_note`). Then pull `get_equity_quotes` and
`signal_thresholds.long_lookback_trading_days` trading days of
`get_equity_historicals` for what's left. A candidate is flagged (added
to the watchlist, **not bought**) only if **both**:
- `abs(latest_close - close_Nd_ago) / close_Nd_ago >= signal_thresholds.long_price_move_pct`
- `latest_volume / average_volume_30_days >= signal_thresholds.long_volume_spike_multiple`

**Requires both, not either** — a big move on
ordinary volume is noise-prone (validated against a real case where
several candidates all triggered on price move alone, with volume
spikes well under the threshold); requiring genuine
volume confirmation is what separates a real catalyst from a quiet
drift.

**Direction** — `direction` is `"down"` if
`latest_close < close_Nd_ago` (a genuine breakdown), else `"up"` (the
breakout case). An earlier design left a downward move with nowhere
to go once flagged — logged as a signal, then stuck
"uncomputable" forever, since `scripts/python/breakout_pullback.py`'s
`direction="down"` mode had no
flagging trigger feeding it, even though the script itself already
supported it. Checked retroactively against real historical data
before wiring this up: a real breakdown would have reached
`enter_bounce` under this exact mechanism (a retracement off the low,
volume calmed well off its own peak, ticking up) — a real,
already-missed signal, not a hypothetical one.

Log `"stage": "screened"` for every symbol excluded by the volume/penny
filters (mirroring `tasks/MOMENTUM_SCAN_TASK.md`'s shape, with `reason` and
`source`), then `"stage": "signal", "side": "long", "triggered": <bool>`
for every symbol evaluated, with `source` and `signal_check` (raw
inputs, same style as `tasks/MOMENTUM_SCAN_TASK.md`'s `signal_check`) — `triggered`
now means the tightened both-conditions test passed, not either alone.
For every symbol where `triggered` is `true`, also add it to
`operations/watchlist/swing_breakout_watchlist.json`'s `candidates` array (rewrite the whole
file, never a partial diff — same convention as `operations/tests/dry_run_positions.json`):
`{"symbol": ..., "side": "long", "source": "watchlist"|"market_scan", "direction": "up"|"down", "flagged_date": "<today>", "baseline_price": <close_Nd_ago>, "breakout_high": <see below — the tracked HIGH for direction="up", or the tracked LOW for direction="down">, "peak_volume": <latest_volume — this flagging day's own volume, enables 2a.2's volume-decline floor relaxation>, "days_watched": 0, "last_updated_date": "<today>", "flag_best_margin_ratio": <max(actual_value/threshold_value) over the price-move and volume-spike conditions, same formula as 2c.1 below — carried forward so 2c can score this candidate's conviction from the ORIGINAL breakout/breakdown's strength once it eventually triggers an entry, not recomputed from stale historicals days later>`.
**For `direction: "up"`, `breakout_high` must be the flagging day's
actual intraday high, never its closing price** — a real breakout's
peak is routinely well above where it closes (validated against a real
case where a breakout was originally seeded from that day's
closing price, but the real intraday high was meaningfully higher —
undercounting the true move by that much feeds directly into 2c's
volatility-to-target check via a wrong `total_move`/target comparison
downstream). **For `direction: "down"`, the same field instead holds
the flagging day's actual intraday LOW, never its closing price** —
the exact mirror of the same undercounting risk (a breakdown's real
trough is routinely below where it closes). Either way: if the
flagging day is already a fully completed prior trading day, use that
day's own `high_price` (up) or `low_price` (down) from the exact same
`get_equity_historicals` daily bar already pulled for the signal test
above — no extra call needed. If the flag fires intraday on today's
own (not-yet-settled) bar, pull today's `5minute`-interval bars from
market open to now for this symbol and use the max `high_price` (up)
or min `low_price` (down) across them — a live quote's single
point-sample is not enough, since the actual extreme may have already
come and gone before this cycle checked.
Also log `"stage": "breakout_flagged"` with the same fields, for a
clear audit-trail marker distinct from an ordinary signal line. This
candidate is **not** carried into 2c/2d this cycle — it only becomes a
real, actionable candidate once 2a.2 below fires on some later cycle.

**2a.2 — Process the watchlist, buy the pullback, not the spike.** For
every candidate currently in `operations/watchlist/swing_breakout_watchlist.json` (this runs
every cycle Step 2 runs, independent of whether 2a.1 flagged anything
new this cycle):
1. Pull a fresh `get_equity_quotes` price for every watchlisted symbol
   (batched, one call) — the paired `close.price` in that same response
   is `prior_close` (yesterday's official close), no second call needed.
2. Pull `get_equity_fundamentals` for every watchlisted symbol (batched,
   one call) for `average_volume_30_days` and today's own `volume`
   (both fields are already in the same response the fundamentals
   filter above pulls, no second call needed either). **On the day's
   first cycle, discard the `volume` field and use yesterday's completed
   daily volume instead, per 2.0 above** — pull it via one batched
   `get_equity_historicals` (interval=day) call covering just yesterday
   for every watchlisted symbol. On a later cycle, use the `volume`
   field as pulled, no extra call needed.
2a. **Universe re-check** (validated against a real gap: a candidate
   flagged before `universe.min_market_cap_usd` existed sat on the
   watchlist for weeks and entered well under the floor, since nothing
   between flagging and entry ever re-validated it; a second candidate
   flagged the same day was found in the same state when this was
   caught). `universe.min_market_cap_usd`,
   `universe.min_avg_daily_volume`, and (if `penny_stock_filter_enabled`)
   `universe.penny_stock_price_threshold_usd` apply at **every** cycle
   this candidate is processed, not just at its original 2a.1 flagging
   — a candidate can sit on the watchlist for up to
   `breakout_pullback.max_days_watched` trading days, long enough
   for its own fundamentals to drift, and an older candidate can predate
   a rule tightened after it was flagged, exactly like the real case above.
   Using `market_cap` and `current_price` from step 2's own
   `get_equity_fundamentals` pull (no extra call) and
   `average_volume_30_days` from the same pull: if `market_cap <
   universe.min_market_cap_usd`, OR `average_volume_30_days <
   universe.min_avg_daily_volume`, OR (`penny_stock_filter_enabled` and
   `current_price < universe.penny_stock_price_threshold_usd`) — remove
   this candidate from the watchlist entirely (same as
   `action: "invalidated_remove"` below) and log `{"stage":
   "breakout_watch", "action": "universe_recheck_remove", "symbol": ...,
   "reason": "market cap $<X> below universe.min_market_cap_usd
   ($<threshold>)" | "<the specific failing filter and its values>"}` —
   **before** running `breakout_pullback.py` for this candidate this
   cycle, so a universe-failing candidate is never evaluated for entry
   even once more. This never touches an already-open position (Step 1
   above is the only thing that can act on a held symbol); it only
   prevents a NOT-yet-bought watchlist candidate from entering while
   failing a current universe filter.
2b. **Watchlist size cap, right after the universe
   re-check above (same cycle, same `get_equity_fundamentals` pull
   reused, no extra call); a two-tier design, since a plain
   market-cap-only prune once dropped a genuinely strong same-day
   signal purely for its market cap — see
   `breakout_pullback.max_watchlist_size_note` for the full incident:**
   after the universe-filter removals above, if the watchlist's
   remaining size (including this cycle's own new 2a.1 flags, which
   are already written to the file by the time this step runs) exceeds
   `breakout_pullback.max_watchlist_size` — only when actually over the
   cap, not a continuous trim:
   - **Tier 1 — weak candidates first.** Among candidates whose own
     `flag_best_margin_ratio` is BELOW
     `conviction_filter.required_margin_multiplier` (these could never
     actually be traded even if they went on to trigger a pullback
     today, since they'd fail `conviction_filter` regardless — safe to
     drop by market cap among this group specifically, no tradeoff),
     sort by `market_cap` (from the same fundamentals pull) ascending
     and remove the lowest-market-cap ones first, one at a time, until
     back at `max_watchlist_size` OR this tier is exhausted.
   - **Tier 2 — only if tier 1 wasn't enough.** If the list is STILL
     over the cap after removing every tier-1 (weak) candidate, fall
     back to pruning among the remaining strong (>=
     `required_margin_multiplier`) candidates too, same market-cap-
     ascending order — the cap must always be enforced; strong signals
     are protected FIRST, not indefinitely, since a day with enough
     genuinely strong flags to exceed the cap on their own still needs
     a resolution.
   - Log `{"stage": "breakout_watch", "action": "size_cap_prune_remove",
     "symbol": ..., "market_cap": ..., "flag_best_margin_ratio": ...,
     "tier": 1|2, "reason": "watchlist over max_watchlist_size (<N>
     candidates > <cap>) -- removed as the lowest-market-cap <weak|
     strong> occupant"}` for each one removed, so the log itself shows
     which tier removed it.
   - Same scope restriction as the universe re-check above: never
     touches an already-held position, only prevents a not-yet-bought
     candidate from continuing to sit on (or join) an over-full
     watchlist.
3. For each candidate, increment `days_watched` by 1 only if today's
   date differs from that entry's own `last_updated_date` (so multiple
   cycles on the same trading day never inflate the count) — this keeps
   `days_watched` a genuine trading-day count, not a cycle count, since
   this sleeve runs several cycles per day.
3a. **Settled-extreme backfill** (fixes the same gap
   as 2a.1's intraday-extreme fix above): for any candidate where
   today's date differs from `last_updated_date` — i.e. at least one
   full trading day has elapsed since this candidate was last checked
   — pull `get_equity_historicals` (interval=day) for every calendar
   day from `last_updated_date` (exclusive) through yesterday
   (inclusive) for that symbol, and fold each day's real `high_price`
   into this candidate's `breakout_high` via `max()` for
   `direction: "up"`, or each day's real `low_price` via `min()` for
   `direction: "down"` (same bug class as the up-direction case,
   mirrored: a genuine intraday
   trough reached between two cycle checks is silently lost forever
   otherwise) — **before** step 4 runs. Without this, the exact same
   failure mode that motivated the up-direction fix (never corrected
   because nothing
   ever looked back at that day's settled bar) would happen to any
   down-flagged candidate's trough too. Today's own still-in-progress
   day has no settled bar yet and keeps relying on step 4's live-quote
   `current_price` as before; it self-corrects automatically the next
   time this backfill runs, once today's bar settles overnight.
4. Run `python3 scripts/python/breakout_pullback.py --batch` in one call
   covering every watchlisted symbol, passing each one's `baseline_price`,
   `breakout_high` (the value currently in the file, before this
   cycle's update — the script itself computes the updated value),
   `current_price`, `current_volume`, `avg_volume_30d`, `prior_close`,
   `days_watched`, `direction` (that candidate's
   own value from the watchlist file; omit only for an older watchlist
   entry with no such field, which the script defaults to `"up"`,
   unchanged behavior), and `peak_volume` (that candidate's own value
   from the watchlist file, enabling the volume-decline floor
   relaxation) from the steps above, and `config/strategies/swing_trade_rules.json`'s
   `breakout_pullback.min_retracement_pct`/`max_retracement_pct`/
   `invalidation_retracement_pct`/`volume_calm_multiple`/
   `max_days_watched`/`volume_decline_trigger_pct`/
   `relaxed_min_retracement_pct` as the shared global flags. Use the
   script's JSON output directly (`direction`, `breakout_high`,
   `retracement_pct`, `effective_min_retracement`, `in_band`,
   `stabilized`, `volume_calm`, `volume_decline_pct`, `invalidated`,
   `expired`, `triggered`, `action`) rather than recomputing any of it.
5. For each result:
   - **`action: "invalidated_remove"`** — the pullback blew through the
     invalidation level (essentially erasing the whole breakout move).
     Remove this symbol from the watchlist entirely. Log `"stage":
     "breakout_watch", "action": "invalidated_remove"` with the
     script's fields.
   - **`action: "expired_remove"`** — `days_watched` reached
     `breakout_pullback.max_days_watched` with no qualifying pullback.
     Remove from the watchlist. Log `"stage": "breakout_watch",
     "action": "expired_remove"` with the script's fields.
   - **`action: "hold_watching"`** — still waiting. Update this
     candidate's `breakout_high`, `days_watched`, and
     `last_updated_date` in the watchlist file (keep it in the array).
     Log `"stage": "breakout_watch", "action": "hold_watching"` with
     the script's fields.
   - **`action: "enter_pullback"` (direction `"up"`) or `"enter_bounce"`
     (direction `"down"`)** — the pullback/bounce,
     stabilization, and calm-volume conditions all hold this cycle.
     Both mean exactly the same thing operationally — a real,
     actionable **long** entry signal, only the direction of the prior
     move differs: log `"stage": "signal", "side": "long", "source":
     "breakout_pullback", "triggered": true, "signal_check":
     <the script's fields, plus baseline_price and breakout_high for
     the audit trail>, "flag_best_margin_ratio": <carried forward from
     when this candidate was flagged in 2a.1, above>` and carry it into
     2c below, exactly like an
     ordinary triggered signal. **Leave it on the watchlist for now**
     (only removed once Step 4 actually logs an `order` for it, or a
     future cycle invalidates/expires it) — a candidate that triggers
     but gets rejected downstream this cycle (capacity, conviction_filter,
     wash-sale) should get a fair chance to retrigger on a later cycle
     rather than being silently dropped; re-running this same
     `breakout_pullback.py` check fresh next cycle naturally handles
     that, whether conditions still hold or have since moved on.

Once an `order` is logged for a breakout-pullback candidate in Step 4
(placed or not — a rejected/blocked attempt still means this cycle's
scan surfaced and evaluated it), remove it from
`operations/watchlist/swing_breakout_watchlist.json` at that point —
its job is done, same one-shot convention as an ordinary signal today.

**2b. Short side.** For each symbol in `universe.short_etf_whitelist`
(no volume/penny-stock filtering — see `universe_filter_scope_note`;
these are individually curated, not screened),
pull its mapped underlying (`signal_thresholds.short_underlying_map`)
via `get_equity_quotes` + `get_equity_historicals`
(`short_underlying_lookback_trading_days`). A candidate qualifies if:
- `(close_Nd_ago - latest_close) / close_Nd_ago >= signal_thresholds.short_underlying_drop_pct`
  (i.e. the **underlying** dropped enough — not the inverse ETF's own
  price). Drop the inverse ETF from consideration if it's already
  swing-owned. Log `"stage": "signal", "side": "short"` with `underlying`,
  `signal_check`, and `triggered`.

No news search, no thesis — this is a mechanical technical gate only,
on both the flagging side (2a.1) and the pullback-entry side (2a.2).
Every symbol flagged in 2a.1 and every watchlist update in 2a.2 is
still logged regardless of what 2c below decides, so the daily report
can show what was seen even when nothing was traded.

**2b.5. Blacklist filter (buys only, skip entirely if Step 0.4b's
blacklist is empty).** For every candidate that triggered in 2a.2 or 2b,
drop it here — before spending a `conviction_filter.py` historicals call
on it — if its symbol (case-insensitive) is in Step 0.4b's blacklist.
Log `"stage": "risk_check", "passed": false, "side": "<long|short>",
"reason": "blacklist -- <symbol> is in operations/blacklist/symbol_blacklist.json (<its recorded reason>)"`
and do not carry it into 2c. A rejected 2a.2 candidate stays on the
breakout watchlist regardless (same as any other 2c/2d rejection) —
this filter only ever blocks the buy, never the watchlist tracking
itself.

**2b.6. Cross-sleeve risk-flag caution (buys only, skip entirely if
`cross_sleeve_risk_flag_guard.enabled` is `false`).** For every
candidate that passed 2b.5: check Step 0.4c's `"stage": "thesis"` lines
for one matching this symbol. If found and its `risk_flags` array is
non-empty, drop this candidate here too — before spending a
`conviction_filter.py` historicals call on it — log `"stage":
"risk_check", "passed": false, "side": "<long|short>", "reason":
"cross-sleeve caution -- momentum's Momentum Scan flagged <symbol> today with
risk_flags <list>, sitting idle rather than independently chasing the
same move"` and do not carry it into 2c. If no thesis line exists for
this symbol today, or one exists with an empty `risk_flags` array,
proceed to 2c normally. Same watchlist-retention behavior as 2b.5 — this
only ever blocks the buy, never the watchlist tracking itself.

**2b.7. Cross-sleeve same-day sell lock (buys only, skip entirely if
`config/strategies/momentum_trade_rules.json`'s `cross_sleeve_same_day_sell_lock.enabled`
is `false` — see that field's own note for the real incidents that
motivated it).** For every candidate
that passed 2b.6: read `operations/pending/sells_today.json` (never
grep `logs/jsonl/momentum/trade_log.jsonl`/
`logs/jsonl/freestyle/freestyle_trade_log.jsonl`/this sleeve's own
`logs/jsonl/swing/trade_log_swing.jsonl` for this — the whole point of
this ledger is to avoid needing that). If the file doesn't
exist, or its own `"date"` field isn't today's date, treat it as empty
(no cross-sleeve sell today) rather than erroring. Otherwise scan its
`"sells"` array for an entry whose `"symbol"` matches (case-
insensitive) — including one logged by this sleeve itself. If found,
drop this candidate here too — before spending a `conviction_filter.py`
historicals call on it — log `"stage": "risk_check", "passed": false,
"side": "<long|short>", "reason": "cross-sleeve same-day sell lock --
<its sleeve> sold <symbol> today (<its reason>), no sleeve may buy it
again before tomorrow"` and do not carry it into 2c. Same watchlist-
retention behavior as 2b.5/2b.6 — this only ever blocks the buy, never
the watchlist tracking itself. This is deliberately absolute (no price
condition, no gain/loss distinction) and independent of any per-sleeve
re-entry cooldown — it only ever lasts through today, clearing
automatically once the date rolls over.

**2c. Conviction filter (skip if `conviction_filter.enabled` is `false`).**
A triggered candidate from 2a.2 (a breakout-pullback entry) or 2b (a
short signal) is a candidate for evaluation, not yet a candidate for
sizing — this conservative gate decides whether it's actually worth
trading, per `config/strategies/swing_trade_rules.json`: crossing the raw entry condition
is necessary but not sufficient. **If this doesn't pass, do not carry
the candidate into Step 3 — sit idle on it this cycle rather than force
a low-conviction trade.** A rejected breakout-pullback candidate stays
on the watchlist (2a.2's own rule) and may qualify again on a later
cycle; a rejected short candidate is simply re-evaluated fresh next
cycle like before.

For every symbol that triggered in 2a.2 or 2b:
1. **Best margin ratio** — for a 2a.2 (breakout-pullback) candidate,
   use `flag_best_margin_ratio` carried forward from when it was
   flagged (2a.1) — the pullback-entry conditions themselves
   (retracement/stabilization/volume-calm) aren't threshold-ratio
   checks in the same sense, so this still scores the candidate on how
   strong its *original* breakout was, not the pullback. For a 2b
   (short) candidate, unchanged: compute `actual_value / threshold_value`
   for the underlying-drop condition (there's only ever one condition
   on the short side).
2. Pull `conviction_filter.volatility_lookback_trading_days` trading
   days of daily closes via `get_equity_historicals` (interval=day,
   split-adjusted; request enough calendar days back to cover
   weekends/holidays, drop `interpolated: true` bars) **for this
   symbol itself** — for a short-side candidate this means the inverse
   ETF's own closes, not the underlying's (the underlying's moves are
   what triggered entry, but it's the inverse ETF's own volatility that
   determines whether the ETF's price can plausibly reach the ETF's own
   take_profit target).
3. Run `python3 scripts/python/conviction_filter.py --best-margin-ratio <from step 1> --required-margin-multiplier <conviction_filter.required_margin_multiplier> --daily-closes <comma-separated closes from step 2> --min-bars <conviction_filter.min_bars> --max-holding-trading-days <time_exit.max_holding_trading_days> --target-pct <take_profit.tiers[0].gain_pct — the first, smallest tier only, the same entry bar this check has always used; the later tiers are upside optionality this gate doesn't need to see reachable> --min-volatility-to-target-ratio <conviction_filter.min_volatility_to_target_ratio>`
   and use its JSON output directly rather than recomputing any of it.
4. Log `"stage": "conviction_filter"` with the script's fields. If
   `passed` is `false`, this candidate goes no further this cycle —
   `"action": "sit_idle"` is the log's own action field, no separate
   rejection reason needed beyond the script's `reason`. If `passed` is
   `true`, carry it into Step 3 as an eligible new-entry candidate.

**If the script fails to run**, do not guess a result — treat as failed
(sit idle on that candidate this cycle) and log
`"stage": "conviction_filter", "passed": false, "action": "sit_idle", "notes": "conviction_filter.py failed to run -- skipped this cycle, verify manually"`.

**2d. Wash-sale guard (buys only, skip entirely if
`wash_sale_avoidance.enabled` is `false`).** For every candidate that
passed Step 2c: for each account in `wash_sale_avoidance.linked_accounts`,
call `get_pnl_trade_history` filtered to this symbol and collect the
dates of any closing trade realizing a negative gain within the
trailing `wash_sale_avoidance.lookback_window_days` days of today, in
**any** linked account — not just this sleeve's own `account_number`,
since the IRS rule is per-taxpayer, not per-account (this also
correctly blocks a swing buy into a symbol the **momentum** sleeve
recently sold at a loss in the same real account, and vice versa on
that sleeve's own side). If any such date is found, this candidate does
not proceed to Step 3 at all (neither ordinary sizing nor Step 3a
rotation) — log `"stage": "risk_check", "passed": false, "side":
"<long|short>", "reason": "wash sale guard -- <symbol> was sold at a
loss within the <lookback_window_days>-day window (<date>) in account
<account_number>"` and move to the next candidate. If nothing is found,
carry the candidate into Step 3 unchanged.

**If `get_pnl_trade_history` fails to retrieve cleanly for any linked
account**, fail safe — treat this candidate as blocked this cycle (same
log shape, `"reason": "wash sale guard -- get_pnl_trade_history failed
to retrieve cleanly for account <account_number>, blocked pending
verification"`). Do not guess.

## Step 3 — Day-trade guard, capacity, and sizing

0. **Open/close new-entry blackout** (only if
   `conviction_filter.skip_new_entries_at_open_and_close` is `true`):
   if this is the **first** scheduled cycle of the trading day (current
   time within `cadence.target_interval_minutes` of market open) or the
   **last** one (within `cadence.target_interval_minutes` of market
   close), no candidate from Step 2c may be sized or entered this cycle
   regardless of how strong its conviction_filter result was — log
   `"stage": "risk_check", "passed": false, "side": "<long|short>",
   "reason": "open/close blackout -- new entries withheld on the first/last cycle of the trading day"`
   for every otherwise-eligible candidate and skip straight to Step 3.2.
   This never affects exits (Step 1) — stop_loss/time_exit/take_profit
   sells still execute normally at open or close.
1. **Capacity**: from Step 0.6's swing-owned position reconstruction
   (`get_equity_positions` when `live`, `operations/tests/dry_run_positions.json` when
   `dry_run`), `open_long_slots = max_concurrent_long - (swing-owned
   long positions)`, `open_short_slots = max_concurrent_short -
   (swing-owned short/inverse-ETF positions)`. (Step 3a below can still
   open a buy on a side showing zero slots here, by first freeing one
   via a rotation sell.)
2. **Day-trade count** (informational only, per `day_trade_tracking` —
   see `config/strategies/swing_trade_rules.json`'s note on why this no longer blocks
   anything): scan `logs/jsonl/momentum/trade_log.jsonl` **and** `logs/jsonl/swing/trade_log_swing.jsonl` for
   `order` entries in the trailing `day_trade_tracking.lookback_business_days`
   business days; count a "day trade" as any symbol with both a buy and
   a sell `order` entry sharing the same `date`, in either log. This is
   `day_trades_used_5d` — log it on this cycle's `cycle_summary` line
   for the operator's own visibility; it does not gate any sell.
3. Pull `get_portfolio` for `total_value` (`account_equity_usd`) — used
   by the loss-limit check below, not by day-trade tracking.
4. **Loss-limit halt**: `get_realized_pnl` span=day and span=week
   (asset_classes=[equity]) for **this account** (same account as the
   momentum sleeve, so this naturally reflects both sleeves' realized
   P&L combined — that's intentional, since it's the same real dollars).
   Run
   `python3 scripts/python/pnl_pct.py --daily-realized-usd <day total_returns> --weekly-realized-usd <week total_returns> --account-value-usd <Step 0.3's real get_portfolio total_value, above> --daily-limit-pct <loss_limits.daily_loss_limit_pct_of_sleeve> --weekly-limit-pct <loss_limits.weekly_loss_limit_pct_of_sleeve>`
   (denominated against the account's live `total_value`, not a
   frozen `starting_capital_usd` basis — see
   `scripts/python/pnl_pct.py`'s own docstring for why; this sleeve
   does not declare its own `starting_capital_usd`, so nothing else
   here changes)
   and use its output directly. If `entries_halted` is true, no new
   entry or take-profit-driven re-entry is sized this cycle (sells from
   Step 1.3/1.4/1.5 are never halted). Log `"stage": "loss_limit_check"`.
5. **Sizing** (for every Step 2 candidate with `triggered: true`, that
   passed `cross_sleeve_guard`, and only up to `open_long_slots` /
   `open_short_slots`): reuse `scripts/python/position_sizing.py`.

   **Conviction tier (unified basis — this sleeve has
   no Momentum Scan thesis to grade, so it derives a tier mechanically instead
   of using a hardcoded synthetic value):** bucket each candidate's own
   `best_margin_ratio` (from Step 2a.1's `flag_best_margin_ratio` for a
   breakout-pullback candidate, or the equivalent margin computed in Step
   2b for a short candidate) via `take_profit.conviction_from_margin_ratio`'s
   existing `high_min_ratio`/`medium_min_ratio` thresholds — the same
   bucketing already used for that candidate's own take-profit
   sell-fractions — into `"high"` (`>= high_min_ratio`), `"medium"`
   (`>= medium_min_ratio`), or `"low"` (below `medium_min_ratio`, but
   always `>= conviction_filter.required_margin_multiplier` since it had
   to clear that to reach Step 2c at all). Pass this as the candidate's
   `conviction` field (`group` always `"new"` — this sleeve never
   top-ups, since a fresh signal on an already-swing-owned symbol is
   simply not a candidate, per Step 2's dedupe).

   **Total-value and cash-start (unified basis — not this sleeve's
   own separate `starting_capital_usd` basis):**
   pass `--total-value <Step 3.3's real get_portfolio total_value>` —
   the SAME real account value the momentum sleeve uses, closing the
   basis mismatch `capital_allocation_note` flagged. `--account-total-value`
   can now be omitted entirely (defaults to `--total-value`, which
   already is the real account value — same simplification the momentum
   sleeve's own Step 7 call already uses). **Cash-start** is the raw
   live `cash` from `get_portfolio` directly — no reservation carve-out
   (a fixed-dollar swing reservation was tried and retired: a stale
   reserved-cash figure caused
   artificial buy rejections unrelated to real cash availability).

   **VIX buy-big check, before this call:** if
   `config/strategies/momentum_trade_rules.json`'s `volatility_opportunism.vix_buy_big.enabled`
   is `true`, read `operations/pending/vix_buy_big_state.json` fresh
   (maintained solely by `scripts/shell/vix_watch_run.sh` — this task
   never writes it). If its own `date` equals today and `touched_today`
   is `true`, use `volatility_opportunism.vix_buy_big.boosted_conviction_pct`,
   `boosted_max_position_pct_of_account`, and
   `boosted_new_position_cap_pct_of_account` below in place of the
   normal `position_sizing.conviction_pct`/`max_position_pct_of_account`/
   `new_position_max_pct_of_account` — otherwise use the normal values.
   Log `"vix_buy_big_active": true|false` alongside the sizing results.
   `max_concurrent_long`/`min_cash_buffer_pct` are never swapped.

   Pass `--conviction-pct "high:<config/strategies/momentum_trade_rules.json
   position_sizing.conviction_pct.high (or boosted_conviction_pct.high per the
   VIX check above)>,medium:<...medium>,low:<...low>"`
   — the SAME canonical table momentum uses (single source of truth, not
   duplicated in `config/strategies/swing_trade_rules.json`) —
   `--concurrent-positions-start <sum of open long + short swing
   positions> --max-position-pct <config/strategies/momentum_trade_rules.json
   position_sizing.max_position_pct_of_account, or boosted_max_position_pct_of_account
   per the VIX check above> --new-position-cap-pct-of-account
   <config/strategies/momentum_trade_rules.json position_sizing.new_position_max_pct_of_account,
   or boosted_new_position_cap_pct_of_account per the VIX check above>
   --max-concurrent-positions <max_concurrent_long + max_concurrent_short>
   --min-cash-buffer-pct <config/strategies/momentum_trade_rules.json
   position_sizing.min_cash_buffer_pct> --min-top-up-usd 0
   --min-top-up-pct-of-target 0 [--entries-halted if Step 3.4 halted]` —
   the last two flags are required by the script's argparse but never
   exercised here since `group` is always `"new"`. The
   `new-position-cap-pct-of-account` clamp is now effectively inert here
   too (every conviction tier already tops out at 8%, well under 12.5%)
   but left in place as a backstop, same as the momentum sleeve. The
   script clamps (never rejects) an oversized new entry down to that cap
   rather than skipping it; a result with `new_position_cap_applied:
   true` means this happened — log it as-is, same as every other
   `risk_check` field.

   If `--cash-start` (the raw live cash figure above) is less than what
   sizing computed as needed, the order is still rejected by the
   script's own `min_cash_buffer_pct` check regardless — each sleeve's
   own buffer check against real cash is the only guard against
   overspending. **Known, accepted tradeoff**: whichever sleeve's cycle
   runs first in a given window can spend real cash the other sleeve
   also wanted, so a fully-funded-on-paper swing entry rejected on cash
   may simply mean momentum's own Step 7 already spent it this window —
   a fair, real-cash-driven rejection (both sleeves see the same real
   numbers), not an artificial one. Log `"stage": "risk_check"` for
   every candidate with the script's fields, `"side": "long"|"short"`.

## Step 3a — Opportunistic rotation (only when a side's capacity is full)

Skip this step entirely if `rotation.enabled` is `false`, if Step 3.4's
loss-limit check halted entries this cycle (`entries_halted: true` — no
point funding a buy that's about to be blocked), or if this cycle falls
in Step 3.0's open/close blackout window (a rotation buy is a
discretionary new-position decision, held to the same blackout as an
ordinary new entry).

Otherwise, for each side (long, short) independently, only when that
side's `open_*_slots` from Step 3.1 is `<= 0` **and** at least one Step
2c-passed, Step 2d-wash-sale-cleared candidate on that side was
rejected by Step 3.5's sizing purely for the concurrency cap (not a
cash-buffer rejection — selling one similarly-conviction-tier-sized
holding to fund one same-tier buy doesn't meaningfully change the
cash-buffer math, so rotation only ever targets the slot constraint):

1. **Pick the promising candidate**: the single highest-`best_margin_ratio`
   capacity-rejected candidate on this side (from Step 2c.1).
2. **Re-score every currently swing-owned position on this side** that
   is (a) not already queued for a stop_loss/time_exit/take_profit exit
   this cycle (Step 1), and (b) held at least
   `rotation.min_holding_trading_days_before_rotation` trading days
   (from Step 1.2's `trading_days_held` for that position this cycle —
   a position opened this same cycle has 0 days held and is never
   eligible): recompute this symbol's own Step 2 signal formula fresh
   today (long: `abs(latest_close-close_5d_ago)/close_5d_ago` and
   `latest_volume/avg_volume_30d`, `latest_volume` sourced per 2.0 above, using
   `signal_thresholds.long_lookback_trading_days`; short: the mapped
   underlying's drop over `short_underlying_lookback_trading_days`, via
   `signal_thresholds.short_underlying_map`) and take the higher of the
   two ratios (long) or the one ratio (short) as `current_margin_ratio`
   — **do not gate this on whether it still crosses 1.0**; a fully
   faded holding scoring well under 1.0 is exactly the signal this step
   needs to see.
3. **Pick the weakest eligible holding**: the lowest `current_margin_ratio`
   among the positions scored in step 2 (tie-break: more negative
   unrealized P&L first, using the fresh quote already pulled in Step
   1.1). If no holding on this side is rotation-eligible (all are
   exiting this cycle, or all are under the minimum hold), stop here for
   this side — log `"stage": "risk_check", "passed": false, "side":
   "<long|short>", "reason": "rotation candidate <promising symbol>
   (margin <X>x) queued but no held position on this side is
   rotation-eligible this cycle -- staying idle on capacity"`.
4. **Gate**: rotate only if `promising candidate's best_margin_ratio >=
   rotation.min_replacement_margin_multiple × weakest holding's
   current_margin_ratio` (treat a `current_margin_ratio` of `0` as
   automatically clearing the gate). If it fails, log `"stage":
   "risk_check", "passed": false, "side": "<long|short>", "reason":
   "rotation candidate <promising symbol> margin <X>x does not clear
   <weakest symbol>'s current margin <Y>x by the required <multiple>x --
   staying idle on capacity"` and stop for this side.
5. **If the gate clears** (and this side hasn't already hit
   `rotation.max_rotations_per_side_per_cycle` swaps this cycle): queue
   the weakest holding for a full-position sell with `sell_reason:
   rotation` (executed in Step 4, after stop-loss/time-exit/take-profit
   sells but before any buy). Log `"stage": "rotation"` with
   `rotated_out_symbol`, `rotated_out_current_margin_ratio`,
   `rotated_in_symbol`, `rotated_in_best_margin_ratio`,
   `required_multiple`, `actual_multiple`. Once the rotation sell
   executes and Step 4's fresh re-pull confirms the freed slot/cash,
   size and buy the promising candidate the same way Step 3.5 sizes any
   new entry, tagged `"position_action": "rotation_in"` on its
   `risk_check`/`order` lines so the log makes clear it was bought
   despite the side showing full capacity earlier this cycle.

A rotation sell is the **one** swing exit that is not unconditional,
mechanical risk management — unlike stop_loss/time_exit/take_profit it
is a discretionary, rules-bounded trade, so it is the only sell type
gated by the loss-limit halt and the open/close blackout.

## Step 4 — Execution

**Live-order gate — ALL must be true (independent of the momentum
sleeve's own gate):**
- `config/strategies/swing_trade_rules.json` `execution.mode == "live"`
- Step 0.5's dry-run cycle count `>= execution.dry_run_min_cycles_before_live`
- `starting_capital_usd_confirmed_by_deposit == true` (Step 0.1)
- `review_equity_order` for this order returned no blocking alert

**Breakeven floor hygiene, before any sell below:**
for every symbol about to be sold this cycle (stop-loss, time-exit,
take-profit, or rotation), call `get_equity_orders(symbol)` and check
for an open `stop_market` sell order (`type == "stop_market"`, `side
== "sell"`, `state` not in `filled`/`cancelled`/`rejected`/`failed`/
`voided`) — this sleeve's own `tasks/MONITOR_TASK.md` Step 2 is the only
place that ever places one (see `config/strategies/swing_trade_rules.json`'s
`breakeven_stop` block), but it can be resting on any swing-owned
symbol at any time. If found and `breakeven_stop.enabled` is `true`,
`cancel_equity_order` it before executing that symbol's sell below —
never let a resting floor order and this cycle's own sell fight over
the same shares. Log `{"stage": "breakeven_stop", "symbol": <symbol>,
"action": "cancel_for_sell", "order_id": "<cancelled id>", "mode":
"live"}`, or the same line with `"mode": "dry_run_flag_off"` and no
actual call if `enabled` is `false`.

Execute in this order: (1) stop-loss sells from Step 1.3, (2) time-exit
sells from Step 1.4, (3) take-profit sells from Step 1.5, (4) rotation
sells from Step 3a.5, (5) **re-pull fresh `get_portfolio`/
`get_equity_positions` state** — only needed when a rotation sell
executed this cycle, since its freed cash/slot must actually clear
before its winning candidate can be sized, same principle as
`tasks/MOMENTUM_EXECUTION_TASK.md`'s Step 6 re-pull; skip this re-pull if no rotation
sold anything this cycle (ordinary exits don't free same-cycle capacity
by design here — a stop-loss/time-exit/take-profit-to-zero's freed slot
is picked up by next cycle's Step 0.6, not this one; a **partial**
take-profit tier never frees a slot at all, this cycle or any later
one, since the position stays open), (6) approved new
entries from Step 3.5 and rotation-in buys from Step 3a.5 together
(long before short, no further ranking needed given flat per-slot
sizing).

For (1)-(5) (every sell — stop-loss, time-exit, take-profit, rotation):
call `review_equity_order` first; if it surfaces a blocking alert, do
not proceed regardless of mode, log verbatim, treat as rejected.
Otherwise follow the identical gate-open / `dry_run` /
`live_blocked_insufficient_cycles` branching and fill-confirmation
procedure as `tasks/MOMENTUM_EXECUTION_TASK.md` Steps 6/8 (same `get_equity_orders`
poll-once-more-after-~15s pattern, never more than twice), and call
`place_equity_order` when the gate is open — unconditional risk
management, unchanged from before.

For (6) (every buy — new entries and rotation-in): call
`review_equity_order` first, same rejection handling as above.
Otherwise follow the identical gate-open / `dry_run` /
`live_blocked_insufficient_cycles` / `live_blocked_capital_unconfirmed`
branching and fill-confirmation procedure as (1)-(5) above (same
`get_equity_orders` poll-once-more-after-~15s pattern, never more than
twice), and call `place_equity_order` when the gate is open — the
pre-trade estimate logged alongside each order uses `quote_ask`/
`quantity` here (a buy fills near the ask), not the `quote_bid` used
for sells, same convention as `tasks/MOMENTUM_EXECUTION_TASK.md`'s Step 8. **If this
candidate came from Step 2a.2 (`source: "breakout_pullback"`), remove
it from `operations/watchlist/swing_breakout_watchlist.json` now**
(rewrite the file) — its job is done once surfaced, per Step 2a.2's own
rule, regardless of the order's outcome. If `entries_halted` or the
gate is closed for any other reason, log the existing `dry_run` /
`live_blocked_*` branching as before — a capacity- or gate-closed
candidate is never placed.

Never call `place_equity_order` for a buy outside the gate. Never call
it for a sell outside the gate. Never change `execution.mode` yourself.

**Wash-sale flag on sells (informational only, never blocks a sell):**
whenever a stop-loss, time-exit, take-profit, or rotation sell realizes
a loss (compare `fill_price` to `entry_price`), check
`wash_sale_avoidance.linked_accounts` for a purchase of that symbol
within `lookback_window_days` days before today. Before flagging, call
`get_equity_positions` for every account in `linked_accounts` and
confirm at least one still holds a nonzero quantity of the symbol after
this sale, sourced from a purchase inside the lookback window — a
genuine surviving replacement lot, real shares only, never
`operations/tests/dry_run_positions.json` (a simulated position is never a real tax lot,
regardless of which sleeve holds it). Only then add
`"wash_sale_flag": true, "wash_sale_note": "possible wash sale --
<symbol> was bought in account <account_number> on <date>, within
<lookback_window_days> days of this sale, and a replacement position
remains held in account <holding_account_number> -- this loss may be
disallowed for tax purposes"` to that sell's `order` log entry, same
convention as `tasks/MOMENTUM_EXECUTION_TASK.md` Step 6. A `dry_run` sell never realizes
a real loss, so this check only ever finds something when a genuine
real trade (either sleeve, or a manual trade) qualifies — still worth
running every cycle regardless of mode, for the human's own visibility.

**Dry-run position tracking (only while `execution.mode` is `"dry_run"`;
skip this subsection entirely once it's `"live"`).** A dry-run order
never actually executes, so the simulated book in
`operations/tests/dry_run_positions.json` has to be updated by hand right after logging
each dry-run `order` line this step produces, so the next cycle's Step
0.6 sees it:
- **A dry-run stop-loss, time-exit, or rotation sell** — always a
  full-position exit for this sleeve — remove that symbol's entry from
  `positions` entirely.
- **A dry-run take-profit sell** — **partial** unless it's the tier
  whose `sell_fraction` is `1.0` (the last entry in `take_profit.tiers`
  by construction): reduce that symbol's `quantity` in `positions` by
  the fired tier's `quantity_sold`, leaving `entry_price`/`entry_date`
  unchanged (average cost doesn't move on a sell) — do **not** remove
  the entry. If a cycle's `fired_this_cycle` includes the final,
  fully-emptying tier (either alone or cascading past earlier
  not-yet-fired tiers in the same cycle), remove the entry entirely
  instead, same as any other full exit.
- **A dry-run buy** that Step 3.5 or Step 3a actually sized and approved
  (i.e. it would have been bought had the gate been open) — append a
  new entry: `symbol`, `side` (`long`/`short`), `quantity` (from the
  sizing script), `entry_price` (the `quote_ask` used on this order's
  log line), `entry_date` (today), `entry_timestamp` (this cycle's
  timestamp) and, for a Step 3a rotation-in buy, `position_action:
  "rotation_in"` too, so the tracker itself shows why a "full" side
  gained a new position.
- A candidate rejected by `review_equity_order`, by sizing, or never
  reaching Step 4 at all never touches this file.
- Rewrite the whole file each time (not append), the same convention as
  `logs/md/swing/trade_log_swing_recent.md` — it must always reflect the exact current
  simulated book, never a partial diff.
- Never read or write this file once `execution.mode` is `"live"` —
  real `get_equity_positions`/`place_equity_order` fully replace it at
  that point, with no migration of a simulated position into a real one.

## Step 5 — Logging

**Order lines and `sells_today.json` are written immediately when
placed, not batched here** (validated against a real incident: a
Monitor cycle — same mechanism applies to this file's own
cycles — placed a live full-position sell, then hit its budget cap
before reaching its own logging step, leaving the order on the broker
with zero log record of it; undiscovered until the operator manually
cross-checked broker state against the logs). Whenever Step 4
above calls `place_equity_order` and gets a response — placed or not,
filled or not — append that one `"stage": "order"` line to
`logs/jsonl/swing/trade_log_swing.jsonl` in its own small Edit/Write
call **right then**, before moving on. If the order fills and it's a
sell, also update `operations/pending/sells_today.json` (below)
**right then** too — that file gates momentum's same-day buy lock, so
a crash before it's updated risks a real cross-sleeve duplicate buy,
not just a missing audit line. This is the one exception to the
single "one Write per output file per cycle" efficiency rule above —
deliberately narrow: order placements are rare (typically 0-2 per
cycle, never once per candidate), so writing each one immediately
costs at most a couple of extra small Edit calls, nowhere near the
token cost that rule exists to avoid for the much higher-volume
signal/conviction_filter/stop_loss/take_profit check lines below,
which are still gathered and written in one batched call at the end
of the cycle as before.

Append every other stage to `logs/jsonl/swing/trade_log_swing.jsonl` (`market_conditions`,
`signal`, `breakout_flagged`, `breakout_watch`, `day_trade_check`,
`stop_loss`, `time_exit`, `take_profit`, `loss_limit_check`,
`risk_check`, `order`, `breakeven_stop`), matching `logs/jsonl/swing/trade_log_swing_template.jsonl`'s
shapes (`breakout_flagged`/`breakout_watch` come from
Step 2a — same file, no separate log). Every line needs a real
`"timestamp"` (`HH:mm:ss`). **Always append exactly one final
`cycle_summary` line per run**, even if nothing else happened:
```json
{"date": "YYYY-MM-DD", "timestamp": "HH:mm:ss", "stage": "cycle_summary", "mode": "dry_run|live", "candidates_considered": N, "orders_reviewed": N, "orders_placed": N, "day_trades_used_5d": N}
```
Load-bearing for Step 0.5's dry-run cycle count.

**`breakeven_stop`**: this file only ever logs it
with `"action": "cancel_for_sell"`, from Step 4's hygiene check — this
cycle never places or replaces the floor order itself (that's
`tasks/MONITOR_TASK.md` Step 2's job, on its own first-cycle-of-the-day
gate). See `config/strategies/swing_trade_rules.json`'s `breakeven_stop` block
for the full mechanics.

**`operations/watchlist/swing_breakout_watchlist.json`**: rewrite the
whole file (never append) whenever Step 2a adds, updates, or removes a
watchlist candidate — same convention as `operations/tests/dry_run_positions.json`. It
must always reflect the exact current watchlist; a stale or missed
update makes the next cycle's `days_watched`/`breakout_high` tracking
wrong.

**`operations/pending/sells_today.json`** (see
`config/strategies/momentum_trade_rules.json`'s `cross_sleeve_same_day_sell_lock` note):
for every `stop_loss`/`time_exit`/`take_profit` sell that actually
fills (an `"order"` line with `"action": "sell"` and `"order_state":
"filled"`), append one entry to this file's `"sells"` array
**immediately when that fill is confirmed, per the note above** —
not deferred to the end of the cycle: `{"symbol": "<symbol>",
"sleeve": "swing", "reason": "<stop_loss|time_exit|take_profit>",
"time": "<that order line's timestamp>"}`. If the file doesn't exist
yet, or its own `"date"` field isn't today's date, start fresh
instead of appending — `{"date": "<today>", "sells": [...]}`.
Full-rewrite the whole file either way; skip entirely on a cycle with
zero filled sells. Tiny and cheap — there is never a budget reason to
skip writing to it, let alone to defer it.

**After appending, regenerate `logs/md/swing/trade_log_swing_recent.md`** (full
overwrite) — same philosophy as `logs/md/momentum/trade_log_recent.md`: a short,
plain-English recap of today's swing cycles (all of them — this sleeve
may run a dozen times a day), covering currently-open swing positions
and their stop/target/time-exit status, any deferred take-profits (and
why), the latest loss-limit check, and any orders actually placed
today. `logs/jsonl/swing/trade_log_swing.jsonl` is the source of truth if the two ever
disagree.

## Hard rules

- Never change `execution.mode` or any `config/strategies/swing_trade_rules.json` value.
- Never call `place_equity_order` for a **sell** unless Step 4's
  live-order gate is open at that moment, using **this file's own**
  gate state — never the momentum sleeve's `config/strategies/momentum_trade_rules.json` execution
  state.
- Never call `place_equity_order` for a **buy** unless Step 4's
  live-order gate is open at that moment, using **this file's own**
  gate state — same rule as sells, above.
- `stop_loss`, `time_exit`, and `take_profit` sells always execute
  unconditionally — never blocked by a loss-limit halt (they're exits,
  not new risk), and never gated by day-trade count (`day_trade_tracking`
  is informational only — see `config/strategies/swing_trade_rules.json`'s note on why:
  FINRA eliminated the Pattern Day Trader framework 2026-06-04, and this
  pipeline never borrows on margin).
- Never open a new swing position in a symbol currently held by the
  momentum sleeve, or vice versa — `cross_sleeve_guard` is absolute.
- If required data can't be retrieved (portfolio, positions, P&L
  history), fail safe — treat the check as failed/halt new entries —
  and log exactly what failed. Do not fall back to manual computation
  for any script this spec calls out.
- Refuse to place any LIVE order while
  `starting_capital_usd_confirmed_by_deposit` is `false` — dry-run
  sizing may still proceed normally (against the real account's
  `total_value`, same as live sizing, since this sleeve no longer
  declares its own separate basis), as `dry_run` mode can never place a
  real order regardless.
- `operations/tests/dry_run_positions.json` is this sleeve's only record of its
  simulated open positions while `execution.mode` is `dry_run` — keep
  it in exact sync with every dry-run buy/sell logged this cycle (Step
  4), since a stale or missed update makes Step 0.6 blind to (or
  wrong about) an open simulated position on every later cycle. Never
  consult or modify it once `execution.mode` is `live`.
- A rotation sell (Step 3a) is the one exception to "stop_loss/time_exit/
  take_profit sells always execute unconditionally" above — it only
  ever happens under Step 3a's own bounded gate (margin multiple,
  minimum hold, at most `rotation.max_rotations_per_side_per_cycle` per
  side, never during the blackout, never while entries are halted),
  never on model judgment alone. Never rotate more positions than that
  cap in a single cycle even if more candidates would qualify.
- The wash-sale guard (Step 2d) only ever blocks a BUY (a new entry or a
  Step 3a rotation-in) — it must never block, delay, or resize a
  stop_loss/time_exit/take_profit/rotation SELL. A tax outcome never
  overrides risk management or an approved rotation.
