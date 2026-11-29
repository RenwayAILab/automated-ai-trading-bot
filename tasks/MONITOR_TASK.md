# Monitor — Lightweight Sell-Only Position Guard (Automated ~Hourly Task)


A cycle covering both sleeves' already-open positions — closes the gap
where a position can run up and give the whole move back between two
full cycles (see `config/strategies/momentum_trade_rules.json`'s
`stop_loss.profit_trail_note` for exactly that scenario). A third,
freestyle sleeve was covered here too at one point; that sleeve has
since been retired — see Step 3's own deprecation note; back down to
two sleeves now. `tasks/MOMENTUM_EXECUTION_TASK.md`
runs twice a day and `tasks/SWING_TASK.md` only twice a day
(see `config/plist/lab.renwayai.swing.plist`) — both because a
**full** cycle (watchlist scan, supplementary scan, conviction/entry-gate
checks, sizing, rotation) is expensive enough that running it more often
would risk the operator's Claude usage/session limits. This task is
deliberately **not** a full cycle: it only re-checks the mechanical,
price-reactive exits on positions that are already open, using the exact
same scripts and log files as the full cycles, so it can run more often
for a small fraction of the cost.

**Self-contained by design.** Every mechanical
step this cycle needs — the stop-loss/take-profit calculations, the
sell-execution procedure, the swing ownership-split reconstruction — is
inlined below, copied verbatim from `tasks/MOMENTUM_EXECUTION_TASK.md`/`tasks/SWING_TASK.md`'s
own steps at the time of writing. **This cycle must never open
`tasks/MOMENTUM_EXECUTION_TASK.md` or `tasks/SWING_TASK.md`** —
reading those for a handful of mechanical checks was
measured burning 5-8 million tokens on a single quiet tick, the single
largest cost driver found in a token-usage audit. If either
file's own relevant step is ever changed, this file's copy
of it must be updated to match in the same change — **this file's own
correctness depends on staying byte-for-byte equivalent in logic to the
sections it copies, not merely similar.** A human or agent editing
`tasks/MOMENTUM_EXECUTION_TASK.md` Step 5/6 or `tasks/SWING_TASK.md` Step 0.6/1/4 in a way that
changes behavior must mirror that change here in the same commit.
(`FREESTYLE_TRACK_TASK.md` is no longer in scope here — see Step 3's
retirement note.)

**Scope — sell-side only, always:**
- Runs: stop-loss (momentum + swing, including the `profit_trail`
  check), take-profit tiers + the 52-week-high exit (momentum),
  take-profit tiers (swing), time-exit (swing).
- Never runs: signal scanning, news search, thesis, entry gates,
  position sizing, opportunistic rotation, or conviction-trim. None of
  those are reactions to price moving against an open position — they
  stay on `tasks/MOMENTUM_SCAN_TASK.md`/`tasks/MOMENTUM_EXECUTION_TASK.md`/`tasks/SWING_TASK.md`'s own,
  less frequent cadence. This cycle never opens a new position and
  never tops up an existing one on either sleeve.

Authorized to place real live **sell** orders under the same kind of
narrow condition as `tasks/MOMENTUM_EXECUTION_TASK.md`/`tasks/SWING_TASK.md`'s own live-order
gates — reusing each sleeve's **own** `execution.mode` and dry-run
cycle count from its own risk-rules file, never a separate gate invented
for this task. That authorization must be given explicitly, in advance,
by whoever operates this pipeline. Do not add, remove, or loosen any
gate condition on your own judgment.

**Scheduling note**: this file defines the cycle's own logic, not how
often it's invoked — see `scripts/shell/monitor_cron_run.sh` /
`config/plist/lab.renwayai.monitor.plist` for the actual LaunchAgent.
Fire times are fixed, weekday times chosen to fall strictly between
`tasks/MOMENTUM_EXECUTION_TASK.md`'s and `tasks/SWING_TASK.md`'s own
fixed fire times (per their own plists), since both of those already
run their own stop-loss/take-profit/time-exit checks as part of a full
cycle — a monitor tick at the same moment would be redundant. Keep this
task's own fire count/spacing modest: all three pipelines (this one,
swing, and Momentum Scan/Execution) share one account-wide Claude
usage/session budget, so firing this too often risks exhausting it.

**Token-efficiency requirements:** logs/jsonl/momentum/trade_log.jsonl
and logs/jsonl/swing/trade_log_swing.jsonl are large and grow daily (bounded going
forward by `scripts/python/archive_trade_log.py`'s weekly LaunchAgent, but
still substantial) — when a step below needs a symbol's recent history,
use a targeted shell search (`grep '"symbol": "<SYM>"' logs/jsonl/momentum/trade_log.jsonl |
tail -N`, or similar) via Bash instead of the Read tool on the whole
file; never Read either trade log file in full this cycle. Pull
`get_equity_quotes` once for every symbol needed this cycle and
`get_equity_positions` once, reusing both across every sleeve's checks.
Write each output file (`logs/jsonl/momentum/trade_log.jsonl` append,
`logs/jsonl/swing/trade_log_swing.jsonl` append,
`logs/md/momentum/trade_log_recent.md`, `logs/md/swing/trade_log_swing_recent.md`) with one Write/Edit
call per file covering everything this cycle has to say, not one call
per log line or section.

**Use `--batch` mode for `scripts/python/stop_loss.py` and
`scripts/python/take_profit.py` instead of one Bash call per symbol per
script.** Measured: a monitor tick was still costing 5-8M tokens even
after the fixes above, because checking N held positions took 2N+
separate Bash calls (one stop_loss.py + one take_profit.py per symbol)
— and every extra turn resends the accumulated conversation, so turn
count drives cost roughly quadratically, not linearly. Both scripts now
accept `--batch`, reading a JSON array of per-position objects from
stdin and returning a JSON array of results in the same shape as
before (just tagged with `"symbol"`) — global policy flags
(`--mode`, `--hard-stop-pct`, etc.) stay on the CLI and apply to every
position by default, overridable per-position when a value genuinely
differs (e.g. swing's long vs. short `hard_stop_pct`). See either
script's own docstring/`--help` for the exact JSON shape. Gather every
held position's inputs (quotes, daily-closes/highs, already-fired
tiers) first, then make ONE `--batch` call per script covering every
symbol that needs it this cycle, instead of looping per symbol. Batch
mode is byte-for-byte identical to running each position through the
single-CLI mode separately — verified by direct comparison when it was
added — so this changes nothing about what triggers or gets logged.

None of this changes what gets checked, triggered, or logged — only how
many tool calls and how much file content it takes to get there.

## Step 0 — Load state (every run)

1. Read `config/strategies/momentum_trade_rules.json` and `config/strategies/swing_trade_rules.json`
   **fresh** — never cached across runs. Also read `config/local/setup.json`
   **fresh** too (gitignored, per-deployment).
2. Determine today's date/day-of-week mechanically
   (`TZ='America/Chicago' date +'%Y-%m-%d %A'`).
3. **Trading-day gate** (backstop only — the LaunchAgent's own
   Weekday-only `StartCalendarInterval` already skips weekends; this
   catches a holiday the calendar times don't know about). If today is
   a Saturday/Sunday or listed in `config/strategies/momentum_trade_rules.json`'s `market_calendar`
   (`closed_dates_<year>`), log
   `{"date": "<today>", "timestamp": "<HH:mm:ss>", "stage": "cycle_summary", "cycle_type": "monitor_only", "market_open": false, "reason": "<weekend | holiday: <date>>", "candidates_considered": 0, "orders_reviewed": 0, "orders_placed": 0}`
   to **both** logs (`logs/jsonl/momentum/trade_log.jsonl`, `logs/jsonl/swing/trade_log_swing.jsonl`),
   write nothing else per Step 4's logging policy, and stop — skip
   every step below.
4. **Live sanity check**: pull `get_equity_quotes` for `config/strategies/momentum_trade_rules.json`'s
   `market_conditions.benchmark_symbol`. If `quote.state` is not
   `"active"` or `quote.has_traded` is `false`, treat exactly like a
   closed market (same log-and-stop as Step 0.3, with
   `"reason": "benchmark quote not active despite calendar expecting an open market -- treating as closed, verify manually"`).
5. Pull `get_equity_positions` once (`account_number` from
   `config/local/setup.json` — the same live account both sleeves trade) —
   reused for both Step 1 and Step 2 below, no second call needed.
6. Read `logs/jsonl/swing/trade_log_swing.jsonl`'s most recent `order` entry per symbol
   (targeted grep, not a full Read — see the token-efficiency note
   above) — needed to split Step 0.5's positions between the two
   sleeves (Step 1.1 below), same lookup Step 2.1's ownership-split
   rule below uses for its own purposes.

## Step 1 — Momentum sleeve (`config/strategies/momentum_trade_rules.json` / `logs/jsonl/momentum/trade_log.jsonl`)

**SPY rally trim check:** if `volatility_opportunism.spy_rally_trim.enabled`
is `true`, pull a fresh `get_equity_quotes` for `SPY` and compute
`(current_price - prior_close) / prior_close`. If `>=
spy_rally_trim.spy_move_threshold_pct` (1%), for every momentum-owned
position with `gain_pct > 0` and own `entry_date` NOT today (same
reasoning and carve-out as `overnight_gap_trim`'s own same-day-entry
exclusion just below — see
`config/strategies/momentum_trade_rules.json`'s
`overnight_gap_trim.same_day_entry_carve_out_note`): skip if today's own
`logs/jsonl/momentum/trade_log.jsonl` already has a `"sell_reason":
"spy_rally_trim"` order for that symbol today; otherwise sell
`spy_rally_trim.trim_sell_fraction` (12.5%) of current quantity, same
`sell_reason`. Never touches stop_loss's own band, never fires on
`gain_pct <= 0`. Log `{"stage": "spy_rally_trim_check", "spy_move_pct":
..., "triggered": true|false, "cycle_type": "monitor_only"}` once per
cycle.

**Overnight gap trim check, next:** if
`volatility_opportunism.overnight_gap_trim.enabled` is `true`, for
every momentum-owned position, compute `(current_price -
prior_close) / prior_close` **for that position's own symbol** (not
SPY). If `>= overnight_gap_trim.gap_threshold_pct` (12%) and
`gain_pct > 0` and this position's own `entry_date` is NOT today
(a same-day entry's "gap" vs. `prior_close` reflects the entry decision
itself, not a genuine overnight move against an already-held position;
validated against a real case where a same-day buy got immediately
trimmed 70% because it had already gapped double digits intraday
before entry — not the scenario this check exists to catch): skip if
today's own
`logs/jsonl/momentum/trade_log.jsonl` already has a `"sell_reason":
"overnight_gap_trim"` order for that symbol today; otherwise sell
`overnight_gap_trim.trim_sell_fraction` (70%) of current quantity,
same `sell_reason`. Never touches stop_loss's own band, never fires on
`gain_pct <= 0`. Log `{"stage": "overnight_gap_trim_check", "symbol":
..., "gap_pct": ..., "triggered": true|false, "cycle_type":
"monitor_only"}` once per position per cycle.

**Off-cycle breakeven-floor fill check, decoupled from the once-per-day
gate below (see the rationale right after it), runs on EVERY Monitor
cycle this sleeve has, for every
momentum-owned position, regardless of whether today's full
reconciliation below has already run:** for each position, call
`get_equity_orders(symbol=<symbol>)` and look for any order with
`type == "stop_market"`, `side == "sell"`, `state == "filled"` whose
`id` does NOT already appear as an `order_id` on a `"stage": "order"`
line anywhere in this sleeve's own trade log (any date) — a resting
floor order this pipeline placed on an earlier cycle that has since
filled for real but was never logged as an ordinary sell. If found,
backfill it immediately, before doing anything else with this
position this cycle: log an ordinary sell `{"stage": "order", "mode":
"live", "symbol": <symbol>, "action": "sell", "sell_reason":
"breakeven_stop", "order_type": "stop_market", "quantity": <order's
cumulative_quantity>, "order_id": <the order's id>, "order_state":
"filled", "fill_price": <order's average_price>, "fill_quantity":
<order's cumulative_quantity>, "realized_pnl_usd": round((fill_price -
average_cost) * cumulative_quantity, 2), "wash_sale_flag": false,
"cycle_type": "off_cycle_fill_backfill", "notes": "Backfilled -- this
floor order filled off-cycle at <order's last_transaction_at> and was
never logged until this cycle noticed it via get_equity_orders."}` —
distinct `cycle_type` so this is never mistaken for a normal
cycle-driven action. This only corrects the LOG; `get_equity_positions`'
own quantity already reflects the real fill regardless, so no live
exposure changes. **Keep this cycle's `get_equity_orders(symbol)`
response** — the once-per-day block below needs it too (for its own
existing-floor-order lookup) and must not call again for the same
symbol in the same cycle.

**Why decoupled from the once-per-day gate:**
the original once-per-day design (below) bounded detection to "at most
1 day late," accepted as a conservative tradeoff against extra
`get_equity_orders` calls every cycle. Validated against a real case
where a breakeven floor placed on a sleeve's first monitor cycle of
the day filled later that same day; the day's later monitor cycles
correctly skipped the once-per-day-gated block per its own design, so
this reconciliation step itself never caught the fill same-day — it
was only caught because `tasks/MOMENTUM_EXECUTION_TASK.md`'s own,
unrelated Step 4 ownership check (momentum-only) happened to also
validate quantities and noticed the mismatch. A lucky, indirect catch,
not a guaranteed one: `tasks/SWING_TASK.md`
has no equivalent ownership-reconstruction step, so the identical gap
on a swing-owned position would have had no same-day safety net at
all. Running just this fill-check every cycle (reusing the same
`get_equity_orders` call the once-per-day block already needs, so this
adds no extra calls on the day's first cycle, only on later cycles
that previously skipped the whole block) closes the gap to "within one
Monitor cycle" (every 2-3 hours) for both sleeves, independent of
whether some other step happens to notice.

**Breakeven floor order reconciliation, next, only
on this sleeve's first Monitor cycle of the trading day:** check
`logs/jsonl/momentum/trade_log.jsonl` for a `"stage": "cycle_summary",
"cycle_type": "monitor_only"` line dated today — if one already
exists, skip this entire block for the rest of this cycle (today's
reconciliation already ran; the off-cycle fill check above still ran
regardless). Otherwise, for every momentum-owned
position (see `config/strategies/momentum_trade_rules.json`'s `breakeven_stop` block
for the full rationale — a broker-side floor underneath
`stop_loss.profit_trail_activation_pct`'s existing software-only
trailing logic):
- **`peak_gain_pct` (see below), not a point-in-time
  price check:** pull daily `high_price` bars via
  `get_equity_historicals` (interval=day, split-adjusted) from this
  holding period's `entry_date` through yesterday, plus today's own
  developing high via `5minute`-interval bars from market open through
  now (or from entry's own order timestamp instead of market open if
  `entry_date` is today) — the exact same procedure Step 1.2/2.2.3's
  stop-loss check already uses for `profit_trail_activation_pct`
  below; reuse that pull for this position this cycle instead of
  calling again if it already ran. `running_high = max(those daily
  highs, today's developing high, current_price)`. `peak_gain_pct =
  (running_high - average_cost) / average_cost`. Also keep
  `gain_pct = (current_price - average_cost) / average_cost` (the
  plain point-in-time figure) for the log line only.
  **Why this matters:** validated against a real backtest finding a
  position's actual peak gain was a short intraday spike that had
  already faded by the next morning's check — a point-in-time
  `gain_pct` comparison, checked once (or even three times) a day,
  missed it entirely, because the spike happened *between* checks.
  `peak_gain_pct` catches it the
  first time a new day's check runs after that spike's own day is
  complete, since the daily-highs pull (entry_date through
  *yesterday*) always includes that full prior day's settled high,
  regardless of what the instantaneous price is doing right now. This
  does mean the floor can go straight from "not yet placed" to
  "placed and immediately filled" in the same check, if `current_price`
  has already fallen back through `average_cost` by the time a stale
  peak is retroactively recognized — that's correct, intended
  behavior (same one-day-lag tradeoff `profit_trail_activation_pct`
  already accepts elsewhere), not a bug: better to exit near breakeven
  late than ride the position down to the ordinary wider stop_loss
  band with no protection in between.
- `whole_qty = floor(shares_available_for_sells)` from
  `get_equity_positions`.
- Find the existing floor order for this symbol, if any, from the
  **same `get_equity_orders(symbol)` response the off-cycle fill check
  above already pulled this cycle** (do not call again): any order
  with `type == "stop_market"`, `side == "sell"`, and a non-terminal
  `state` (not `filled`/`cancelled`/`rejected`/`failed`/`voided`) — by
  construction, any `filled` order here was already backfilled by the
  step above, so this lookup only ever sees genuinely-open orders or
  none.
- If `peak_gain_pct >= breakeven_stop.activation_pct` and `whole_qty >= 1`:
  target is `{quantity: whole_qty, stop_price: round(average_cost +
  breakeven_stop.price_buffer, 2)}` — the buffer (flat $0.05) prices
  the floor a few cents ABOVE cost rather than
  exactly at it, so a fill always books a tiny realized GAIN rather
  than a tiny realized loss, avoiding an immaterial wash-sale flag.
  - No existing floor order → action `place`.
  - Existing floor order whose `quantity` or `stop_price` differs from
    target (a top-up changed average cost, an earlier partial sell
    changed `whole_qty`, or an older order was placed before the
    price_buffer existed) → action `replace` (cancel the old one,
    place a new one).
  - Existing floor order already matches target → action `none` (do
    not touch the broker for no reason).
- Else (`peak_gain_pct` has never cleared the bar, or `whole_qty < 1`):
  if an existing floor order is found and `whole_qty < 1` now → action
  `cancel_undersized` (can no longer maintain a whole-share order; the
  fractional remainder falls back to the ordinary stop-loss check
  below only). Otherwise → action `none` — **never cancel a floor
  order just because current `gain_pct` dipped back down**; a resting
  breakeven order already placed is still valid protection regardless,
  and `peak_gain_pct` only grows over a holding period, never shrinks.
- For `place`/`replace`: if `replace`, call `cancel_equity_order` on
  the old `order_id` first. Then, if `breakeven_stop.enabled` is
  `true`: call `review_equity_order` (symbol, side=sell,
  type=stop_market, quantity=whole_qty, stop_price=target,
  time_in_force=breakeven_stop.time_in_force, market_hours=regular_hours)
  — if it surfaces a blocking alert, do not place, log verbatim, treat
  as rejected (note: `review_equity_order` does **not** reliably catch
  a fractional-quantity rejection — moot here since `whole_qty` is
  always a whole number by construction). Otherwise call
  `place_equity_order` with the same parameters plus a fresh `ref_id`.
  Log `{"stage": "breakeven_stop", "symbol": <symbol>, "gain_pct":
  ..., "peak_gain_pct": ..., "average_cost": ..., "whole_qty": ...,
  "action": "place"|"replace", "order_id": "<new id>", "stop_price":
  ..., "mode": "live", "cycle_type": "monitor_only"}`. If `enabled` is
  `false`, log the same line with `"mode": "dry_run_flag_off"` and
  skip both the cancel and the place call entirely.
  - **Market-order fallback on a marketable-stop rejection.** Call
    `get_equity_orders` with this `order_id` to confirm its state (same
    immediate-then-15s-wait-once pattern as Step 6's execution pass).
    If `state` is `rejected`, pull one fresh `get_equity_quotes` price
    and check whether it has fallen to or below `stop_price`: if so,
    the stop would have triggered the instant it rested, which is why
    the broker rejected it as already-marketable rather than queuing
    it — don't wait for next cycle to re-attempt the same stop_market
    order, since it will only be rejected again. Fall back immediately,
    same cycle: call `review_equity_order` (symbol, side=sell,
    type=market, quantity=whole_qty, market_hours=regular_hours); if it
    surfaces a blocking alert, do not place, log verbatim, stop (the
    ordinary stop_loss check remains the primary protection regardless).
    Otherwise call `place_equity_order` with those parameters and a
    fresh `ref_id`, confirm the fill the same way Step 6 does, and log
    `{"stage": "breakeven_stop", "symbol": <symbol>, "action":
    "market_fallback", "order_id": "<market order id>", "fill_price":
    <average_price if filled>, "fill_quantity": <cumulative_quantity if
    filled>, "mode": "live", "cycle_type": "monitor_only", "notes":
    "stop_market floor placement <order_id> rejected -- price <fresh
    quote> already through stop_price <target> -- sold at market
    instead"}`. If the fresh quote is still above `stop_price` (a
    rejection for some other reason), do not fall back — the existing
    `place_rejected` log line stands and the floor is retried next
    cycle as before.
- For `cancel_undersized`: same cancel-and-log pattern as above (no
  replacement placed), `"action": "cancel_undersized"`.
- For `none`: still log one line per position — `{"stage":
  "breakeven_stop", "symbol": <symbol>, "gain_pct": ..., "peak_gain_pct":
  ..., "whole_qty": ..., "existing_order_id": <id or null>, "action":
  "none", "enabled": <breakeven_stop.enabled>, "cycle_type":
  "monitor_only"}` — this is what makes the flag-off review period
  legible before anyone flips `breakeven_stop.enabled` to `true`.

1. **Ownership split**: a symbol from Step 0.5 belongs to **swing** if
   `logs/jsonl/swing/trade_log_swing.jsonl`'s most recent `order` entry for it is a `buy`
   not yet fully closed by a later swing sell (Step 2.1's own test
   below, reused verbatim so the two sleeves' boundary is never
   redefined in two places). Every other open position here belongs to
   **momentum**.

2. **Stop-loss check.** For each momentum-owned position:
   - Pull a fresh `get_equity_quotes` price (reuse Step 0.5's positions
     pull for quantity/average cost; only the price needs to be fresh).
   - Check `logs/jsonl/momentum/trade_log.jsonl` (targeted grep, not a full Read) for
     whether any `take_profit` gain tier **or** the `high_52wk_exit` has
     fired for this position's current holding period (since quantity
     last reached zero). Either one flips the stop into its post-tier
     mode.
   - **Pull daily `high_price` bars whenever a tier has fired, OR
     whenever `config/strategies/momentum_trade_rules.json`'s `stop_loss.profit_trail_activation_pct`
     is set** (not just on a fired tier) — via `get_equity_historicals`
     (interval=day, split-adjusted) from the holding period's entry
     date (the buy that started it from zero) through yesterday, for
     `--daily-highs`. The profit-trail check needs this on *every*
     position to know whether the running high (including a prior day's
     intraday print this cycle's own point-in-time quote can't see)
     ever cleared the activation bar.
     - If a tier has fired: pass `--take-profit-tier-fired` and
       `--post-tier-min-stop-pct`/`--post-tier-max-stop-pct` from
       `config/strategies/momentum_trade_rules.json` (this always wins over the profit-trail below).
     - Else, if `stop_loss.profit_trail_activation_pct` is set: pass
       `--profit-trail-activation-pct <that value>
       --profit-trail-min-stop-pct <stop_loss.profit_trail_min_stop_pct>
       --profit-trail-max-stop-pct <stop_loss.profit_trail_max_stop_pct>`
       alongside the same `--daily-highs`. Omit all three
       `--profit-trail-*` flags if `profit_trail_activation_pct` is
       absent from `config/strategies/momentum_trade_rules.json`.
   - **Whenever the daily-highs pull above ran** (tier fired, or
     `profit_trail_activation_pct` set), **also fold in today's own
     developing high** — the settled-bars pull above
     only covers full trading days through *yesterday*, so a position
     making a fresh intraday high *today* and fading the same day has
     its stop computed against a reference silently missing that peak
     for the rest of the day, no matter how many cycles re-check it
     (validated against a real case where a tracked trailing high
     stayed stuck at a prior day's settled close even after a real
     intraday high well above it that same day, delaying the stop and
     causing a meaningfully larger realized loss than intended — see
     `tasks/MOMENTUM_EXECUTION_TASK.md`'s own copy of this note, kept byte-for-byte
     equivalent per this file's own header rule). Pull today's own
     `5minute`-interval bars from market open through now — **unless
     this holding period's own entry (the buy that started it from
     zero, `trailing_high_since`) happened today, in which case start
     the pull at that entry's own order timestamp instead of market
     open, never earlier (validated against a real case: a position
     was bought by momentum after the symbol had already spiked and
     faded earlier that same morning under a position the swing sleeve
     had independently opened and already stopped out of hours
     earlier — folding in the full market-open-to-now high wrongly
     credited this brand-new momentum position with a peak it was
     never exposed to,
     firing a profit-trail stop on a position that was in fact sitting
     at only a tiny loss. A print from before this entry existed was
     never something this position could give back, and must never
     count against its own stop)** — and take the max `high_price`
     across whichever window applies; append this one value to the same
     `--daily-highs` list passed to the script below.
   - If `config/strategies/momentum_trade_rules.json`'s `stop_loss.mode` is `"volatility_scaled"`
     and the position is not currently showing a gain on average cost,
     pull the last `stop_loss.volatility_lookback_trading_days` trading
     days of daily closes via `get_equity_historicals` (interval=day,
     split-adjusted; request ~30 calendar days back to cover
     weekends/holidays, drop any `interpolated: true` bars), oldest
     first through yesterday, for `--daily-closes`. Skip this pull on a
     gain — the script itself also skips the computation in that case.

   Run:
   `python3 scripts/python/stop_loss.py --average-cost <avg cost> --current-price <fresh quote> --mode <stop_loss.mode> --hard-stop-pct <stop_loss.hard_stop_pct> --volatility-multiplier <stop_loss.volatility_stdev_multiplier> --min-stop-pct <stop_loss.min_stop_pct> --max-stop-pct <stop_loss.max_stop_pct> --post-tier-min-stop-pct <stop_loss.post_tier_min_stop_pct> --post-tier-max-stop-pct <stop_loss.post_tier_max_stop_pct> --fallback-stop-pct <stop_loss.fallback_stop_pct> --min-bars 10 [--daily-closes <comma-separated closes>] [--take-profit-tier-fired --daily-highs <comma-separated highs> --trailing-high-since <entry date>] [--profit-trail-activation-pct <stop_loss.profit_trail_activation_pct> --profit-trail-min-stop-pct <stop_loss.profit_trail_min_stop_pct> --profit-trail-max-stop-pct <stop_loss.profit_trail_max_stop_pct> --daily-highs <comma-separated highs> --trailing-high-since <entry date>]`
   and use its JSON output directly (`stop_reference_basis`,
   `stop_reference_price`, `drawdown_pct`, `stop_pct_used`, `stdev_20d`
   when computed, `stop_pct_clamp`, `profit_trail_activated`,
   `fallback_reason` when the fallback applied, `triggered`, `action`)
   rather than recomputing any of it.

   **If the script fails to run**, do not guess a result: log
   `"stage": "stop_loss"` with `"stop_pct_used": null, "triggered":
   false, "action": "halt_entries_check_manually", "notes": "stop_loss.py
   failed to run — verify this position's stop manually before next
   cycle"`. Do not fall back to manual computation.

   If `triggered` is true — immediate full-position sell, executed in
   this step's execution pass below. Log `"stage": "stop_loss"` with
   the script's `stop_pct_used`, `stop_reference_basis`,
   `stop_reference_price`, `stop_pct_clamp`, `trailing_high_since` when
   trailing, `profit_trail_activated` whenever
   `--profit-trail-activation-pct` was passed (even when it didn't
   trigger), the script's own `"notes": "gain, stop not computed"`
   as-is when `stop_pct_used` is null, and `stdev_20d`/`fallback_reason`
   when present.

3. **Take-profit check.** Using the same quote/position pull as the
   stop-loss check (no need to call again), check `logs/jsonl/momentum/trade_log.jsonl`
   (targeted grep) for `"stage": "take_profit"` entries for this symbol
   at each gain tier's exact `gain_pct`, logged since the position's
   quantity last reached zero — collect the `gain_pct` values already
   fired this holding period. Separately, note whether a `"stage":
   "take_profit", "high_52wk_exit": true` line exists for this symbol
   since the position last reached zero.

   **Build the `--tiers` string per conviction.** For each entry in
   `config/strategies/momentum_trade_rules.json` `take_profit.tiers`, pair its `gain_pct` with
   `sell_fraction_by_conviction[<this symbol's most recent thesis
   conviction from logs/jsonl/momentum/trade_log.jsonl>]`.

   **52-week-high exit inputs (only when
   `take_profit.high_52wk_exit.enabled` is `true`).** Pull ~370
   calendar days of daily `high_price` bars via `get_equity_historicals`
   (`interval=day`, split-adjusted, drop `interpolated: true` bars),
   take the max as `trailing_252d_high`; cross-check against this
   symbol's `get_equity_fundamentals` `high_52_weeks` and use the
   **lower** of the two if they diverge by more than 5%. Pass
   `--high-52wk-trigger <that value> --high-52wk-proximity-pct
   <take_profit.high_52wk_exit.proximity_pct> --high-52wk-sell-fraction
   <take_profit.high_52wk_exit.sell_fraction>`, plus
   `--high-52wk-already-fired` if the line noted above exists.

   Run:
   `python3 scripts/python/take_profit.py --average-cost <avg cost> --current-price <fresh quote> --quantity <quantity> --tiers <built per conviction, above> [--already-fired <comma-separated gain_pct values already fired this holding period>] [--high-52wk-trigger <px> --high-52wk-proximity-pct <pct> --high-52wk-sell-fraction <frac> [--high-52wk-already-fired]]`
   and use its JSON output directly (`gain_pct`, `tiers_status`,
   `fired_this_cycle`, `high_52wk_exit`, `triggered`, `action`) rather
   than recomputing any of it.

   **If the script fails to run**, log `"stage": "take_profit"` with
   `"triggered": false, "action": "halt_entries_check_manually",
   "notes": "take_profit.py failed to run — verify this position's
   tiers manually before next cycle"`.

   **If `fired_this_cycle` is non-empty** — each fired gain tier is
   executed below, no thesis review. Log one line per entry in it
   (already in ascending order), `"stage": "take_profit", "triggered":
   true, "action": "sell_partial_position"`, with `"tier_gain_pct"`,
   `"sell_fraction"`, `"quantity_before"`, `"quantity_sold"` straight
   from that entry, plus the script's top-level `"gain_pct"` and
   `"tiers_status"`.

   **If `high_52wk_exit.triggered` is `true`** — execute that partial
   sell below too (after any fired gain tiers this cycle). Log a
   `"stage": "take_profit", "high_52wk_exit": true, "triggered": true,
   "action": "sell_partial_position"` line with `"reference_price"`,
   `"threshold_price"`, `"proximity_pct"`, `"sell_fraction"`,
   `"quantity_before"`, `"quantity_sold"` straight from the
   `high_52wk_exit` object, plus the script's top-level `"gain_pct"`.

   **If nothing fired**, log one line with the script's `gain_pct`,
   `tiers_status`, and `high_52wk_exit`, `"triggered": false, "action":
   "hold_monitor"`.

4. **Skip conviction-trim entirely** — it isn't a price-reactive exit
   and depends on ranking inputs this cycle never gathers; it stays on
   `tasks/MOMENTUM_EXECUTION_TASK.md`'s own cadence.
5. **Skip the loss-limit check** — nothing in this cycle ever buys, so
   there's nothing for it to gate.

6. **Execute every triggered stop-loss/take-profit sell:**
   0. **Breakeven floor hygiene, first, before anything else in this
      item:** for every symbol about to be sold below, call
      `get_equity_orders(symbol)` and check for an open `stop_market`
      sell order (same non-terminal-state test as the reconciliation
      block above). If found and `breakeven_stop.enabled` is `true`,
      `cancel_equity_order` it before proceeding to 1. below for that
      symbol — never let a resting floor order and this cycle's own
      sell fight over the same shares. Log `{"stage": "breakeven_stop",
      "symbol": <symbol>, "action": "cancel_for_sell", "order_id":
      "<cancelled id>", "mode": "live", "cycle_type": "monitor_only"}`,
      or the same line with `"mode": "dry_run_flag_off"` and no actual
      call if `enabled` is `false`.
   1. **Always** call `review_equity_order` first — a preview, never
      places anything.
   2. If it surfaces a blocking alert, do not proceed to placement
      regardless of mode; log the alert verbatim and treat as rejected.
   3. Otherwise, branch on `config/strategies/momentum_trade_rules.json`'s `execution.mode` and the
      dry-run cycle count (Step 0's counting rule there, recomputed
      fresh here the same way — distinct dates with a momentum
      `cycle_summary` line, `mode: dry_run`):

      **Live-order gate — ALL must be true:**
      - `execution.mode == "live"`
      - dry-run cycle count `>= execution.dry_run_min_cycles_before_live`
      - `review_equity_order` for this order returned no blocking alert

      - **Gate open**: call `place_equity_order` with the reviewed
        parameters. Then confirm the real fill before logging: call
        `get_equity_orders` with this `order_id`; if `state` is
        terminal (`filled`, `partially_filled`, `cancelled`,
        `rejected`, `failed`, `voided`), use it; otherwise wait ~15
        seconds and check once more, never more than twice. Log
        `"stage": "order", "mode": "live", "placed": true, "order_id":
        "<id>", "order_state": "<confirmed state>", "fill_price":
        <average_price if filled/partially_filled, else null>,
        "fill_quantity": <cumulative_quantity if filled/partially_filled,
        else null>` in addition to the pre-trade `quote_bid`/`quantity`
        estimate already logged.
      - `execution.mode == "dry_run"`: log `"stage": "order", "mode":
        "dry_run", "would_execute": true"` and stop. **Never call
        `place_equity_order` here.**
      - `execution.mode == "live"` but cycle count still under
        threshold: log `"stage": "order", "mode":
        "live_blocked_insufficient_cycles", "would_execute": true,
        "placed": false"` with current vs. required count.

   Never invent/guess a field value — if a tool call fails, log the
   failure and skip that candidate.

   **Wash-sale flag on sells (informational only, never blocks a
   sell):** whenever the stop-loss check triggers or a take-profit tier
   fires, and that specific sale realizes a loss (a stop-loss sell is
   always a loss by definition), check `config/local/setup.json`'s
   `wash_sale_avoidance.linked_accounts` for a purchase of that symbol
   within `lookback_window_days` days before today. A qualifying
   purchase alone is not enough to flag — before adding it, call
   `get_equity_positions` for every account in `linked_accounts` and
   confirm at least one still holds a nonzero quantity of the symbol
   after this sale, sourced from a purchase inside the lookback window
   (a genuine surviving replacement lot, not the shares this sale just
   closed out) — a single purchase fully closed out by this same sale,
   with no other linked account holding or having separately purchased
   the symbol within the window, is an ordinary closed round-trip, not
   a wash sale. Only then add `"wash_sale_flag": true, "wash_sale_note":
   "possible wash sale -- <symbol> was bought in account <account_number>
   on <date>, within <lookback_window_days> days of this sale, and a
   replacement position remains held in account <holding_account_number>
   -- this loss may be disallowed (or, if <holding_account_number> is an
   IRA, permanently disallowed) for tax purposes"` to that sell's
   `order` log entry.

7. Log `stop_loss`/`take_profit`/`order` stages to `logs/jsonl/momentum/trade_log.jsonl` in
   the **exact same shape** used above — this is the same log, read by
   the same idempotency and reporting logic, so nothing here may
   diverge from that shape (Step 4 below covers the one additive
   field).

## Step 2 — Swing sleeve (`config/strategies/swing_trade_rules.json` / `logs/jsonl/swing/trade_log_swing.jsonl`)

**SPY rally trim check:** if `volatility_opportunism.spy_rally_trim.enabled`
is `true`, pull a fresh `get_equity_quotes` for `SPY` and compute
`(current_price - prior_close) / prior_close`. If `>=
spy_rally_trim.spy_move_threshold_pct` (1%), for every swing-owned
position with `gain_pct > 0` and own `entry_date` NOT today (same
reasoning and carve-out as `overnight_gap_trim`'s own same-day-entry
exclusion just below — see
`config/strategies/momentum_trade_rules.json`'s
`overnight_gap_trim.same_day_entry_carve_out_note`): skip if today's own
`logs/jsonl/swing/trade_log_swing.jsonl` already has a `"sell_reason":
"spy_rally_trim"` order for that symbol today; otherwise sell
`spy_rally_trim.trim_sell_fraction` (12.5%) of current quantity, same
`sell_reason`. Never touches stop_loss's own band, never fires on
`gain_pct <= 0`. Log `{"stage": "spy_rally_trim_check", "spy_move_pct":
..., "triggered": true|false, "cycle_type": "monitor_only"}` once per
cycle.

**Overnight gap trim check, next:** if
`volatility_opportunism.overnight_gap_trim.enabled` is `true`, for
every swing-owned position, compute `(current_price - prior_close) /
prior_close` **for that position's own symbol** (not SPY). If `>=
overnight_gap_trim.gap_threshold_pct` (12%) and `gain_pct > 0` and
this position's own `entry_date` is NOT today (a same-day entry's
"gap" vs. `prior_close` reflects the entry decision itself, not a
genuine overnight move against an already-held position; validated
against a real case where a same-day buy got immediately trimmed 70%
because it had already gapped double digits intraday before entry —
not the scenario this check exists to catch): skip
if today's own `logs/jsonl/swing/trade_log_swing.jsonl` already has a
`"sell_reason": "overnight_gap_trim"` order for that symbol today;
otherwise sell `overnight_gap_trim.trim_sell_fraction` (70%) of
current quantity, same `sell_reason`. Never touches stop_loss's own
band, never fires on `gain_pct <= 0`. Log `{"stage":
"overnight_gap_trim_check", "symbol": ..., "gap_pct": ...,
"triggered": true|false, "cycle_type": "monitor_only"}` once per
position per cycle.

**Off-cycle breakeven-floor fill check, decoupled from the once-per-day
gate below (see the rationale right after it), runs on EVERY Monitor
cycle this sleeve has, for every
swing-owned position, regardless of whether today's full
reconciliation below has already run:** for each position, call
`get_equity_orders(symbol=<symbol>)` and look for any order with
`type == "stop_market"`, `side == "sell"`, `state == "filled"` whose
`id` does NOT already appear as an `order_id` on a `"stage": "order"`
line anywhere in this sleeve's own trade log (any date) — a resting
floor order this pipeline placed on an earlier cycle that has since
filled for real but was never logged as an ordinary sell. If found,
backfill it immediately, before doing anything else with this
position this cycle: log an ordinary sell `{"stage": "order", "mode":
"live", "symbol": <symbol>, "action": "sell", "sell_reason":
"breakeven_stop", "order_type": "stop_market", "quantity": <order's
cumulative_quantity>, "order_id": <the order's id>, "order_state":
"filled", "fill_price": <order's average_price>, "fill_quantity":
<order's cumulative_quantity>, "realized_pnl_usd": round((fill_price -
average_cost) * cumulative_quantity, 2), "wash_sale_flag": false,
"cycle_type": "off_cycle_fill_backfill", "notes": "Backfilled -- this
floor order filled off-cycle at <order's last_transaction_at> and was
never logged until this cycle noticed it via get_equity_orders."}` —
distinct `cycle_type` so this is never mistaken for a normal
cycle-driven action. This only corrects the LOG; `get_equity_positions`'
own quantity already reflects the real fill regardless, so no live
exposure changes. **Keep this cycle's `get_equity_orders(symbol)`
response** — the once-per-day block below needs it too (for its own
existing-floor-order lookup) and must not call again for the same
symbol in the same cycle.

**Why decoupled from the once-per-day gate:**
the original once-per-day design (below) bounded detection to "at most
1 day late," accepted as a conservative tradeoff against extra
`get_equity_orders` calls every cycle. Validated against a real case
where a breakeven floor on a swing-owned position filled later the
same day it was placed by that sleeve's own first monitor cycle; the
day's later monitor cycles correctly skipped the once-per-day-gated
block per its own design, so this reconciliation step itself never
caught the fill same-day — it was only caught because
`tasks/MOMENTUM_EXECUTION_TASK.md`'s own, unrelated Step 4 ownership
check (momentum-only) happened to also validate quantities and
noticed the mismatch. A lucky, indirect catch, not a guaranteed one:
this sleeve has no equivalent ownership-reconstruction step of its
own, so the identical gap on a swing-owned position had no same-day
safety net at all until this fix. Running just
this fill-check every cycle (reusing the same `get_equity_orders` call
the once-per-day block already needs, so this adds no extra calls on
the day's first cycle, only on later cycles that previously skipped
the whole block) closes the gap to "within one Monitor cycle" (every
2-3 hours) for both sleeves, independent of whether some other step
happens to notice.

**Breakeven floor order reconciliation, next, only
on this sleeve's first Monitor cycle of the trading day:** check
`logs/jsonl/swing/trade_log_swing.jsonl` for a `"stage":
"cycle_summary", "cycle_type": "monitor_only"` line dated today — if
one already exists, skip this entire block for the rest of this cycle
(today's reconciliation already ran; the off-cycle fill check above
still ran regardless). Otherwise, for every swing-owned
position (see `config/strategies/swing_trade_rules.json`'s `breakeven_stop`
block for the full rationale — a broker-side floor underneath
`stop_loss.profit_trail_activation_pct`'s existing software-only
trailing logic):
- **`peak_gain_pct` (see below), not a point-in-time
  price check:** pull daily `high_price` bars via
  `get_equity_historicals` (interval=day, split-adjusted) from this
  holding period's `entry_date` through yesterday, plus today's own
  developing high via `5minute`-interval bars from market open through
  now (or from entry's own order timestamp instead of market open if
  `entry_date` is today) — the exact same procedure Step 1.2/2.2.3's
  stop-loss check already uses for `profit_trail_activation_pct`
  below; reuse that pull for this position this cycle instead of
  calling again if it already ran. `running_high = max(those daily
  highs, today's developing high, current_price)`. `peak_gain_pct =
  (running_high - average_cost) / average_cost`. Also keep
  `gain_pct = (current_price - average_cost) / average_cost` (the
  plain point-in-time figure) for the log line only.
  **Why this matters:** validated against a real backtest finding a
  position's actual peak gain was a short intraday spike that had
  already faded by the next morning's check — a point-in-time
  `gain_pct` comparison, checked
  once (or even three times) a day, missed it entirely, because the
  spike happened *between* checks. `peak_gain_pct` catches it the
  first time a new day's check runs after that spike's own day is
  complete, since the daily-highs pull (entry_date through
  *yesterday*) always includes that full prior day's settled high,
  regardless of what the instantaneous price is doing right now. This
  does mean the floor can go straight from "not yet placed" to
  "placed and immediately filled" in the same check, if `current_price`
  has already fallen back through `average_cost` by the time a stale
  peak is retroactively recognized — that's correct, intended
  behavior (same one-day-lag tradeoff `profit_trail_activation_pct`
  already accepts elsewhere), not a bug: better to exit near breakeven
  late than ride the position down to the ordinary wider stop_loss
  band with no protection in between.
- `whole_qty = floor(shares_available_for_sells)` from
  `get_equity_positions`.
- Find the existing floor order for this symbol, if any, from the
  **same `get_equity_orders(symbol)` response the off-cycle fill check
  above already pulled this cycle** (do not call again): any order
  with `type == "stop_market"`, `side == "sell"`, and a non-terminal
  `state` (not `filled`/`cancelled`/`rejected`/`failed`/`voided`) — by
  construction, any `filled` order here was already backfilled by the
  step above, so this lookup only ever sees genuinely-open orders or
  none.
- If `peak_gain_pct >= breakeven_stop.activation_pct` and `whole_qty >= 1`:
  target is `{quantity: whole_qty, stop_price: round(average_cost +
  breakeven_stop.price_buffer, 2)}` — the buffer (flat $0.05) prices
  the floor a few cents ABOVE cost rather than
  exactly at it, so a fill always books a tiny realized GAIN rather
  than a tiny realized loss, avoiding an immaterial wash-sale flag.
  - No existing floor order → action `place`.
  - Existing floor order whose `quantity` or `stop_price` differs from
    target (a top-up changed average cost, an earlier partial sell
    changed `whole_qty`, or an older order was placed before the
    price_buffer existed) → action `replace` (cancel the old one,
    place a new one).
  - Existing floor order already matches target → action `none` (do
    not touch the broker for no reason).
- Else (`peak_gain_pct` has never cleared the bar, or `whole_qty < 1`):
  if an existing floor order is found and `whole_qty < 1` now → action
  `cancel_undersized` (can no longer maintain a whole-share order; the
  fractional remainder falls back to the ordinary stop-loss check
  below only). Otherwise → action `none` — **never cancel a floor
  order just because current `gain_pct` dipped back down**; a resting
  breakeven order already placed is still valid protection regardless,
  and `peak_gain_pct` only grows over a holding period, never shrinks.
- For `place`/`replace`: if `replace`, call `cancel_equity_order` on
  the old `order_id` first. Then, if `breakeven_stop.enabled` is
  `true`: call `review_equity_order` (symbol, side=sell,
  type=stop_market, quantity=whole_qty, stop_price=target,
  time_in_force=breakeven_stop.time_in_force, market_hours=regular_hours)
  — if it surfaces a blocking alert, do not place, log verbatim, treat
  as rejected (note: `review_equity_order` does **not** reliably catch
  a fractional-quantity rejection — moot here since `whole_qty` is
  always a whole number by construction). Otherwise call
  `place_equity_order` with the same parameters plus a fresh `ref_id`.
  Log `{"stage": "breakeven_stop", "symbol": <symbol>, "gain_pct":
  ..., "peak_gain_pct": ..., "average_cost": ..., "whole_qty": ...,
  "action": "place"|"replace", "order_id": "<new id>", "stop_price":
  ..., "mode": "live", "cycle_type": "monitor_only"}`. If `enabled` is
  `false`, log the same line with `"mode": "dry_run_flag_off"` and
  skip both the cancel and the place call entirely.
  - **Market-order fallback on a marketable-stop rejection.** Call
    `get_equity_orders` with this `order_id` to confirm its state (same
    immediate-then-15s-wait-once pattern as Step 6's execution pass).
    If `state` is `rejected`, pull one fresh `get_equity_quotes` price
    and check whether it has fallen to or below `stop_price`: if so,
    the stop would have triggered the instant it rested, which is why
    the broker rejected it as already-marketable rather than queuing
    it — don't wait for next cycle to re-attempt the same stop_market
    order, since it will only be rejected again. Fall back immediately,
    same cycle: call `review_equity_order` (symbol, side=sell,
    type=market, quantity=whole_qty, market_hours=regular_hours); if it
    surfaces a blocking alert, do not place, log verbatim, stop (the
    ordinary stop_loss check remains the primary protection regardless).
    Otherwise call `place_equity_order` with those parameters and a
    fresh `ref_id`, confirm the fill the same way Step 6 does, and log
    `{"stage": "breakeven_stop", "symbol": <symbol>, "action":
    "market_fallback", "order_id": "<market order id>", "fill_price":
    <average_price if filled>, "fill_quantity": <cumulative_quantity if
    filled>, "mode": "live", "cycle_type": "monitor_only", "notes":
    "stop_market floor placement <order_id> rejected -- price <fresh
    quote> already through stop_price <target> -- sold at market
    instead"}`. If the fresh quote is still above `stop_price` (a
    rejection for some other reason), do not fall back — the existing
    `place_rejected` log line stands and the floor is retried next
    cycle as before.
- For `cancel_undersized`: same cancel-and-log pattern as above (no
  replacement placed), `"action": "cancel_undersized"`.
- For `none`: still log one line per position — `{"stage":
  "breakeven_stop", "symbol": <symbol>, "gain_pct": ..., "peak_gain_pct":
  ..., "whole_qty": ..., "existing_order_id": <id or null>, "action":
  "none", "enabled": <breakeven_stop.enabled>, "cycle_type":
  "monitor_only"}` — this is what makes the flag-off review period
  legible before anyone flips `breakeven_stop.enabled` to `true`.

1. **Ownership split.** For each symbol with a nonzero quantity in
   Step 0.5's `get_equity_positions` pull, check whether
   `logs/jsonl/swing/trade_log_swing.jsonl`'s most recent `order` entry for that symbol
   (Step 0.6's targeted grep) is a `buy` not yet fully closed by a later
   swing `sell` (stop_loss/take_profit/time_exit) in the same log. If
   so, it's swing-owned — carry forward its `entry_date` (that `buy`
   order's `date`) and `entry_price` for Steps 2.2–2.3. A symbol with
   **no** matching swing `order` history at all is **not** swing-owned
   even if held — it belongs to the momentum sleeve (or was bought
   manually) and must never be touched by this cycle. (This cycle only
   ever runs the live-mode reconstruction — it never reads or writes
   `operations/tests/dry_run_positions.json`, since a monitor tick only ever checks real
   `get_equity_positions` state, on any sleeve.)

2. For each swing-owned position:
   1. Pull a fresh `get_equity_quotes` price (already have it from Step
      0.5/1.2 if the symbol overlaps; otherwise pull fresh here).
   2. Pull `get_equity_historicals` (`interval=day`, split-adjusted)
      from `entry_date` through today; the bar count is
      `trading_days_held`.
   3. **Stop-loss** (checked first). **`volatility_scaled` mode**,
      matching momentum exactly (see
      `config/strategies/swing_trade_rules.json` `stop_loss.mode_change_note`). Check
      `logs/jsonl/swing/trade_log_swing.jsonl` (targeted grep) for whether any `"stage":
      "take_profit"` tier has fired for this symbol since this holding
      period began.
      - **If one has**, pull daily `high_price` bars via
        `get_equity_historicals` (interval=day, split-adjusted) from
        `entry_date` through yesterday, and pass
        `--take-profit-tier-fired --daily-highs <comma-separated highs>
        --trailing-high-since <entry_date>`.
      - **Else, if `config/strategies/swing_trade_rules.json`'s
        `stop_loss.profit_trail_activation_pct` is set**, pull the same
        daily `high_price` bars anyway and pass
        `--profit-trail-activation-pct <that value>
        --profit-trail-min-stop-pct <stop_loss.profit_trail_min_stop_pct>
        --profit-trail-max-stop-pct <stop_loss.profit_trail_max_stop_pct>
        --daily-highs <comma-separated highs> --trailing-high-since
        <entry_date>`.
      - **Whenever either daily-highs pull above ran** (tier fired, or
        profit-trail enabled), **also fold in today's own developing
        high** — the settled-bars pull above only
        covers full trading days through *yesterday*, so a position
        making a fresh intraday high *today* and fading the same day
        has its stop computed against a reference silently missing
        that peak for the rest of the day (validated against a real
        case — see `tasks/SWING_TASK.md`
        Step 1's own copy of this note, kept byte-for-byte equivalent
        per this file's own header rule). Pull today's own `5minute`-
        interval bars from market open through now — **unless this
        holding period's own entry (`entry_date`) is today, in which
        case start the pull at that entry's own order timestamp instead
        of market open, never earlier (see `tasks/MOMENTUM_EXECUTION_TASK.md`'s own copy
        of this note for the real case that motivated it — a position
        bought intraday must never be
        stopped out against a peak that happened before it existed)**
        — and take the max `high_price` across whichever window
        applies; append this one value to the same `--daily-highs`
        list passed to the script below.
      - **If neither applies and the position is not currently showing a
        gain on average cost**, pull the last
        `stop_loss.volatility_lookback_trading_days` trading days of
        daily closes via `get_equity_historicals` (interval=day,
        split-adjusted; ~30 calendar days back, drop `interpolated: true`
        bars) for `--daily-closes` — skip this pull on a gain. Run
      `python3 scripts/python/stop_loss.py --average-cost <entry_price> --current-price <fresh quote> --mode volatility_scaled --volatility-multiplier <stop_loss.volatility_stdev_multiplier> --min-stop-pct <stop_loss.min_stop_pct> --max-stop-pct <stop_loss.max_stop_pct> --fallback-stop-pct <stop_loss.fallback_stop_pct> --min-bars 10 [--daily-closes <comma-separated closes>] [--take-profit-tier-fired --daily-highs <highs> --trailing-high-since <entry_date> --post-tier-min-stop-pct <post_tier_min_stop_pct> --post-tier-max-stop-pct <post_tier_max_stop_pct>] [--profit-trail-activation-pct <profit_trail_activation_pct> --profit-trail-min-stop-pct <profit_trail_min_stop_pct> --profit-trail-max-stop-pct <profit_trail_max_stop_pct> --daily-highs <highs> --trailing-high-since <entry_date>]`.
      If `triggered` is true, queue a full-position sell below with
      `sell_reason: stop_loss`. Log `"stage": "stop_loss"` with the
      script's fields (`stop_reference_basis`, `stop_reference_price`,
      `stop_pct_clamp`, `stdev_20d` when computed, `profit_trail_activated`
      when the profit-trail flags were passed, `trailing_high_since`
      when trailing, `fallback_reason` when present). Skip Steps
      2.2.4–2.2.5 for this position this cycle.
   4. **Time exit** (checked second, only if the stop didn't fire): run
      `python3 scripts/python/time_exit.py --entry-date <entry_date> --today <today> --trading-days-held <count from above> --max-holding-trading-days <time_exit.max_holding_trading_days> --max-holding-calendar-days <time_exit.max_holding_calendar_days>`.
      If `triggered` is true, queue a full-position sell below with
      `sell_reason: time_exit`. Log `"stage": "time_exit"` with the
      script's fields. Skip Step 2.2.5 for this position this cycle.
   5. **Take-profit** (checked third, only if neither above fired) —
      **structurally matches momentum's own mechanism** (conviction-graded
      sell fractions plus a 52-week-high exit) **but with its own, lower
      gain tiers** — see `config/strategies/swing_trade_rules.json`'s
      `take_profit.tiers` for the current values, set below momentum's
      own deliberately, since this sleeve's much shorter holding window
      means banking gains and freeing a slot sooner matters more than
      waiting for a bigger move. No tier
      fraction reaches 1.0 under this ladder, so a take-profit tier
      alone never fully closes a holding period (same as momentum) —
      only `stop_loss`/`time_exit` (and rarely `high_52wk_exit`, whose
      own `sell_fraction` is 0.5) end one.

      **Determine this position's conviction** (this sleeve has no
      Momentum Scan thesis, so it's bridged from signal strength — see
      `config/strategies/swing_trade_rules.json` `take_profit.conviction_from_margin_ratio`):
      find this symbol's `"stage": "conviction_filter"` entry in
      `logs/jsonl/swing/trade_log_swing.jsonl` dated at this holding period's own
      `entry_date` and read its `best_margin_ratio`. Bucket it:
      `>= high_min_ratio` → `"high"`, `>= medium_min_ratio` → `"medium"`,
      else → `"low"`. **If not found**, use `"low"` (most conservative)
      and note `"conviction_lookup_failed": true`.

      Check `logs/jsonl/swing/trade_log_swing.jsonl` (targeted grep) for `"stage":
      "take_profit"` entries for this symbol at each tier's exact
      `gain_pct`, logged since this holding period began — collect the
      `gain_pct` values already fired. Separately, note whether a
      `"stage": "take_profit", "high_52wk_exit": true` line exists since
      the position last reached zero.

      **Build the `--tiers` string** from `take_profit.tiers`, pairing
      each `gain_pct` with `sell_fraction_by_conviction[<conviction
      above>]`.

      **52-week-high exit inputs** (only when
      `take_profit.high_52wk_exit.enabled` is `true`). Pull ~370
      calendar days of daily `high_price` bars via
      `get_equity_historicals` (`interval=day`, split-adjusted, drop
      `interpolated: true` bars), take the max as `trailing_252d_high`;
      cross-check against `get_equity_fundamentals` `high_52_weeks` and
      use the **lower** of the two if they diverge by more than 5%.
      Pass `--high-52wk-trigger <that value> --high-52wk-proximity-pct
      <take_profit.high_52wk_exit.proximity_pct> --high-52wk-sell-fraction
      <take_profit.high_52wk_exit.sell_fraction>`, plus
      `--high-52wk-already-fired` if the line noted above exists.

      Run
      `python3 scripts/python/take_profit.py --average-cost <entry_price> --current-price <fresh quote> --quantity <quantity> --tiers <built per conviction, above> [--already-fired <comma-separated gain_pct values already fired this holding period>] [--high-52wk-trigger <px> --high-52wk-proximity-pct <pct> --high-52wk-sell-fraction <frac> [--high-52wk-already-fired]]`
      and use its JSON output (`gain_pct`, `tiers_status`,
      `fired_this_cycle`, `high_52wk_exit`, `triggered`, `action`)
      directly.

      **If `fired_this_cycle` is non-empty** — queue one sell per entry
      below (already in ascending `tier_gain_pct` order), `sell_reason:
      take_profit`, selling exactly that entry's `quantity_sold`. Log
      one `"stage": "take_profit", "triggered": true, "action":
      "sell_partial_position"` line per entry with `"tier_gain_pct"`,
      `"sell_fraction"`, `"quantity_before"`, `"quantity_sold"` straight
      from it, plus the script's top-level `"gain_pct"` and
      `"tiers_status"` — the position stays swing-owned with its
      quantity reduced.
      **If `high_52wk_exit.triggered` is `true`** — execute that partial
      sell below too (after any fired gain tiers this cycle). Log a
      `"stage": "take_profit", "high_52wk_exit": true, "triggered": true,
      "action": "sell_partial_position"` line with `"reference_price"`,
      `"threshold_price"`, `"proximity_pct"`, `"sell_fraction"`,
      `"quantity_before"`, `"quantity_sold"` straight from the
      `high_52wk_exit` object, plus the script's top-level `"gain_pct"`.
      **If nothing fired**, log one line with the script's `gain_pct`,
      `tiers_status`, and `high_52wk_exit`, `"triggered": false,
      "action": "hold_monitor"`.

3. **Skip Step 2 (signal scan) and Steps 3/3a (sizing, rotation)
   entirely** — this cycle never opens or tops up a position on either
   side.

4. **Breakeven floor hygiene, first, before any sell below:** for every
   symbol about to be sold this cycle (stop-loss, time-exit, or
   take-profit), call `get_equity_orders(symbol)` and check for an open
   `stop_market` sell order (same non-terminal-state test as the
   reconciliation block above). If found and `breakeven_stop.enabled`
   is `true`, `cancel_equity_order` it before executing that symbol's
   sell below — never let a resting floor order and this cycle's own
   sell fight over the same shares. Log `{"stage": "breakeven_stop",
   "symbol": <symbol>, "action": "cancel_for_sell", "order_id":
   "<cancelled id>", "mode": "live", "cycle_type": "monitor_only"}`, or
   the same line with `"mode": "dry_run_flag_off"` and no actual call
   if `enabled` is `false`.

5. **Execute every triggered sell** (stop-loss, time-exit, take-profit),
   in that priority order: call `review_equity_order` first; if it
   surfaces a blocking alert, do not proceed regardless of mode, log
   verbatim, treat as rejected. Otherwise follow the identical
   gate-open / `dry_run` / `live_blocked_insufficient_cycles` branching
   and fill-confirmation procedure as Step 1.6 above, using
   `config/strategies/swing_trade_rules.json`'s own **live-order gate — ALL must be true
   (independent of the momentum sleeve's own gate)**:
   - `config/strategies/swing_trade_rules.json` `execution.mode == "live"`
   - Step 0.5's dry-run cycle count `>= execution.dry_run_min_cycles_before_live`
   - `starting_capital_usd_confirmed_by_deposit == true`
   - `review_equity_order` for this order returned no blocking alert

   Never call `place_equity_order` for a buy from this cycle (it never
   queues one). Never change `execution.mode` yourself.

   **Wash-sale flag on sells (informational only, never blocks a
   sell):** whenever a stop-loss, time-exit, or take-profit sell
   realizes a loss (compare `fill_price` to `entry_price`), check
   `wash_sale_avoidance.linked_accounts` for a purchase of that symbol
   within `lookback_window_days` days before today. Before flagging,
   call `get_equity_positions` for every account in `linked_accounts`
   and confirm at least one still holds a nonzero quantity of the
   symbol after this sale, sourced from a purchase inside the lookback
   window — real shares only, never `operations/tests/dry_run_positions.json`. Only then
   add the same `"wash_sale_flag"`/`"wash_sale_note"` shape as Step 1.6
   above to that sell's `order` log entry.

6. **If `execution.mode` is `dry_run`, update `operations/tests/dry_run_positions.json`**
   right after logging each dry-run `order` line this cycle produces:
   - **A dry-run stop-loss or time-exit sell** — always a full-position
     exit — remove that symbol's entry from `positions` entirely.
   - **A dry-run take-profit sell** — partial unless it's the tier
     whose `sell_fraction` is `1.0`: reduce that symbol's `quantity` in
     `positions` by the fired tier's `quantity_sold`, leaving
     `entry_price`/`entry_date` unchanged; if a cycle's
     `fired_this_cycle` includes the final, fully-emptying tier, remove
     the entry entirely instead.
   - Rewrite the whole file each time (not append) — it must always
     reflect the exact current simulated book.
   - Never read or write this file once `execution.mode` is `"live"`.

## Step 3 — Freestyle sleeve — RETIRED

**This step no longer runs.** A standalone freestyle paper-trading
sleeve (with its own stop/expiry tracking, formerly mirrored here)
has been retired; `operations/pending/freestyle_positions.json` holds
zero positions and nothing writes to it anymore. The freestyle
digest's actual value (`operations/freestyle_ideas/*.md`) now
flows into `tasks/MOMENTUM_SCAN_TASK.md` Step 1 as an extra momentum candidate
source instead, so this task's scope is back down to two sleeves
(momentum, swing) — skip straight from Step 2 to Step 4, and only
ever log two `cycle_summary` lines per run now, not three.

## Step 4 — Logging

- **Order lines and `sells_today.json` are written immediately, not
  here** (validated against a real incident: a cycle placed a live
  full-position sell in Step 2, then hit its
  own `--max-budget-usd` cap before ever reaching this step — the
  order existed on the broker with zero log record of it, undiscovered
  until the operator manually cross-checked broker state against the
  logs). Whenever Step 1 or Step 2 above calls `place_equity_order`
  and gets a response — placed or not, filled or not — append that
  one `"stage": "order"` line to the relevant sleeve's log file in its
  own small Edit/Write call **right then**, before moving on to the
  next position. If that order's `order_state` ends up `filled` and
  it's a sell, also update `operations/pending/sells_today.json`
  **right then** too (same reasoning — that file gates the other
  sleeve's same-day buy lock; a crash before it's updated risks a real
  cross-sleeve duplicate-exposure buy, not just a missing audit line).
  This is the one exception to the batched, end-of-cycle write below —
  deliberately narrow: order placements are rare (typically 0-3 per
  cycle, never once per symbol), so writing each one immediately costs
  at most a few extra small Edit calls, nowhere near the token-cost
  problem the batching below exists to avoid for the much
  higher-volume check lines.
- Append every other stage exactly as the full cycles would, to the
  **same** log files — this is not a separate audit trail, it is the
  same one (per sleeve), just ticking more often.
- **`"stage": "breakeven_stop"`** — the first-cycle-
  of-the-day reconciliation in Step 1/Step 2 logs one line per
  momentum-/swing-owned position (`action`: `place`/`replace`/
  `cancel_undersized`/`none`), and the hygiene check inside each step's
  own sell-execution item logs one line per symbol actually cancelled
  for (`action`: `cancel_for_sell`) — see `config/strategies/momentum_trade_rules.json`'s
  `breakeven_stop` block for the full mechanics. This is the gate the
  first-cycle check itself reads (via that day's own `cycle_summary,
  "cycle_type": "monitor_only"` line below), so it must never be
  skipped or batched.
- **`operations/pending/sells_today.json`** (see
  `config/strategies/momentum_trade_rules.json`'s `cross_sleeve_same_day_sell_lock`
  note, and `tasks/MOMENTUM_EXECUTION_TASK.md` Step 9 / `tasks/SWING_TASK.md`
  Step 5's own copies of this same instruction, kept byte-for-byte
  equivalent per this file's own correctness rule above). For every
  `stop_loss`/`time_exit`/`take_profit` sell that actually filled this
  cycle (an `"order"` line with `"action": "sell"` and `"order_state":
  "filled"`) on either sleeve, append one entry to this file's
  `"sells"` array: `{"symbol": "<symbol>", "sleeve": "momentum|swing",
  "reason": "<stop_loss|time_exit|take_profit>", "time": "<that order
  line's timestamp>"}`. If the file doesn't exist yet, or its own
  `"date"` field isn't today's date, start fresh instead of appending
  — `{"date": "<today>", "sells": [...]}`. Full-rewrite the whole file
  either way; skip entirely on a cycle with zero filled sells across
  both sleeves. This is the ledger momentum's/swing's own buy-gate
  cross-sleeve check reads — since Monitor often fires first and fires
  most often, it's frequently the one actually writing to it.
- Add `"cycle_type": "monitor_only"` to this cycle's `cycle_summary`
  line(s) only — a harmless additive field; every full-cycle idempotency
  check and report keys off `stage`/`date`/`mode`, never this field, so
  it changes nothing for them. Lets a human skimming the log tell a
  monitor tick apart from a full scan-and-enter cycle.
- Always append exactly one `cycle_summary` line **per sleeve** per run
  (two total, even on a quiet tick), same shape as
  `tasks/MOMENTUM_EXECUTION_TASK.md`/`tasks/SWING_TASK.md`'s own, plus `cycle_type`.
- Regenerate `logs/md/momentum/trade_log_recent.md` / `logs/md/swing/trade_log_swing_recent.md` the
  same way the full cycles do, so the human-readable recap always
  reflects the latest state regardless of which cycle type produced it.
- **Logging policy.** Write every check/signal line and the final
  `cycle_summary` to disk at the end of every cycle, including a quiet
  tick where every check came back `hold_monitor` (or the equivalent)
  across both sleeves — never leave a cycle's lines unwritten. (Order
  lines and `sells_today.json` are the one exception — see above,
  already on disk by the time this step runs.) `logs/` is gitignored —
  this repo is meant to be shared across more than one person's own
  account/deployment, so per-account trade logs stay local-only on
  each machine — never `git add`, commit, or push any of it; writing
  the files locally is the complete end of this step.

## Hard rules

- Sell-side only, always — never opens, tops up, or rotates a position
  on either sleeve, under any condition.
- Never changes `execution.mode`, `starting_capital_usd_confirmed_by_deposit`,
  `dry_run_trial_end_date`, `operations/tests/dry_run_positions.json`'s meaning, or any
  other value in `config/strategies/momentum_trade_rules.json`/`config/strategies/swing_trade_rules.json`.
- Each sleeve uses its **own** live-order gate and **own** log file —
  never cross-wires momentum/swing state, per `cross_sleeve_guard`'s own
  boundary.
- Same fail-safe rule as the other two task files: if required data
  can't be retrieved, or a script fails to run, treat the affected
  position as halted/needs-manual-check and log exactly what failed —
  never guess, never fall back to manual computation.
- Never call `place_equity_order` unless the relevant sleeve's own
  live-order gate is open at that moment.
