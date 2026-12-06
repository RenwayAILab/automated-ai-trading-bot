# Momentum Execution — Re-verify, Risk Enforcement, Order Review/Execution, and Logging (Automated Intraday Task)


Automated second half of this pipeline (see `README.md`), run as a
cloud routine twice a day during the trading day, weekdays: 7:00am and
12:00pm PT. Performs **Steps 4–9**, consuming candidates from Momentum Scan's
`operations/pending/pending_proposals.jsonl`.

Authorized to place real live orders under a narrow condition (see Step
6's "Live-order gate" — Step 8 reuses the identical gate for buys).
**That authorization must be given explicitly, in advance, by whoever
operates this pipeline — after being warned that an unattended
scheduled task has no human confirmation at the moment of execution.**
Do not add, remove, or loosen any gate condition on your own judgment.

**Token/tool-call efficiency** -- a run was observed
taking 124 turns/~19 minutes, with clear one-call-per-candidate overhead
that Step 5/7's own logic does not require:
- `get_equity_quotes`, `get_equity_historicals`, and
  `get_equity_fundamentals` all accept up to 10 symbols per call —
  batch every candidate list this file pulls one of these for (held
  positions in Step 5, Step 7's per-candidate daily-closes pull for
  `entry_gate.py`) into calls of up to 10 symbols each, instead of one
  call per symbol.
- Step 7's wash-sale inputs: `get_pnl_trade_history` returns every
  symbol's trades when `symbol` is omitted — call it **once per linked
  account** (a `span` covering `wash_sale_avoidance.lookback_window_days`)
  and check every candidate against that one result set locally, instead
  of once per candidate per account.
- `scripts/python/stop_loss.py`/`take_profit.py`/`conviction_trim.py`/
  `entry_gate.py`/`rank_candidates.py`/`position_sizing.py` are all
  fully specified below by their exact CLI flags and output fields —
  call them directly; there's no need to `Read` their source first to
  figure out how to invoke them.
- `logs/jsonl/momentum/trade_log.jsonl` is large and grows daily (bounded going forward by
  `scripts/python/archive_trade_log.py`'s weekly LaunchAgent, but still
  substantial) — when a step needs a symbol's recent history
  (idempotency, fired-tier lookup, sell-reentry-lock), use a targeted
  shell search (`grep '"symbol": "<SYM>"' logs/jsonl/momentum/trade_log.jsonl | tail -N`, or
  similar) via Bash instead of the Read tool on the whole file.
- Write `logs/jsonl/momentum/trade_log.jsonl`'s append and `logs/md/momentum/trade_log_recent.md` with **one**
  Write/Edit call per file covering everything this cycle has to say,
  not one call per log line or section.
- **Use `--batch` mode** for `scripts/python/stop_loss.py`
  and `scripts/python/take_profit.py` instead of one Bash call per position per
  script — measured: a run still took 124 turns/~19 minutes even after
  the API-call batching above, because Step 5's per-position stop-loss/
  take-profit checks were still one Bash call each, and turn count
  drives cost roughly quadratically (every extra turn resends the
  accumulated conversation). Both scripts now accept `--batch`, reading
  a JSON array of per-position objects from stdin and returning a JSON
  array of results tagged with `"symbol"` — global policy flags stay on
  the CLI, overridable per-position when needed. See each script's own
  docstring/`--help` for the exact JSON shape. Gather every held (and
  held_external) position's inputs first, then make ONE `--batch` call
  per script covering every symbol, instead of looping per symbol.
  Verified byte-identical to the single-CLI mode when added.
- None of the above changes what gets checked, gated, sized, triggered,
  or logged — only how many tool calls and how much file content it
  takes to get there.

## Step 0 — Load state (do this first, every run)

1. Read `config/strategies/momentum_trade_rules.json` **fresh** — never cache across runs.
1a. Read `operations/blacklist/symbol_blacklist.json` **fresh** — its
    `symbols[].symbol` values feed `entry_gate.py`'s
    `--blacklist-symbols` below. If missing/empty, pass an empty
    `--blacklist-symbols ""` (no candidate excluded on this basis).
1b. Read `config/local/setup.json` **fresh** too (gitignored, per-deployment) — use its
    `account_number`, not a hardcoded value.
2. Determine today's day of week mechanically (e.g.
   `TZ='America/Chicago' date +'%A'`) — don't infer it from the date
   string. Needed for Step 7's weekend-gap check.
3. Read `operations/pending/pending_proposals.jsonl` (overwritten each Momentum Scan run, holds only
   the latest run — use its `"stage": "thesis"` entries directly as
   today's candidates). If missing or empty, log a `cycle_summary` noting
   nothing to process and stop — don't error.
4. Read `logs/jsonl/momentum/trade_log.jsonl` (if present):

   - **Idempotency — key off the proposal's own `date`, not today's, and
     distinguish a terminal decision from a still-pending one.**
     `stop_loss`/`take_profit`/`conviction_trim`/`loss_limit_check` are
     fully exempt from all of this — always run fresh, every cycle,
     regardless of `proposal_date` (they're position- or account-level
     checks, not buy-decision checks). For every other candidate, scan
     `logs/jsonl/momentum/trade_log.jsonl` for the most recent entry matching this symbol's
     `proposal_date` and classify it:

     **Terminal — skip this candidate for the rest of today, no matter
     how many more cycles run before midnight:**
     - Any `order` entry with `mode: "dry_run"` and `would_execute: true`
       (a dry-run buy decision was already made this `proposal_date` —
       re-deciding later the same day would double-count it).
     - Any `order` entry with `mode: "live"` and `placed: true` (a real
       order was placed — never re-attempt the same `proposal_date`).
     - Any `order` entry with `mode: "live_blocked_insufficient_cycles"`
       (would have bought; only the cycle-count gate stopped it — a
       settled decision for the day, not a transient failure to retry).
     - A `risk_check` entry whose `reason` is a weekend-gap or
       non-trivial-gap **thesis invalidation**
       (`"reason": "weekend news invalidated thesis: ..."`) — a broken
       thesis doesn't un-break itself later the same day.

     **Retry-eligible — re-evaluate this candidate fresh on the next
     cycle rather than skipping it:**
     - A `risk_check` entry rejecting on `entry_price_gap`,
       `entry_extension`, `pullback_entry_gate`, `wash_sale_avoidance`,
       or `sell_reentry_lock` — all price/timing-dependent. This is the
       whole point of an intraday cadence: catch the case where price
       moves into range a few hours after the first rejection.
     - A `risk_check` entry rejecting on `blacklist` — not
       price/timing-dependent, but the operator can edit
       `operations/blacklist/symbol_blacklist.json` mid-day, so re-read
       it fresh (Step 0.1a) and re-check every cycle rather than
       treating a prior block as permanent for the day.
     - A `risk_check` entry rejecting on a `position_sizing.py`
       slot-cap (`"concurrent_positions_after (...) exceeds
       max_concurrent_positions"`) or cash-buffer reason — a slot or
       cash headroom can open up later the same day (e.g. a stop-loss
       sold something at an earlier cycle).
     - A `risk_check`/`order` entry logging `entry_gate.py`,
       `position_sizing.py`, or `rank_candidates.py` failing to run, or
       `review_equity_order` failing (e.g. an auth/permissions error,
       or `EQUITY_NOT_ENOUGH_BP_DOLLAR_BASED` on an unfunded account) —
       these are infrastructure failures, not decisions. Keep retrying
       every cycle until the underlying issue is fixed or the trading
       day ends.

     **Net effect, unchanged from before:** a stale, un-refreshed
     proposal (Momentum Scan failed to run) still can't be silently re-bought
     day after day — once *any* terminal entry exists for a
     `proposal_date`, it stays skipped regardless of how many cycles or
     days pass, until Momentum Scan produces a genuinely new `proposal_date`.
     What's new is that a *same-day* retry-eligible rejection is no
     longer treated the same as a terminal one.

   - **Dry-run cycle count**: number of **distinct dates** with a
     `cycle_summary` entry where `mode: dry_run` — not raw entry count
     (multiple intraday reruns on the same date still count once). This
     represents validated *days*, not executions, and must be
     `>= execution.dry_run_min_cycles_before_live` before the
     live-order gate (Step 6 for sells, Step 8 for buys) can open.

## Step 4 — Classify candidates

Pull `get_equity_positions` — this snapshot, taken before any of this
cycle's sells execute, is also what Step 5's stop-loss/take-profit
checks use.

`direction: "avoid"` candidates aren't processed further (already
logged in Momentum Scan). `exit_existing` candidates (Momentum Scan's
recommendation to sell a currently-held position) go straight into
Step 6's sell-execution pass — selling is never gated. Split the
remaining `direction: "long"` candidates, using this snapshot, into:
- **new**: not a live open position — a genuine new entry, the only
  kind that consumes a slot.
- **held**: already a live open position — a potential top-up
  (Step 7). Top-ups never consume a slot and are always considered
  regardless of account fullness.

**This classification stays fixed for the rest of the cycle**, even
if a same-cycle sell later empties the position — otherwise a
symbol whose stop-loss fires this cycle would silently shift from
**held** to **new** by the time Step 7 runs, and Step 7's
same-cycle sell-then-buy guard (which operates on the **held**
group) would no longer find it there.

### Dry-run paper-book overlay (`execution.mode == "dry_run"` only)

**Added 2026-12-02 (Windows deployment).** In dry_run, nothing is really bought, so the real
snapshot never shows this sleeve's earlier paper buys. Without this overlay, every repeat
proposal of the same symbol is classified **new** and sized as a full fresh position every day,
so the paper book compounds far past what live trading would hold. Real example: WMT reached
$536, 27% of the account, in 3 days. With the overlay, dry_run sizes repeat proposals exactly as
live would, as **held** top-ups capped at the target size.

**Never applies when `execution.mode` is `"live"`.** Live mode never reads
`operations/dry_run/`. When it does apply:

1. Before classifying, run `python scripts/python/dry_run_ledger.py` (no broker calls), then
   read `operations/dry_run/positions.json` fresh. The **paper book** is its `open_positions`
   entries with `"sleeve": "momentum"`. Ignore every other sleeve's rows, so the sleeves stay
   decoupled. If the file is missing or unreadable, log a `risk_check` note saying so and
   continue with an empty paper book.
2. **Step 4 classification:** a `direction: "long"` candidate whose symbol is in the paper book
   is **held**, never **new**. It's momentum-owned by construction, so it skips the
   ownership check below and is never **held_external**. Add `"paper_held": true` to its
   `risk_check` lines.
3. **Step 7 capacity:** `concurrent_positions_start` = the real count computed there plus the
   number of paper-book symbols not already counted.
4. **Step 7 sizing inputs:**
   - `current_position_value` for a paper-held candidate = its paper `quantity` × the fresh
     `get_equity_quotes` price (the same price used for real held positions).
   - `--cash-start` = live `cash` − `paper_net_spent`, where `paper_net_spent` = the sum of
     `amount_usd` over momentum `buy` rows minus the sum over momentum `sell` rows in
     `operations/dry_run/ledger.jsonl`. Floor it at 0.
   - `--total-value` = live `total_value` − `paper_net_spent` + the summed paper
     `current_position_value` of every paper-book position.
   - Log `paper_net_spent`, the overlay's cash-start and the total-value figures on the cycle's
     sizing `risk_check` lines.

   `position_sizing.py` then does the rest unchanged: a paper-held symbol already at or above
   its target gets no top-up, and one below target gets only the headroom, subject to
   `min_top_up_usd`.
5. **Sell side is untouched.** Paper positions are never evaluated, sold, trimmed, or rotated
   out by this task: not in Step 5 (stop-loss, take-profit, conviction-trim), Step 6, Step 7a
   rotation-out, or `exit_existing`. `tasks/MOMENTUM_PAPER_EXITS_TASK.md` owns paper exits.
   Step 5's snapshot stays the real `get_equity_positions` only.
6. Idempotency, the dry-run cycle count, the live-order gate, and every other rule are
   unchanged.

### Ownership check — split **held** into **held** vs. **held_external**

**Validated against a real incident: this pipeline's own
`high_52wk_exit` fired and executed a real sell on a position
this pipeline never bought — it was a swing-sleeve position, sharing the
same live, un-tagged Robinhood account. `direction: "avoid"` only
blocks a symbol from *new*-entry/top-up consideration; nothing
previously stopped Step 5/6 from mechanically stop-lossing or
take-profiting *any* symbol merely because it happened to be sitting in
`get_equity_positions`, regardless of who actually bought it.**

This check is **entirely self-contained to this pipeline's own
`logs/jsonl/momentum/trade_log.jsonl`** — it must never read `config/strategies/swing_trade_rules.json`,
`logs/jsonl/swing/trade_log_swing.jsonl`, or `operations/tests/dry_run_positions.json`. The sleeves
stay fully decoupled; this is a self-check ("do *I* genuinely own real
shares of this?"), not a cross-sleeve ownership lookup.

For every symbol in the **held** bucket above, reconstruct this
pipeline's own currently-open quantity purely from its own
`logs/jsonl/momentum/trade_log.jsonl` order history: scan every `"stage": "order"` entry
for that symbol in chronological order, and running a total that starts
at 0 — add `fill_quantity` for each `action: "buy"` entry with `mode:
"live"` and `placed: true`; subtract `fill_quantity` for each `action:
"sell"` entry with `mode: "live"` and `placed: true` (stop_loss,
take_profit at any tier, conviction_trim, exit_existing, or rotation —
every real sell this pipeline has ever logged for the symbol). Ignore
`dry_run`/`would_execute` entries entirely for this specific check —
they never correspond to real shares, so they can't establish real
ownership. The **final running total after all entries** is this
pipeline's own believed real quantity right now.

- If that total is **effectively zero or negative** (`< 0.000001`, or
  no live buy entry for the symbol exists in `logs/jsonl/momentum/trade_log.jsonl` at
  all) — this pipeline holds **no verified real shares** of the
  symbol, regardless of what `get_equity_positions` shows (some other
  sleeve, or a manual purchase, accounts for the real quantity).
  Reclassify it as **held_external**, a third bucket alongside **new**
  and **held**.
- Otherwise it's genuinely **held** (momentum-owned) — proceed exactly
  as before.

**held_external** positions:
- Still get Step 5's stop-loss/take-profit computed and logged, same
  script calls, same log shape — for informational visibility only
  (matching this pipeline's existing convention for a manually-bought
  position with a thesis).
- **Never enter Step 6's sell-execution pass, under any circumstance,
  no matter what Step 5 computes.** If Step 5 would have triggered a
  sell, log the same stage line but with `"action":
  "sell_full_position_withheld_not_momentum_owned"` (or
  `"sell_partial_position_withheld_not_momentum_owned"` for a
  take-profit tier/52wk-exit) in place of the normal triggered action,
  plus `"notes": "this pipeline's own logs/jsonl/momentum/trade_log.jsonl shows no verified
  real shares of <symbol> currently owned by this pipeline (net
  live-buy quantity <= 0) -- withheld, no order will be placed
  regardless of this trigger. Likely owned by another sleeve or a
  manual purchase sharing this account."`
- Never considered for a Step 7 top-up (they never enter the **held**
  group Step 7 reads) and never a conviction-trim candidate.
- This formalizes and generalizes an earlier ad hoc `withheld_no_thesis`
  judgment call into an
  explicit, symbol-agnostic, thesis-agnostic rule: ownership is
  verified from this pipeline's own real buy/sell math, never inferred
  from whether Momentum Scan happens to have written a thesis for it
  that day (the real incident above had one — "avoid", low conviction —
  and that alone wasn't enough to stop it).

## Step 5 — Sell-side risk enforcement

**SPY rally trim check:** if `volatility_opportunism.spy_rally_trim.enabled`
is `true`, pull a fresh `get_equity_quotes` for `SPY` and compute
`(current_price - prior_close) / prior_close` (`prior_close` is the
paired `close.price` in that same response). If this is `>=
spy_rally_trim.spy_move_threshold_pct` (1%), then for every **held**
(momentum-owned, never held_external — swing owns that execution)
position with `gain_pct > 0` vs. its own average cost **and own
`entry_date` NOT today** (same reasoning and carve-out as
`overnight_gap_trim`'s own same-day-entry exclusion just below —
see `config/strategies/momentum_trade_rules.json`'s `overnight_gap_trim.same_day_entry_carve_out_note`:
a position bought today already had its entry price set under
whatever market conditions existed today, so an extra bonus trim for
"the market is up today" on top of that is punishing the entry
decision itself, not protecting a winner that's been running):
check today's own `logs/jsonl/momentum/trade_log.jsonl` for a prior `"stage":
"order"` entry for that symbol with `"sell_reason": "spy_rally_trim"`
dated today — if one already exists, skip (fires at most once per
symbol per day). Otherwise sell `spy_rally_trim.trim_sell_fraction`
(12.5%) of the position's current quantity via `place_equity_order`,
logged with `"sell_reason": "spy_rally_trim"`. This is independent of
and additive to the stop_loss/take_profit/time-exit checks below —
it never changes a position's own stop_loss band (see
`volatility_opportunism.spy_rally_trim`'s own note for why: tightening
a winner's stop on a broad-market rally day would cut off exactly the
kind of run this system's core risk principle -- let profits run, cut
losses short -- wants to let
continue). A position with `gain_pct <= 0` is never trimmed by this
check. Log `{"stage": "spy_rally_trim_check", "spy_move_pct": ...,
"triggered": true|false}` once per cycle regardless of outcome.

**Overnight gap trim check, next:** if
`volatility_opportunism.overnight_gap_trim.enabled` is `true`, then for
every held or held_external position, from this cycle's own fresh
`get_equity_quotes` pull, compute `(current_price - prior_close) /
prior_close` **for that position's own symbol** (not SPY — this is a
per-symbol gap check, unlike the SPY rally trim check above). If this
is `>= overnight_gap_trim.gap_threshold_pct` (12%) **and** the
position shows `gain_pct > 0` vs. its own average cost **and this
position's own `entry_date` is NOT today** (a
same-day entry's "gap" vs. `prior_close` reflects the entry decision
itself, not a genuine overnight move against an already-held
position; validated against a real case where a same-day buy got
immediately trimmed 70% because it had already gapped double digits
intraday before entry — not the scenario this check exists to catch): check today's
own `logs/jsonl/momentum/trade_log.jsonl` for a prior `"stage":
"order"` entry for that symbol with `"sell_reason":
"overnight_gap_trim"` dated today — if one already exists, skip (fires
at most once per symbol per day). Otherwise sell
`overnight_gap_trim.trim_sell_fraction` (70%) of the position's
current quantity via `place_equity_order`, logged with `"sell_reason":
"overnight_gap_trim"`. Independent of and additive to the
stop_loss/take_profit/time-exit checks below — it never changes a
position's own stop_loss band, same reasoning as the SPY rally trim
check above (the remaining 30% keeps its existing trail, so a genuine
multi-day runner isn't abandoned just because this fired once). A
position with `gain_pct <= 0` is never trimmed by this check. Log
`{"stage": "overnight_gap_trim_check", "symbol": ..., "gap_pct": ...,
"triggered": true|false}` once per position per cycle regardless of
outcome. Also runs on both held and held_external positions, same as
the SPY rally trim check immediately above it.

Runs on **both held and held_external** positions (Step 4's ownership
check) — the mechanical checks below don't distinguish between them,
but their *results* do: a held_external trigger is logged
informational-only and never reaches Step 6's execution pass (see the
ownership-check section above and Step 6's own rule below).

### Stop-loss check (always runs, independent of new candidates)

Gather inputs, then let the script decide — do not hand-compute the
reference price, drawdown, stdev, or clamp. For each open position
(the snapshot pulled in Step 4, held and held_external alike):
- Pull a fresh `get_equity_quotes` price.
- Check `logs/jsonl/momentum/trade_log.jsonl` for whether any `take_profit` gain tier **or**
  the `high_52wk_exit` has fired for this position's current holding
  period (same "since quantity last reached zero" scope as the
  take-profit check below). Either one flips the stop into its
  post-tier mode.
- **Pull daily `high_price` bars whenever a tier has fired, OR
  whenever `stop_loss.profit_trail_activation_pct` is set** (not just
  on a fired tier) — via `get_equity_historicals` (interval=day,
  split-adjusted) from the holding period's entry date (the buy that
  started it from zero) through yesterday, for `--daily-highs`. The
  profit-trail check needs this on *every* position to know whether
  the running high (including a prior day's intraday print this
  pipeline's own multi-hour cycle cadence never sampled directly) ever
  cleared the activation bar — it cannot be computed from this cycle's
  point-in-time quote alone.
  - If a tier has fired: pass `--take-profit-tier-fired` and
    `--post-tier-min-stop-pct`/`--post-tier-max-stop-pct` from
    `config/strategies/momentum_trade_rules.json` (as before — this always wins over the
    profit-trail below).
  - Else, if `stop_loss.profit_trail_activation_pct` is set: pass
    `--profit-trail-activation-pct <that value>
    --profit-trail-min-stop-pct <stop_loss.profit_trail_min_stop_pct>
    --profit-trail-max-stop-pct <stop_loss.profit_trail_max_stop_pct>`
    alongside the same `--daily-highs`. Omit all three
    `--profit-trail-*` flags if `profit_trail_activation_pct` is absent
    from `config/strategies/momentum_trade_rules.json` (treat it as disabled, same as today).
- **Whenever the daily-highs pull above ran** (tier fired, or
  `profit_trail_activation_pct` set), **also fold in today's own
  developing high** — the settled-bars pull above
  only covers full trading days through *yesterday*, so a position
  making a fresh intraday high *today* and fading the same day has its
  stop computed against a reference silently missing that peak for the
  rest of the day, regardless of how many cycles re-check it (see
  `tasks/SWING_TASK.md` Step 1's own copy of this note for the real
  incident that motivated it — same gap, same fix, this
  sleeve's own positions). Pull today's own `5minute`-interval bars
  from market open through now — **unless this holding period's own
  entry (the buy that started it from zero, `trailing_high_since`)
  happened today, in which case start the pull at that entry's own
  order timestamp instead of market open, never earlier (validated
  against a real case: a position was bought by momentum after the
  symbol had already spiked and faded earlier that same morning
  under a position the swing sleeve had independently opened and
  already stopped out of hours earlier — folding in the full
  market-open-to-now high wrongly credited this brand-new momentum
  position with a peak it was never exposed to, firing a profit-trail
  stop on a position that was in fact sitting at only a tiny loss. A
  print from before this entry existed was never something this
  position could give back, and must never count against its own
  stop)** — and take the max `high_price` across whichever window
  applies; append this one value to the same `--daily-highs` list
  passed to the script below — purely a better input, not a script
  change: `stop_loss.py` already computes the running high as
  `max(daily_highs + [current_price])`.
- **Whenever `--daily-highs` is passed below, also pass
  `--trading-days-held <count>`** (validated against a real incident,
  see `tasks/SWING_TASK.md`'s own copy of this note for the
  detail): `<count>` is the number of trading days
  from this holding period's entry date (inclusive) through today
  (inclusive) — equivalently, the number of settled `--daily-highs`
  bars just pulled through yesterday, plus one for today's folded-in
  intraday high. `stop_loss.py` now requires
  `len(daily_highs) == trading_days_held` and returns an error
  otherwise, treating a mismatched count as a failed data pull rather
  than trusting it — this closes the gap that let a phantom
  trailing-high value drive two real stop-loss sells on swing's side
  without the data ever being validated.
- If `config/strategies/momentum_trade_rules.json`'s `stop_loss.mode` is `"volatility_scaled"` and
  the position is not currently showing a gain on average cost, pull
  the last `stop_loss.volatility_lookback_trading_days` trading days
  of daily closes via `get_equity_historicals` (interval=day,
  split-adjusted; request ~30 calendar days back to cover
  weekends/holidays, drop any `interpolated: true` bars), oldest
  first through yesterday, for `--daily-closes`. Skip this pull on a
  gain — the script itself also skips the computation in that case,
  since a non-positive drawdown can never meet a positive `stop_pct`.

Run:
`python3 scripts/python/stop_loss.py --average-cost <avg cost> --current-price <fresh quote> --mode <stop_loss.mode> --hard-stop-pct <stop_loss.hard_stop_pct> --volatility-multiplier <stop_loss.volatility_stdev_multiplier> --min-stop-pct <stop_loss.min_stop_pct> --max-stop-pct <stop_loss.max_stop_pct> --post-tier-min-stop-pct <stop_loss.post_tier_min_stop_pct> --post-tier-max-stop-pct <stop_loss.post_tier_max_stop_pct> --fallback-stop-pct <stop_loss.fallback_stop_pct> --min-bars 10 [--daily-closes <comma-separated closes>] [--take-profit-tier-fired --daily-highs <comma-separated highs> --trailing-high-since <entry date> --trading-days-held <count>] [--profit-trail-activation-pct <stop_loss.profit_trail_activation_pct> --profit-trail-min-stop-pct <stop_loss.profit_trail_min_stop_pct> --profit-trail-max-stop-pct <stop_loss.profit_trail_max_stop_pct> --daily-highs <comma-separated highs> --trailing-high-since <entry date> --trading-days-held <count>]`
and use its JSON output directly (`stop_reference_basis`,
`stop_reference_price`, `drawdown_pct`, `stop_pct_used`, `stdev_20d`
when computed, `stop_pct_clamp` (`standard`, `profit_trail`, or
`post_tier`), `profit_trail_activated`, `fallback_reason` when the
fallback applied, `triggered`, `action`) rather than recomputing any of
it. When `--take-profit-tier-fired` is set, the script clamps `stop_pct`
to the tighter `[stop_loss.post_tier_min_stop_pct, stop_loss.post_tier_max_stop_pct]`
band and reports `"stop_pct_clamp": "post_tier"` — this is the
tightened trail that protects locked-in gains on the remaining shares.
**Before any tier has fired**, if the running high since entry (the
daily highs just pulled, plus this cycle's quote) shows a gain over
average cost of at least `profit_trail_activation_pct`, the script
instead reports `"stop_pct_clamp": "profit_trail"` and
`"profit_trail_activated": true`, switching the reference price to that
running high with the tighter `[profit_trail_min_stop_pct,
profit_trail_max_stop_pct]` band — this is what stops a position that
ran up and gave it back from being protected by nothing until it falls
all the way back to a loss against average cost (see `config/strategies/momentum_trade_rules.json`
`stop_loss.profit_trail_note`). This only changes what the stop
protects — it does not affect the take-profit gain calculation below,
which always measures gain from average cost regardless of
`stop_reference_basis`.

**If the script fails to run, or returns `{"error": ...}`** (this
includes a `daily_highs` count/sanity-check
failure, not just a crash) — do not guess a result: treat this
position as if a loss-limit breach applied this cycle (`entries_halted
= true` for new entries/top-ups, this position itself excluded from
any sell decision) and log `"stage": "stop_loss"` with
`"stop_pct_used": null, "triggered": false, "action":
"halt_entries_check_manually", "notes": "stop_loss.py failed to run —
verify this position's stop manually before next cycle"` (include the
script's own `error` text in `notes` when it returned one). Do not fall
back to manual computation.

**Whenever `--daily-highs` was passed this cycle** (the log previously
had no record of what was actually fed into the
script, which is why a phantom value once went undetected on swing's
side until someone manually cross-checked `get_equity_historicals` after
the fact), log the raw list and its count alongside the fields below,
e.g. `"daily_highs": [...], "daily_highs_count": N,
"trading_days_held": N` — regardless of whether the stop triggered —
so a future anomaly is visible in the log itself without needing to
re-derive it.

If `triggered` is true — immediate full-position sell, no thesis
review, never blocked by a loss-limit halt, executed in Step 6's
sell-execution pass. A good thesis never cancels a stop-loss — see
`config/strategies/momentum_trade_rules.json`'s note. Log `"stage": "stop_loss"` with:
- the script's `stop_pct_used`, `stop_reference_basis`,
  `stop_reference_price`, `stop_pct_clamp`
- `trailing_high_since`, when trailing
- `profit_trail_activated`, whenever `--profit-trail-activation-pct`
  was passed this cycle (`true` or `false`, even when the stop didn't
  trigger — this is the audit trail of how close a non-tiered position
  came to activating the tighter trail)
- the script's own `"notes": "gain, stop not computed"` as-is, when
  `stop_pct_used` is null
- `stdev_20d`/`fallback_reason`, when present

### Take-profit check (always runs, independent of new candidates, tiered partial sells)

Using the same pull as the stop-loss check (no need to
call again — average cost, quantity, and fresh price as they stood at
the start of this step, before any of this cycle's sells execute in
Step 6), check `logs/jsonl/momentum/trade_log.jsonl` for `"stage": "take_profit"` entries
for this symbol at each gain tier's exact `gain_pct`, logged since the
position's quantity last reached zero (a full exit) — collect the
`gain_pct` values already fired this holding period. Separately, note
whether a `"stage": "take_profit", "high_52wk_exit": true` line exists
for this symbol since the position last reached zero (the 52-week-high
exit fires at most once per holding period).

**Build the `--tiers` string per conviction.** For each entry in
`config/strategies/momentum_trade_rules.json` `take_profit.tiers`, pair its `gain_pct` with
`sell_fraction_by_conviction[<this cycle's Momentum Scan conviction for the
symbol, from the `thesis` entry>]` — e.g. a `low`-conviction position
gives `"0.15:0.50,0.30:0.34,0.50:0.25"`, a `high`-conviction one gives
`"0.15:0.25,0.30:0.25,0.50:0.25"`. The `gain_pct` thresholds never
change with conviction; only the fraction does, so a mid-holding
re-rating never disturbs already-fired tracking.

**52-week-high exit inputs (only when `take_profit.high_52wk_exit.enabled`
is `true`).** Pull ~370 calendar days of daily `high_price` bars via
`get_equity_historicals` (`interval=day`, split-adjusted, drop
`interpolated: true` bars), take the max as `trailing_252d_high`;
cross-check against this symbol's `get_equity_fundamentals`
`high_52_weeks` and use the **lower** of the two if they diverge by
more than 5% (guards against a bad tick or an unadjusted split in
either source). Pass `--high-52wk-trigger <that value>
--high-52wk-proximity-pct <take_profit.high_52wk_exit.proximity_pct>
--high-52wk-sell-fraction <take_profit.high_52wk_exit.sell_fraction>`,
plus `--high-52wk-already-fired` if the line noted above exists.

Run:
`python3 scripts/python/take_profit.py --average-cost <avg cost> --current-price <fresh quote> --quantity <quantity> --tiers <built per conviction, above> [--already-fired <comma-separated gain_pct values already fired this holding period>] [--high-52wk-trigger <px> --high-52wk-proximity-pct <pct> --high-52wk-sell-fraction <frac> [--high-52wk-already-fired]]`
and use its JSON output directly (`gain_pct`, `tiers_status`,
`fired_this_cycle`, `high_52wk_exit`, `triggered`, `action`) rather
than recomputing any of it — the script already handles the
ascending-order, cascading-quantity logic for **when a single cycle's
gain has jumped past more than one not-yet-fired tier at once**, and
evaluates the 52-week-high exit last, against the quantity left after
this cycle's gain tiers.

**If the script fails to run**, treat it like a stop-loss script
failure: `entries_halted = true` for new entries/top-ups this cycle,
exclude this position from any sell decision, and log `"stage":
"take_profit"` with `"triggered": false, "action":
"halt_entries_check_manually", "notes": "take_profit.py failed to run
— verify this position's tiers manually before next cycle"`. Do not
fall back to manual computation.

**If `fired_this_cycle` is non-empty** — each fired gain tier is executed
in Step 6's sell-execution pass, no thesis review, never blocked by a
loss-limit halt (it's an exit, not a new entry). Log one line per
entry in it (already in ascending order), `"stage": "take_profit",
"triggered": true, "action": "sell_partial_position"`, with:
- `"tier_gain_pct"`, `"sell_fraction"`, `"quantity_before"`,
  `"quantity_sold"` straight from that entry
- the script's top-level `"gain_pct"` and `"tiers_status"`

**If `high_52wk_exit.triggered` is `true`** — execute that partial sell
in Step 6's sell-execution pass too (after any fired gain tiers this
cycle, same as the script's cascade order), no thesis review, never
blocked by a loss-limit halt. Log a `"stage": "take_profit",
"high_52wk_exit": true, "triggered": true, "action":
"sell_partial_position"` line with `"reference_price"`,
`"threshold_price"`, `"proximity_pct"`, `"sell_fraction"`,
`"quantity_before"`, `"quantity_sold"` straight from the
`high_52wk_exit` object, plus the script's top-level `"gain_pct"`.

**If nothing fired** (`fired_this_cycle` empty and
`high_52wk_exit.triggered` false), log one line with the script's
`gain_pct`, `tiers_status`, and `high_52wk_exit` (for the audit trail
of how close it was), `"triggered": false, "action": "hold_monitor"`.

Once all three gain tiers have fired, the remaining quantity is held
long indefinitely — only the stop-loss check above and the (still
once-per-holding-period) 52-week-high exit still apply to it. Gain
tiers and the 52-week-high exit all become eligible again only after
the position is fully closed to zero shares and a new entry is later
opened (a genuinely new holding period, not a top-up).

### Conviction-trim check (held positions only, mechanical rebalance-down)

Skip entirely if `config/strategies/momentum_trade_rules.json`'s `conviction_trim.enabled` is `false`.
For every **held** position, using this cycle's fresh
`conviction` and `target_size` (from the same inputs gathered for Step
7's priority-order ranking — pull those first if not yet available),
look back through this symbol's `risk_check` entries in `logs/jsonl/momentum/trade_log.jsonl`,
most recent first, and count consecutive entries (not including this
cycle, and not crossing back over a prior full exit to zero) where
`conviction == "low"` and `current_position_value` exceeded `target_size`
by more than `conviction_trim.overweight_trigger_pct`.

Run:
`python3 scripts/python/conviction_trim.py --conviction <this cycle's conviction> --current-position-value <current_position_value> --target-size <target_size> --overweight-trigger-pct <conviction_trim.overweight_trigger_pct> --prior-consecutive-low-overweight-cycles <count from the lookback above> --min-low-conviction-cycles <conviction_trim.min_low_conviction_cycles>`
and use its JSON output directly (`overweight_pct`, `qualifies_this_cycle`,
`consecutive_cycles`, `triggered`, `trim_dollar_amount`, `action`) rather
than recomputing any of it.

**If the script fails to run**, treat it like a stop-loss/take-profit
script failure: `entries_halted = true` for new entries/top-ups this
cycle, exclude this position from any sell decision, and log `"stage":
"conviction_trim"` with `"triggered": false, "action":
"halt_entries_check_manually", "notes": "conviction_trim.py failed to
run — verify this position manually before next cycle"`.

**If `triggered` is true** — sell `trim_dollar_amount` worth of the
position (round to a quantity the broker accepts), down to
`target_size`, executed in Step 6's sell-execution pass, never blocked
by a loss-limit halt, same as stop-loss/take-profit. Log `"stage":
"conviction_trim"` with the script's `overweight_pct`,
`consecutive_cycles`, `trim_dollar_amount`, `"triggered": true,
"action": "sell_partial_position"`.

**If `triggered` is false**, log one line with the script's
`overweight_pct`, `qualifies_this_cycle`, `consecutive_cycles`,
`"action": "hold_monitor"`.

Applies only to **held** positions — never a **new**-group candidate,
which has no existing position to be overweight in.

## Step 6 — Sell-side execution

**Hard rule: never execute a sell for a held_external position (Step
4's ownership check), no matter what Step 5 computed.** A
held_external trigger gets logged with `sell_..._withheld_not_momentum_owned`
per that section and stops there — it never reaches
`review_equity_order` or `place_equity_order`. This is the fix for the
real incident referenced in Step 4's ownership check above; do not loosen it.

**Execute sells now — every stop-loss trigger, fired take-profit tier,
conviction-trim trigger, and Step 4's `exit_existing` candidates (on
genuinely **held**, momentum-owned positions only):** run
this procedure for each, before touching anything buy-side below — a
sell must actually clear before its freed cash/slot can be counted
toward a same-cycle buy, and before today's realized P&L (loss-limit
check, further down) can see it. (A Step 7a rotation sell, decided
later once this cycle's capacity is known, follows this exact same
procedure inline within that step — it isn't listed here because it
isn't decided yet at this point in the cycle.)

**Breakeven floor hygiene, before step 1 below, for
every sell in this procedure (including a Step 7a rotation sell):**
call `get_equity_orders(symbol)` and check for an open `stop_market`
sell order (`type == "stop_market"`, `side == "sell"`, `state` not in
`filled`/`cancelled`/`rejected`/`failed`/`voided`) — this sleeve's own
`tasks/MONITOR_TASK.md` Step 1 is the only place that ever places one (see
`config/strategies/momentum_trade_rules.json`'s `breakeven_stop` block), but it can be
resting on any momentum-owned symbol at any time. If found and
`breakeven_stop.enabled` is `true`, `cancel_equity_order` it before
proceeding to step 1 below for that symbol — never let a resting floor
order and this cycle's own sell fight over the same shares. Log
`{"stage": "breakeven_stop", "symbol": <symbol>, "action":
"cancel_for_sell", "order_id": "<cancelled id>", "mode": "live"}`, or
the same line with `"mode": "dry_run_flag_off"` and no actual call if
`enabled` is `false`.

1. **Always** call `review_equity_order` first — a preview, never places
   anything.
2. If it surfaces a blocking alert, do not proceed to placement
   regardless of mode; log the alert verbatim and treat as rejected.
3. Otherwise, branch on `execution.mode` (fresh from Step 0) and the
   dry-run cycle count:

   **Live-order gate — ALL must be true:**
   - `execution.mode == "live"`
   - dry-run cycle count `>= execution.dry_run_min_cycles_before_live`
   - `review_equity_order` for this order returned no blocking alert

   - **Gate open**: call `place_equity_order` with the reviewed
     parameters. Then confirm the real fill before logging — the
     `place_equity_order` response alone is not enough (it typically
     returns `order_state: "unconfirmed"`, not the actual outcome):
     1. Call `get_equity_orders` with this `order_id`.
     2. If `state` is terminal (`filled`, `partially_filled`,
        `cancelled`, `rejected`, `failed`, `voided`), use it.
     3. Otherwise wait ~15 seconds and check once more; use whatever
        `state` comes back, terminal or not — never poll more than
        twice or block the cycle waiting for a fill.
     Log `"stage": "order", "mode": "live", "placed": true, "order_id":
     "<id>", "order_state": "<confirmed state from get_equity_orders>",
     "fill_price": <average_price if filled/partially_filled, else
     null>, "fill_quantity": <cumulative_quantity if filled/partially_filled,
     else null>` in addition to the pre-trade `quote_bid`/`quantity`
     estimate already logged (not in place of it) — the log should show
     both the estimate and the confirmed real outcome.
   - `execution.mode == "dry_run"`: log
     `"stage": "order", "mode": "dry_run", "would_execute": true"` and stop.
     **Never call `place_equity_order` here.**
   - `execution.mode == "live"` but cycle count still under threshold: do
     **not** place. Log
     `"stage": "order", "mode": "live_blocked_insufficient_cycles", "would_execute": true, "placed": false"`
     with current vs. required count.

Never invent/guess a field value — if a tool call fails, log the
failure and skip that candidate. Every `order` entry must carry
`proposal_date` (Step 0's idempotency key).

**Wash-sale flag on sells (informational only, never blocks a sell):**
whenever the stop-loss check triggers, a take-profit tier fires, a
conviction-trim fires, an
`exit_existing` sell is processed, or a Step 7a rotation sell is
processed, and that specific sale realizes a
loss (a stop-loss sell is always a loss by definition; check
take-profit/`exit_existing`/rotation case by case against the fill — a
rotation sell can realize a small gain rather than a loss, since
`rotation.max_unrealized_gain_pct_for_rotation` allows rotating out a
holding that's merely flat, not only one at a loss), check the
same `wash_sale_avoidance.linked_accounts` for a purchase of that symbol
within `lookback_window_days` days before today.

A qualifying purchase alone is not enough to flag — the wash-sale rule
disallows the loss by rolling it into the cost basis of stock you still
hold, so if nothing of that symbol remains held anywhere after this
sale, there is no replacement position for a disallowed loss to attach
to and it is not a wash sale, whatever the calendar gap. Concretely: a
single purchase fully closed out by this same sale (that account's
position in the symbol is now zero, and no other linked account holds
or separately purchased the symbol within the window) is an ordinary
closed round-trip, not a wash sale — do not flag it. Before adding the
flag, call `get_equity_positions` for every account in
`wash_sale_avoidance.linked_accounts` and confirm at least one of them
still holds a nonzero quantity of the symbol after this sale, sourced
from a purchase inside the lookback window (i.e. a genuine surviving
replacement lot, not the shares this sale just closed out). Only then
add
`"wash_sale_flag": true, "wash_sale_note": "possible wash sale -- <symbol> was bought in account <account_number> on <date>, within <lookback_window_days> days of this sale, and a replacement position remains held in account <holding_account_number> -- this loss may be disallowed (or, if <holding_account_number> is an IRA, permanently disallowed) for tax purposes"`
to that sell's `order` log entry. Purely informational for the human's
own tax reconciliation — it never blocks, delays, or resizes the sell
itself, and it does not require `wash_sale_avoidance.enabled` to be
`true` (the flag is a record of what happened, not a guard against
future action, so it stays on even if the buy-side guard is toggled
off). Note the asymmetry this can't fix: a sell logged clean today can
still become a wash sale later if a linked account buys the same symbol
afterward — that's outside this pipeline's visibility and control.

**Re-pull fresh account state (now reflects this cycle's executed
sells, not an estimate):** call `get_portfolio` (for `total_value` and
`cash`) and `get_equity_positions` (for the live open position count)
again — the earlier pull is now stale for any sell that actually
executed above. Use these fresh values for Step 7's capacity
computation, loss-limit check, and candidate sizing below. In
`dry_run` mode these won't have changed (nothing real executed),
which is expected — this pull only matters once `execution.mode` is
`"live"`.

## Step 7 — Buy-side risk enforcement and sizing

**Compute capacity (using Step 6's fresh re-pulled account state, not
an estimate):** `concurrent_positions_start` = the count of symbols in
the fresh re-pulled `get_equity_positions` with nonzero quantity,
**excluding any symbol classified `held_external` in Step 4's ownership
check** (otherwise, a swing/freestyle/manually-owned
position counted against this sleeve's own slot cap, e.g. a swing buy
occupying a "momentum" slot and starving every new-group candidate that
cycle; Step 4's classification is fixed for the cycle and Step 6 never
sells a `held_external` position, so its real quantity can't have
changed since — safe to reuse unmodified here). `open_slots =
max_concurrent_positions - concurrent_positions_start` (in dry_run, apply Step 4's
paper-book overlay to `concurrent_positions_start`). Only
**new**-group candidates (Step 4's classification) consume a slot;
fixed for the rest of this cycle unless one gets approved below.

**If `open_slots <= 0`**: no **new** candidate can be approved this
cycle. Skip the weekend-gap search and buy gate below for every
**new**-group candidate — log instead:
`"stage": "risk_check", "passed": false, "proposal_date": "<candidate's date from operations/pending/pending_proposals.jsonl>", "reason": "no open slots this cycle (X of Y max already held/approved) — skipped without staleness re-check"`.
**held** group is unaffected.

**If `open_slots > 0`**: **new** group continues normally (slots may
still run out mid-ranking via ordinary per-candidate concurrency check).

**No same-cycle sell-then-buy**: if a symbol's stop-loss fired, any
take-profit tier fired, or a conviction-trim fired earlier this cycle
(Step 5), it is not eligible for a top-up this same cycle, regardless
of thesis or conviction — drop it from the **held** group before
continuing, logging
`"stage": "risk_check", "passed": false, "position_action": "top_up", "reason": "stop-loss/take-profit fired this cycle — not eligible for a same-cycle top-up"`.
This applies unconditionally (dry_run or live) since it's about not
producing a self-contradictory sell-and-buy decision within one cycle,
not about whether the sell actually executed. It's a normal top-up
candidate again starting next cycle (subject to the buy gate below,
including the sell re-entry lock). Checking this before the weekend-gap
search and buy gate below avoids spending news-search budget or API
calls on a candidate that's getting dropped regardless.

For every **new** candidate not short-circuited above, and every
**held** candidate not dropped above:

### Weekend gap (Monday runs only)

A Friday proposal is staler than an overnight one — 2.5 days vs a few
hours. **If today is Monday**:

1. **Before searching, check whether this candidate's weekend-gap
   result already exists today.** This check evaluates a fixed past
   window (the prior Saturday/Sunday) that doesn't change between
   intraday cycles, so it only needs to run once per `(symbol,
   proposal_date)` per day, not once per cycle. Scan `logs/jsonl/momentum/trade_log.jsonl`
   for a `risk_check` entry logged **today** for this symbol's
   `proposal_date` whose `notes` mention a weekend-gap check was
   performed. If a **clean** one is found (nothing invalidating),
   skip straight to the price-based check below on this cycle — don't
   re-spend news-search budget re-asking a question the day's earlier
   cycle already answered. (An **invalidating** one is already
   terminal per Step 0 and this candidate won't reach this point
   again regardless.)
2. If no result exists yet today, run **one additional targeted
   search per pending proposal** covering Saturday/Sunday (earnings,
   M&A, guidance, macro) — separate from and not counted against
   `cadence.news_search_budget_per_cycle`. Same sourcing rules as
   Momentum Scan's thesis `sources` field (prefer primary/major-outlet
   sources; cite whatever you used).
3. If anything materially contradicts the thesis/invalidation criteria,
   drop it — log
   `"stage": "risk_check", "passed": false, "proposal_date": "<candidate's date from operations/pending/pending_proposals.jsonl>", "reason": "weekend news invalidated thesis: <what you found>", "sources": ["Outlet Name: https://..."]`
   — don't process further.
4. If nothing turns up, log the clean result (see the `notes` format
   below) and proceed to the price-based check.

Other weekdays: skip straight to the price-based check.

### Determine entry type and pullback-gate anchor (new-group candidates only)

Every candidate passed to `entry_gate.py` needs `--entry-type new` or
`--entry-type top_up`, per Step 4's classification. **held**-group
candidates always pass `--entry-type top_up` and skip everything below
in this subsection entirely — `pullback_entry_gate` never applies to a
top-up.

For **new**-group candidates only, when `config/strategies/momentum_trade_rules.json`'s
`pullback_entry_gate.enabled` is `true`:

**Find the catalyst anchor date** — the earliest `proposal_date` this
symbol has ever carried, scoped to its current holding period (i.e.,
since this symbol's position last closed to zero, or since the
beginning of `logs/jsonl/momentum/trade_log.jsonl` if it's never been held). Search
`logs/jsonl/momentum/trade_log.jsonl` for every prior `risk_check`/`order` entry for this
symbol (any outcome, pass or fail) after its most recent full-exit-to-
zero `order` entry, if one exists, and take the minimum
`proposal_date` found. **If no prior entry exists, this candidate has
never been proposed before — today's own `proposal_date` (from
`operations/pending/pending_proposals.jsonl`) is the catalyst anchor.**

This anchor stays fixed across every cycle this symbol keeps getting
re-proposed (even though Momentum Scan overwrites `operations/pending/pending_proposals.jsonl`
daily with a fresh `proposal_date` and possibly a higher `current_price`)
— it is not today's `proposal_date` once a prior entry exists. This
matters because using a drifting, ever-more-recent anchor would let the
"frozen" support reference silently creep upward toward the current
price every day, defeating the point of freezing it — same
contamination problem `entry_extension`'s rolling window has, one
level up.

Once the anchor date is found, pull
`pullback_entry_gate.support_ma_lookback_trading_days` trading days of
daily closes via `get_equity_historicals` (interval=day, split-adjusted;
request enough calendar days back to cover weekends/holidays, drop any
`interpolated: true` bars), ending the trading day **strictly before**
the anchor date — **never include the anchor date's own close**, since
that would reintroduce the exact contamination this gate exists to
avoid. This is always fetchable regardless of how long ago the anchor
date was; historical market data doesn't expire, so nothing needs to be
cached or reused from a prior run — recomputing it fresh from the same
fixed date range yields the same frozen number every cycle by
construction.

### Buy gate (every day)

**Buys only — new entries and top-ups; never applies to
stop_loss/take_profit/conviction_trim/exit_existing sells, which are
never gated on price or tax considerations.** One script call answers
every independent, per-symbol condition that can block this candidate;
`position_sizing.py`'s slot/cash allocation across the whole candidate
list is a separate, later check further down in this same step, since
it depends on other candidates, not just this one.

Pull a fresh quote (`get_equity_quotes`) — re-verify against the
**current live price**, not Momentum Scan's prior thesis-time price. (This
re-check runs every cycle, at whatever time of day the cycle executes
— it is not specifically "this morning's open"; on an intraday cadence
the relevant staleness window is however long it's been since Momentum Scan
ran or since this candidate's last cycle, not literally the opening
print.)

**Gather inputs, then let the script decide — do not hand-compute any
gap, average, or lock condition:**
- `--symbol`: this candidate's ticker.
- `--blacklist-symbols`: Step 0.1a's comma-separated blacklist symbols
  (empty string if none).
- `--fresh-ask`: the current fresh `ask`, from the quote just pulled.
- `--thesis-price`: Momentum Scan's thesis-time `current_price`.
- `--daily-closes`: the last `entry_extension.lookback_trading_days`
  trading days of daily closes via `get_equity_historicals`
  (interval=day, split-adjusted; request ~30 calendar days back to
  cover weekends/holidays, drop any `interpolated: true` bars).
- `--entry-type`: `new` or `top_up`, per Step 4's classification.
- Pullback-gate inputs, only for **new**-group candidates and only if
  `pullback_entry_gate.enabled` is `true` (pass `--pullback-gate-enabled`,
  `--proposal-date <the catalyst anchor date found in the subsection
  above, not necessarily today's proposal_date>`, `--pre-proposal-closes
  <comma-separated closes from that subsection's fetch, oldest first>`,
  `--max-distance-above-support-pct
  <pullback_entry_gate.max_distance_above_support_pct>`); omit all four
  entirely for top-ups or when the gate is disabled.
- Wash-sale inputs, only if `wash_sale_avoidance.enabled` is `true`
  (pass `--wash-sale-enabled` and `--wash-sale-lookback-days
  <wash_sale_avoidance.lookback_window_days>`; omit both otherwise):
  for every account number in `wash_sale_avoidance.linked_accounts`,
  call `get_pnl_trade_history` filtered to this symbol and collect the
  dates of any closing trade realizing a negative gain, as
  `--loss-sale-dates <comma-separated ISO dates>` (omit if none
  found). Also pass `--today <today's date, ISO>`.
- Sell re-entry lock inputs, whenever `logs/jsonl/momentum/trade_log.jsonl` has this
  symbol's most recent `order` entry as a sell and it actually
  executed — confirm via `get_equity_positions` that quantity is
  genuinely lower than immediately before that logged sell, or the
  position was fully closed and re-opened since. A `dry_run` sell
  never actually reduces the position, so if quantity is unchanged
  there was no real reduction and these inputs should be omitted
  entirely (evaluate the symbol normally). If it did execute, pass
  `--last-sell-reason <reason>`, `--last-sell-price <that entry's
  quote_bid>`, `--last-sell-date <that entry's date>`, and
  `--last-sell-was-gain <true|false>` — that entry's `fill_price`
  compared to the position's average cost at the time of the sale
  (the same cycle's `stop_loss` or `take_profit` stage entry for this
  symbol logs that average cost as `entry_price`). If the sale closed
  at a gain, also pass `--reentry-lock-max-trading-days
  <sell_reentry_lock.gain_close_max_trading_days>` and
  `--trading-days-since-sell <trading days elapsed since that sell
  date>`.
- Cross-sleeve same-day sell lock inputs, only if
  `cross_sleeve_same_day_sell_lock.enabled` is `true` (see
  that field's own note
  in `config/strategies/momentum_trade_rules.json` for the real incidents
  that motivated it). The check above
  only ever looks at THIS sleeve's own `logs/jsonl/momentum/trade_log.jsonl`,
  so it has no way to see a sell booked by a different sleeve: read
  `operations/pending/sells_today.json` (never grep the other sleeves'
  own trade logs for this — the whole point of this ledger is to avoid
  needing that). If the file doesn't exist, or its own
  `"date"` field isn't today's date, treat it as empty (no cross-sleeve
  sell today) rather than erroring. Otherwise scan its `"sells"` array
  for an entry whose `"symbol"` matches (case-insensitive). If found,
  pass `--cross-sleeve-sold-today --cross-sleeve-sell-detail "<its
  sleeve> <its reason> <the file's date>"`; omit both flags otherwise.

Run:
`python3 scripts/python/entry_gate.py --symbol <symbol> --blacklist-symbols
<Step 0.1a's list> --fresh-ask <ask> --thesis-price
<thesis current_price> --entry-price-gap-max-pct
<entry_price_gap.max_pct> --daily-closes <comma-separated closes>
--max-extension-pct <entry_extension.max_extension_pct>
--entry-type <new|top_up> [--pullback-gate-enabled --proposal-date
<catalyst anchor date> --pre-proposal-closes <comma-separated closes>
--max-distance-above-support-pct <threshold>] [--wash-sale-enabled
--wash-sale-lookback-days <N> --loss-sale-dates <dates>] --today <date>
[--last-sell-reason <reason> --last-sell-price <price> --last-sell-date
<date> --last-sell-was-gain <true|false>
[--reentry-lock-max-trading-days <N> --trading-days-since-sell <N>]]
[--cross-sleeve-sold-today --cross-sleeve-sell-detail <detail>]`
and use its JSON output (`blacklist`, `entry_price_gap`, `entry_extension`,
`pullback_entry_gate`, `wash_sale_avoidance`, `sell_reentry_lock`,
`cross_sleeve_same_day_sell_lock`, `passed`, `blocking_conditions`,
`action`) directly rather than recomputing any of it.

**If the script fails to run**, do not guess a result — skip the buy
this cycle and log `"stage": "risk_check", "passed": false,
"proposal_date": "<candidate's date>", "reason": "entry_gate.py failed
to run — buy skipped this cycle, verify manually"`. Per Step 0, this
is retry-eligible on the next cycle.

**If `passed` is false**, skip the buy this cycle regardless of how
strong the thesis still reads — mechanical, not a judgment call, same
as a stop-loss. Log one `"stage": "risk_check", "passed":
false, "proposal_date": "<candidate's date>"` line per entry in
`blocking_conditions`, using the matching reason text:
- `entry_price_gap`: `"reason": "price gapped <gap_pct>% above
  thesis-time price ($<thesis-price> -> $<fresh-ask>), exceeds
  entry_price_gap.max_pct (<threshold>) -- buy skipped this cycle"`
- `entry_extension`: `"reason": "price <extension_pct>% above its
  <N>-day average ($<moving_avg> -> $<fresh-ask>), exceeds
  entry_extension.max_extension_pct (<threshold>) -- buy skipped this
  cycle"`
- `pullback_entry_gate`: `"reason": "price <distance_above_support_pct>%
  above its frozen pre-catalyst support ($<frozen_support_price>,
  anchored to <proposal_date>), exceeds
  pullback_entry_gate.max_distance_above_support_pct (<threshold>) --
  buy skipped this cycle, re-evaluated fresh next cycle against the
  same fixed anchor"`
- `wash_sale_avoidance`: `"reason": "wash sale guard -- <symbol> was
  sold at a loss within the <lookback_window_days>-day wash-sale
  window (<matching_loss_sale_date>)"` (add `"position_action":
  "top_up"` if it's a top-up candidate)
- `sell_reentry_lock`: `"reason": "sell re-entry lock — current price
  <fresh-ask> is above the <last-sell-price> it was sold at on
  <last-sell-date> (reason: <last-sell-reason>)"` (for a gain-closed
  sell still locked only on the time condition, append `", N of <max>
  trading days elapsed"`)
- `cross_sleeve_same_day_sell_lock`: `"reason": "cross-sleeve same-day
  sell lock -- <cross-sleeve-sell-detail>, no sleeve may buy <symbol>
  again before tomorrow"`

Per Step 0, all six of these are retry-eligible — the candidate is
re-evaluated fresh next cycle, not just next day, since price can move
into range within the same trading day. `cross_sleeve_same_day_sell_lock`
is the one exception in practice: since it keys off *today's* date, it
will keep blocking on every remaining cycle today and only actually
clear once the date rolls over tomorrow — still mechanically
"re-evaluated fresh," it just won't pass again until then.

**If `passed` is true but `entry_price_gap.gap_pct` is still
non-trivial**, re-check against the thesis's `invalidation` criteria —
same sourcing rules as Momentum Scan's thesis `sources` field (prefer
primary/major-outlet sources; cite whatever you used), citing whatever
explains the gap in a `"sources"` field on the resulting log line; if
it plausibly invalidates the thesis even under the hard ceiling, drop
it — log `"stage": "risk_check", "passed": false, "proposal_date":
"<candidate's date>", "reason": "weekend news invalidated thesis: <what
you found>", "sources": ["Outlet Name: https://..."]`, same as the
weekend-gap check above (and, per Step 0, terminal for the rest of the
day — a genuinely invalidated thesis isn't retried later the same
day). This is price-dependent and re-evaluated fresh each cycle on its
own merits (not cached the way the weekend-gap search is), since the
gap itself can be a different number each cycle.

**Loss-limit halt check (always runs, gates all new entries and top-ups):**
Call `get_realized_pnl` span=day and span=week (asset_classes=[equity])
for today's and this week's realized `total_returns` in dollars (0 if no
trades). Do **not** hand-compute the percentages — run
`python3 scripts/python/pnl_pct.py --daily-realized-usd <day total_returns> --weekly-realized-usd <week total_returns> --account-value-usd <this cycle's re-pulled get_portfolio total_value, above> --daily-limit-pct <loss_limits.daily_loss_limit_pct_of_account> --weekly-limit-pct <loss_limits.weekly_loss_limit_pct_of_account>`
(denominated against the account's live `total_value`, not a frozen
deposited-capital figure, so the % threshold scales
with the account's real size, including trading gains, see
`scripts/python/pnl_pct.py`'s own docstring for why) and use its JSON
output (`daily_pnl_pct`, `weekly_pnl_pct`,
`entries_halted`, `halt_reason`) directly. **If the script fails to run
or `get_realized_pnl` can't be determined cleanly, fail safe: treat as
breached** (`entries_halted = true`) rather than falling back to manual
computation. Halts both new entries and top-ups (a top-up still spends
cash/exposure, even though it skips the concurrency check). Not subject
to Step 0's idempotency at all — it's account-level, not per-symbol,
so it always runs fresh every cycle regardless of any candidate's
terminal/retry-eligible status.
Log as `"stage": "loss_limit_check"`.

**Candidate priority order — new entries and top-ups compete equally
(decide before any per-candidate check):**
Merge **new** and **held** groups from Step 4's classification
(excluding new-group candidates already rejected by this step's
capacity short-circuit, same-cycle guard, weekend-gap check, or buy
gate above) into one list. **Do not hand-sort or hand-compute any of
this — gather the inputs below and let the scripts decide.**

**Gather, for every candidate in the merged list:** `symbol`,
`conviction`, `risk_flags` (omit the key entirely if the thesis
disclosed none — an omitted key and an empty array mean different
things to the ranking script below), `pct_below_52wk_high` (omit if
not available), `group` (`"new"` or `"held"`), and — for **held**
candidates only — `current_position_value` (quantity from the fresh
re-pulled `get_equity_positions` above × fresh price from
`get_equity_quotes`). Also use the re-pulled `total_value` from
`get_portfolio` above and `concurrent_positions_start` (the `open_slots`
computation above).

**Cash-start:** this sleeve's own `cash_remaining` starting point is the
raw live `cash` from `get_portfolio` directly — no reservation carve-out
(a fixed-dollar swing reservation was tried and retired: a stale
reserved-cash figure caused artificial buy
rejections unrelated to real cash availability). Each sleeve's own
`min_cash_buffer_pct` check is the only guard against overspending —
whichever sleeve's cycle runs first in a given window can spend real
cash the other sleeve also wanted, a fair, real-cash-driven outcome
rather than an artificial one.

**In dry_run**, Step 4's paper-book overlay replaces `current_position_value` (paper-held
symbols), cash-start and total-value with the paper-adjusted figures defined there.

**VIX buy-big check, before sizing:** if
`volatility_opportunism.vix_buy_big.enabled` is `true`, read
`operations/pending/vix_buy_big_state.json` fresh (maintained solely by
`scripts/shell/vix_watch_run.sh`, every 30 min during market hours —
this task never writes it). If that file's own `date` equals today and
`touched_today` is `true`, use
`volatility_opportunism.vix_buy_big.boosted_conviction_pct`,
`boosted_max_position_pct_of_account`, and
`boosted_new_position_cap_pct_of_account` in place of
`position_sizing.conviction_pct`, `max_position_pct_of_account`, and
`new_position_max_pct_of_account` in the sizing call below —
otherwise (file missing, stale date, or `touched_today: false`) use
the normal values exactly as before. Log which table was used this
cycle (`"vix_buy_big_active": true|false`) alongside the sizing
results. This changes sizing ONLY — `max_concurrent_positions` and
`min_cash_buffer_pct` are never swapped, so a bigger per-slot size
still has to fit the same slot count and the same real-cash buffer.

Rank the candidates, then size them — pipe the candidate list (a JSON
array) through both scripts in sequence (directly chainable):
`python3 scripts/python/rank_candidates.py | python3 scripts/python/position_sizing.py --total-value <total_value> --cash-start <cash_remaining starting point above> --concurrent-positions-start <concurrent_positions_start> [--entries-halted] --max-position-pct <max_position_pct_of_account or boosted_max_position_pct_of_account, per the VIX check above> --new-position-cap-pct-of-account <new_position_max_pct_of_account or boosted_new_position_cap_pct_of_account, per the VIX check above> --max-concurrent-positions <position_sizing.max_concurrent_positions> --min-cash-buffer-pct <position_sizing.min_cash_buffer_pct> --min-top-up-usd <position_sizing.min_top_up_usd> --min-top-up-pct-of-target <position_sizing.min_top_up_pct_of_target> --conviction-pct "high:<conviction_pct.high or boosted_conviction_pct.high>,medium:<...medium>,low:<...low>, per the VIX check above"` (i.e. `"high:0.08,medium:0.048,low:0.024"` normally, or `"high:0.14,medium:0.08,low:0.04"` when the VIX buy-big flag is active — pull the live values, don't hardcode from this example if the config ever changes)
`--account-total-value` is omitted here (defaults to `--total-value`,
which already is the real account value for this sleeve) — see
`config/strategies/momentum_trade_rules.json`'s `position_sizing.new_position_max_pct_of_account_note`
for what this cap does: it clamps (never rejects) a **new**-entry's
dollar size down to that fraction of the real account, e.g. `high`'s own
20% tier gets capped smaller when it exceeds it; a `held` top-up is
never affected. A result with `new_position_cap_applied: true` means
this happened — log it as-is, same as every other `risk_check` field.
`rank_candidates.py` sorts by conviction tier first (`high` before
`medium` before `low`), then `risk_flags` count ascending within a
tier (a missing `risk_flags` field sorts last, treated as worst
case), then `pct_below_52wk_high` descending (a missing field sorts
last in its tier) — a high-conviction top-up can end up ranked ahead
of a lower-conviction new entry and vice versa.
`position_sizing.py` then processes strictly in that ranked order,
compounding the running cash/concurrency totals as each candidate is
approved. Pass `--entries-halted` whenever the loss-limit check above
(or a stop-loss/take-profit script failure) halted entries this cycle
— the sizing script then rejects every candidate uniformly with the
standard halt reason and leaves the totals unchanged.

**Log `risk_flags` and `pct_below_52wk_high` as structured fields on
every risk_check entry from this sort — winners and rejections alike**
(the only place this survives, since `operations/pending/pending_proposals.jsonl` is
overwritten daily).

Use the final script's JSON output directly — rather than recomputing
any of it:
- its `results` array: one entry per candidate, in ranked order, each
  carrying `passed`, and depending on outcome: `reason`,
  `position_action: "top_up"`, `dollar_amount`,
  `current_position_value`, `target_size`, `headroom`,
  `concurrent_positions_after`, `cash_remaining_after`,
  `cash_buffer_after_pct`
- top-level `cash_remaining_final` and
  `concurrent_positions_after_final`

A **new**-group candidate rejected purely for lack of slots carries
the script's own `"concurrent_positions_after (N) exceeds
max_concurrent_positions (M) — cap filled by higher-priority
candidates this cycle"` wording, to show it's scarcity, not quality —
and per Step 0, this is retry-eligible next cycle.

**If either script fails to run**, do not guess a result: reject every
still-pending candidate this cycle — log `"stage": "risk_check",
"passed": false, "reason": "rank_candidates.py/position_sizing.py
failed to run — no orders attempted this cycle, verify manually"` for
each (retry-eligible per Step 0) — rather than falling back to manual
computation.

For each candidate, log `"stage": "risk_check"` with that candidate's
`results` entry fields verbatim.

Every `risk_check` entry must include `proposal_date` (copied from the
candidate's `"date"` in `operations/pending/pending_proposals.jsonl` — Step 0's idempotency
key) and, for `direction: "long"`, `risk_flags` and `pct_below_52wk_high`
(for auditing the priority sort). Top-up entries must also include
`"position_action": "top_up"`.

## Step 7a — Opportunistic rotation (only when the account is fully at capacity)

Skip this step entirely if `rotation.enabled` is
`false`, if Step 7's loss-limit check halted entries this cycle
(`entries_halted: true` — no point funding a buy that's about to be
blocked), or if Step 7's `open_slots` is greater than `0` this cycle —
unlike swing's version of this idea, rotation here only fires when the
account is completely full, never when slots merely ran out mid-ranking
among several competing candidates in the same cycle.

1. **Pick the promising candidate**: rank this cycle's **new**-group
   candidates rejected purely by Step 7's upfront `open_slots <= 0`
   check (not one dropped separately by the weekend-gap check, the buy
   gate, or any other reason) via `rank_candidates.py`'s own ordering —
   conviction tier, then `risk_flags` count, then `pct_below_52wk_high`
   — the same ordering Step 7 already computes; reuse it rather than
   re-deriving a separate ranking. **Then, walking that ranked order,
   run each candidate through Step 7's normal weekend-gap check and buy
   gate (`entry_gate.py`) — same inputs, same procedure — until one
   clears; that candidate is "the promising candidate" for the rest of
   this step.** (Checking the buy gate only *after* a
   swap already executed, as this step used to do, meant a top-ranked
   candidate blocked by `sell_reentry_lock`, `entry_price_gap`, or
   `entry_extension` could still trigger a real sell of a working
   holding in step 5 below, only to then fail its own buy — leaving the
   account down one position for nothing. Checking here, before any
   sell, is what makes that impossible.) Log each rejected candidate
   passed over along the way as `"stage": "risk_check", "passed":
   false, "reason": "rotation candidate <symbol> (conviction <tier>)
   ranked #<N> but failed its own buy gate
   (<blocking_conditions>) -- trying next-ranked candidate"`. If no
   capacity-rejected new candidate clears the buy gate, stop here —
   there is nothing to rotate in for.
2. **Find eligible current holdings**: every **held** position (Step
   4's classification) that is (a) not already queued for a
   stop_loss/take_profit/conviction_trim/`exit_existing` sell this
   cycle (Step 5/Step 4 — a position already leaving this cycle isn't a
   rotation candidate too), (b) held at least
   `rotation.min_holding_trading_days_before_rotation` trading days
   (count bars via `get_equity_historicals` from this holding period's
   entry date — the buy that started it from zero — through yesterday,
   same convention as the stop-loss trailing-high lookback), and (c) has
   an unrealized gain (this cycle's fresh quote vs. average cost) below
   `rotation.max_unrealized_gain_pct_for_rotation` — this deliberately
   covers more than an outright loss: a position merely sitting flat
   for a week (e.g. up 0.4%) is just as much dead weight as one at a
   loss, but a holding above the threshold is genuinely working and
   stays off-limits regardless of how it compares to the promising
   candidate. If no holding clears all three, stop here — log
   `"stage": "risk_check", "passed": false, "reason": "rotation
   candidate <promising symbol> (conviction <tier>) queued but no held
   position is rotation-eligible this cycle -- staying idle on
   capacity"`.
3. **Pick the weakest eligible holding**: sort the eligible holdings
   from step 2 by this cycle's fresh Momentum Scan conviction tier ascending
   (`low` first, then `medium`, then `high`), tie-broken by the lowest
   (most negative, or least-positive) unrealized gain percent within
   the same tier — take the first.
4. **Gate**: rotate only if the promising candidate's conviction tier
   is strictly higher than the weakest eligible holding's tier
   (`high` > `medium` > `low`) — a same-tier or lower-tier candidate
   never triggers a swap, regardless of how favorably it ranked on
   `risk_flags`/`pct_below_52wk_high` tie-breakers alone; those exist to
   order candidates of equal conviction against each other, not to
   justify forcing a loss on a held position. If the gate fails, log
   `"stage": "risk_check", "passed": false, "reason": "rotation
   candidate <promising symbol> (conviction <tier>) does not clear
   <weakest symbol>'s conviction (<tier>) by the required margin --
   staying idle on capacity"` and stop.
5. **If the gate clears** (and fewer than
   `rotation.max_rotations_per_cycle` swaps have happened this cycle —
   in practice this step only ever evaluates one promising candidate
   per run to begin with, so this cap is a backstop, not the primary
   reason it's limited to once per run): sell the weakest holding's
   full position now, with `sell_reason:
   "rotation"`, using the identical procedure as Step 6's sell
   execution (`review_equity_order` first, the same live-order gate,
   the same fill-confirmation logging shape, and the same
   wash-sale-flag check — check the fill against average cost same as
   any other sell, since a rotation sell can realize a small gain
   rather than a loss here). Log `"stage":
   "rotation"` with `rotated_out_symbol`, `rotated_out_conviction`,
   `rotated_out_unrealized_pct`, `rotated_in_symbol`,
   `rotated_in_conviction`. Once the sell executes, re-pull fresh
   `get_portfolio`/`get_equity_positions` state (same principle as
   Step 6's own post-sell re-pull — the freed cash/slot must actually
   clear before this candidate can be sized) and **re-run** the
   promising candidate through Step 7's normal weekend-gap check, buy
   gate, and sizing exactly like any other **new** candidate (a fresh
   check, not a reuse of step 1's pre-check above — price may have
   moved since), tagged
   `"position_action": "rotation_in"` on its own `risk_check`/`order`
   lines so the log makes clear it was bought despite the account
   showing full capacity earlier this cycle. If the gate clears but the
   cap in `max_rotations_per_cycle` is already used up, log the same
   `"passed": false` shape as step 4's gate-fail case with
   `"reason": "rotation candidate <promising symbol> qualified but
   max_rotations_per_cycle (<N>) already used this cycle"` instead.

A rotation sell is the one exception, in this sleeve, to "a good thesis
never cancels a stop-loss" — unlike stop_loss/take_profit/conviction_trim
it is a discretionary, rules-bounded trade, not mechanical risk
management, so it is the only sell type gated by the loss-limit halt and
by capacity actually being full. It never applies to a **new** candidate
that's just weakly ranked among several open slots — only to the
completely-full-account case.

## Step 8 — Buy-side execution

**Execute approved buys:** for every candidate Step 7's sizing
approved (new entries and top-ups), in ranked order, run the exact
same review → live-order-gate → place → confirm procedure as Step 6's
"Execute sells now" (`review_equity_order` first, the same Live-order
gate conditions, the same fill-confirmation and logging shape) — with
one difference: the pre-trade estimate logged alongside each order is
`quote_ask`/`quantity` here (a buy fills near the ask), not the
`quote_bid` used for sells.

Never change `execution.mode` yourself. Every `order` entry must carry
`proposal_date` (same as Step 7's `risk_check` entries) — Step 0's
idempotency check matches against either a `risk_check` or `order`
entry.

## Step 9 — Logging

**Order lines and `sells_today.json` are written immediately when
placed, not batched here** (validated against a real incident: a
Monitor cycle — same mechanism applies to this file's own
cycles — placed a live full-position sell, then hit its budget cap
before reaching its own logging step, leaving the order on the broker
with zero log record of it; undiscovered until the operator manually
cross-checked broker state against the logs). Whenever Step 6 or
Step 8 above calls `place_equity_order` and gets a response — placed
or not, filled or not — append that one `"stage": "order"` line to
`logs/jsonl/momentum/trade_log.jsonl` in its own small Edit/Write
call **right then**, before moving on. If the order fills and it's a
sell, also update `operations/pending/sells_today.json` (below)
**right then** too — that file gates swing's same-day buy lock, so a
crash before it's updated risks a real cross-sleeve duplicate buy,
not just a missing audit line. This is the one exception to the
single "one Write per output file" efficiency rule the launcher
script's own token-efficiency note calls for — deliberately narrow:
order placements are rare (typically 0-2 per cycle, never once per
candidate), so writing each one immediately costs at most a couple of
extra small Edit calls, nowhere near the token cost that rule exists
to avoid for the much higher-volume classify/risk-check lines below,
which are still gathered and written in one batched call at the end
of the cycle as before.

Append every other decision to `logs/jsonl/momentum/trade_log.jsonl` — one JSON line each:
`stop_loss`, `take_profit`, `conviction_trim`, `rotation`,
`loss_limit_check`, `risk_check` (pass/fail,
including Step 7's weekend-gap rejections, buy-gate rejections
(price-gap, extension, pullback gate, wash-sale, sell re-entry lock),
Step 7a's rotation gate-fail reasons, and top-up evaluations), `order`,
and `breakeven_stop` stages, matching the shape already in
`logs/jsonl/momentum/trade_log.jsonl`/`config/templates/momentum_trade_log_template.jsonl`. Top-up entries must
include `"position_action": "top_up"`; rotation-in buys must include
`"position_action": "rotation_in"`. This file only ever logs
`breakeven_stop` with `"action": "cancel_for_sell"`, from Step 6's
hygiene check — this cycle never places or replaces
the floor order itself, that's `tasks/MONITOR_TASK.md` Step 1's job on its
own first-cycle-of-the-day gate; see `config/strategies/momentum_trade_rules.json`'s
`breakeven_stop` block for the full mechanics.

**Every line — including the final `cycle_summary` — needs a real
`"timestamp"`** (`HH:mm:ss`, e.g. via `TZ='America/Chicago' date +'%H:%M:%S'`
— never guessed), no date prefix. Separate from `"date"`/`"proposal_date"`
— for readability only, never used for idempotency, dry-run count, or
other logic; only `date` and `proposal_date` are mechanical.

**Always append exactly one final line per run**, even if nothing else
happened:
```json
{"date": "YYYY-MM-DD", "timestamp": "HH:mm:ss", "stage": "cycle_summary", "mode": "dry_run|live", "candidates_considered": N, "orders_reviewed": N, "orders_placed": N}
```
Load-bearing — Step 0's dry-run cycle count depends on this line existing
every run, keyed off `"date"` (distinct dates), not `"timestamp"`. On an
intraday cadence, multiple `cycle_summary` lines will share the same
`"date"` across a single day — that's expected, and the distinct-dates
count already handles it correctly.

**`operations/pending/sells_today.json`** (see
`config/strategies/momentum_trade_rules.json`'s `cross_sleeve_same_day_sell_lock` note):
for every `stop_loss`/`take_profit`/`conviction_trim`/`exit_existing`/
`rotation` sell that actually fills (i.e. an `"order"` line with
`"action": "sell"` and `"order_state": "filled"`), append one entry
to this file's `"sells"` array **immediately when that fill is
confirmed, per the note above** — not deferred to the end of the
cycle: `{"symbol": "<symbol>", "sleeve": "momentum", "reason":
"<stop_loss|take_profit|conviction_trim|exit_existing|rotation>",
"time": "<that order line's timestamp>"}`. If the file doesn't exist
yet, or its own `"date"` field isn't today's date, start fresh
instead of appending — `{"date": "<today>", "sells": [...]}` — so a
stale prior day's entries never leak into today's check. Full-rewrite
the whole file either way (never partial-append bytes); skip this
entirely on a cycle with zero filled sells. This is a tiny, cheap,
always-current shared file — unlike reading another sleeve's full
trade log, there is never a budget reason to skip writing to it, let
alone to defer it.

**After appending, regenerate `logs/md/momentum/trade_log_recent.md`** (full overwrite,
not append) — a short, plain-English recap of **today's** cycles for a
quick mobile/GitHub read, not another machine format. A `# YYYY-MM-DD`
heading, then prose/bullet sections covering everything that's
happened *today* across all of today's cycles so far (skip anything
empty): the most recent loss-limit check result; each held position's
current stop-loss/take-profit status; each new-entry/top-up candidate
considered today and its latest outcome (if a candidate was rejected
at an earlier cycle and is still retry-eligible, show its most recent
status, not a stale earlier one); and any orders actually placed today
(symbol, buy/sell, dollar amount, and which cycle). This is a readable
render of what today's cycles have decided so far — no new research,
no re-deciding anything. Convenience view only, not a second audit
trail: `logs/jsonl/momentum/trade_log.jsonl` is still the source of truth, and if the two
ever disagree, trust `logs/jsonl/momentum/trade_log.jsonl`.

## Hard rules

- Never read `config/strategies/swing_trade_rules.json`, `logs/jsonl/swing/trade_log_swing.jsonl`, or
  `operations/tests/dry_run_positions.json` — this pipeline stays fully decoupled from
  the other sleeves' own state, including for the ownership check
  above (which is self-contained to this pipeline's own
  `logs/jsonl/momentum/trade_log.jsonl`, never a cross-sleeve lookup).
- Never execute a sell for a held_external position (Step 4's ownership
  check) — see Step 6's own hard rule.
- Never change `execution.mode` or any `config/strategies/momentum_trade_rules.json` value.
- Never call `place_equity_order` unless the live-order gate (Step 6 for
  sells, Step 8 for buys — same conditions) is open at that moment.
- A "high conviction" thesis never overrides a failed mechanical check.
- If required data can't be retrieved (portfolio, positions, P&L history),
  fail safe — treat the check as failed/halt new entries — and log exactly
  what failed.
- The wash-sale guard (Step 7's buy gate) only ever blocks a buy. It
  must never block, delay, or resize a
  stop_loss/take_profit/conviction_trim/exit_existing/rotation sell — a
  tax outcome never overrides risk management or an approved rotation.
- Never place more than one real order for the same symbol under the
  same `proposal_date` in a single day — Step 0's terminal/retry-eligible
  distinction exists specifically to prevent this on an intraday cadence.
- A rotation sell (Step 7a) is the one exception to "stop_loss/take_profit/
  conviction_trim sells always execute unconditionally on their own
  mechanical terms" — it only ever happens under Step 7a's own bounded
  gate (conviction-tier margin, minimum hold, unrealized gain below
  `rotation.max_unrealized_gain_pct_for_rotation`,
  at most `rotation.max_rotations_per_cycle` per cycle, never while
  entries are halted, never when the account isn't completely full),
  never on model judgment alone. Never rotate more positions than that
  cap in a single cycle even if more candidates would qualify.
