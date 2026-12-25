# Momentum Scan — Screening & Thesis Only (Automated Daily Task)


Automated subset of this pipeline (see `README.md`), run locally via
launchd at **1:00am Pacific Monday through Friday** — in the very early
morning of each trading day itself, a few hours before that day's open,
not the night before. This run reads `operations/freestyle_ideas/<date>.md`
(the separate Freestyle Research Digest task, scheduled at midnight
Pacific specifically to finish before this run) as a fresh same-day
input — see Step 1's "Freestyle digest candidates." Running this early
in the morning rather than the night before also keeps its
session/token usage clear of the shared morning window where
`tasks/SWING_TASK.md`'s and `tasks/MONITOR_TASK.md`'s own time-critical
first cycles compete for the same account-wide Claude session budget
(see the "Research-cost discipline" note below for the kind of
collision this avoids) — 1:00am is hours clear of `tasks/MONITOR_TASK.md`'s
6:40am first cycle and `tasks/SWING_TASK.md`'s ~7:30am one. A consequence
worth stating plainly: this run happens before that trading day's own
open, so it never reacts to anything that happens **during** the
trading day it's prepping for — a stock that gaps hard 30 minutes after
Tuesday's open won't get a fresh thesis until Wednesday's 1:00am run.
Momentum Execution already does its own fresh buy-gate check before any
trade executes, so this is accepted as a same-day-reactivity tradeoff,
not a safety gap.

Performs **ONLY Steps 0–3**. **NEVER** Step 4 (re-verify), 5 (risk
enforcement), 6 (dry run/order review), or 7 (`logs/jsonl/momentum/trade_log.jsonl`) — those
belong to Momentum Execution. Order tools (`review_equity_order`,
`place_equity_order`, cancel) are hard-blocked at the connector level; do
not attempt them anyway.

**Token/tool-call efficiency (matching the same fix
applied to `tasks/MOMENTUM_EXECUTION_TASK.md`/`tasks/SWING_TASK.md`):**
`get_equity_quotes` (already batched, per Step 1 below), `get_equity_historicals`,
and `get_equity_fundamentals` all accept up to 10 symbols per call —
batch Step 1's candidate-list pulls of the latter two into calls of up
to 10 symbols each, instead of one call per candidate. This changes
nothing about which values are used for which candidate, only how many
round-trips it takes to gather them.

**Research-cost discipline:**
this cycle runs under a hard external dollar cap
(`--max-budget-usd` in `scripts/shell/momentum_scan_cron_run.sh`) that
this file has no visibility into directly. Fanning out **one parallel
research agent per qualifying candidate** for Step 2/3's news research
is a real risk here: on a day with a couple dozen qualifying candidates
(held positions plus non-held signal-qualifiers), their combined cost
can blow through the entire budget before even half of them report
back -- and because nothing gets written to
`operations/pending/pending_proposals.jsonl` until a candidate's own
research completes, a budget exhaustion partway through a naive
all-at-once fan-out can total-loss the entire day's run: zero thesis
data for Momentum Execution or Swing's cross-sleeve risk-flag guard to
use, for the whole trading day. A heavy parallel research burst like
this is also expensive enough to risk exhausting the account-wide
session-usage limit that every other scheduled task shares, not just
this script's own dollar figure -- so the blast radius of an unchecked
fan-out extends beyond this file's own run. Do not repeat that pattern:
- **Never dispatch one subagent per candidate.** A single targeted news
  search per candidate (per Step 2's own "Every qualifying candidate's
  search" requirement) does not need a dedicated subagent at all —
  prefer doing the search directly in this run's own context. If
  parallelizing genuinely helps (e.g. several independent candidates'
  searches running concurrently), cap it at **3 candidates in flight at
  once**, never more, and never one agent per candidate regardless of
  how many qualified.
- **Process in the existing magnitude-ranked priority order** (Step 2's
  own "If more candidates qualify than the budget allows" ordering,
  highest-magnitude first) and **write each completed candidate's
  screened/thesis lines as you go** rather than holding everything
  until the very end — if this run gets cut off partway through (budget
  exhaustion, a tool failure, anything), whatever's already been
  researched must still make it into `operations/pending/pending_proposals.jsonl`,
  not be lost entirely.
- **If it becomes clear the remaining ranked candidates won't fit the
  budget**, stop dispatching new research, finalize and write what's
  already been completed (still in priority order, so a partial result
  is the N most-important candidates, not an arbitrary subset), log a
  `"stage": "screened"` line for every candidate that was skipped purely
  for this reason (`"reason": "research budget running low this cycle —
  skipped in favor of higher-magnitude candidates already researched"`),
  and still write the full file per the Output section's existing rule
  — a partial, prioritized result is always strictly better than the
  all-or-nothing failure mode above, which leaves every downstream
  consumer with nothing for the entire day.

## Step 0 — Trading-day check (every run)

This run happens in the **very early morning** of the trading day it's
preparing for — 1:00am, hours before that day's own open — not the
night before. It never needs to know whether the market is open *right now*
(it isn't — it's 1am) — only whether **today** (the calendar day
already under way) is a trading day, and it never touches a live quote
anywhere in this file (see Step 1's `current_price` note below). The
old live-market sanity check (a same-day-morning-only backstop against
a stale calendar entry) is removed entirely as no longer meaningful at
this hour.

1. **Determine today's date** mechanically — the calendar day this
   run's theses are actually *for*, which is simply the real-world date
   this run executes under (no offset needed — this run already
   happens after midnight on the trading day itself): `date +'%Y-%m-%d %A'` (macOS `date`; this
   machine's own). Use this date everywhere in this file — every
   `"date"` field written to `operations/pending/pending_proposals.jsonl`
   (market_conditions, screened, thesis, and summary lines alike) is
   **today's date**, since that's the trading day these proposals
   describe and the day Momentum Execution/Swing will be reading them as "today"
   when they actually run later this same morning.
2. **Trading-day gate.** If today is a Saturday or Sunday (shouldn't
   happen given this file's own Mon–Fri run schedule, but check anyway
   as a defensive backstop), or is listed in `config/strategies/momentum_trade_rules.json`'s
   `market_calendar` (`closed_dates_<year>`), today's market is
   closed — do not build a watchlist, search news, or write a thesis for
   anything. **Overwrite** `operations/pending/pending_proposals.jsonl`
   with a single line noting the closure —
   `{"date": "<today>", "stage": "market_conditions", "market_open": false, "reason": "<weekend | holiday: <date>>"}`
   — so Momentum Execution's reader sees an explicit, valid, empty day rather than
   a stale prior day's proposals, and stop here; nothing else in this
   file runs this morning.
3. **Market regime read**, only if `market_conditions.enabled` is
   `true`: pull `market_conditions.trend_lookback_trading_days` trading
   days of `get_equity_historicals` (interval=day, split-adjusted) for
   `benchmark_symbol` — the most recent bar is the most recently settled
   regular-session close (yesterday's, since this run happens before
   today's own open), not a live quote — and classify `trend` as
   `"above_ma"` or `"below_ma"` against the simple moving average of
   those closes; pull `get_index_quotes` for
   `market_conditions.volatility_index_symbol` (resolve its instrument
   id via `get_indexes` once — this reads whatever the index's last
   print was, which before today's open is that same settled close) and
   classify `volatility_regime` as `"calm"` (below `volatility_calm_max`),
   `"elevated"` (at or above `volatility_elevated_min`), or `"normal"`
   (between the two). Write this as the **first** line of
   `operations/pending/pending_proposals.jsonl`, before any Step 1 candidate lines:
   `{"date": "<today>", "stage": "market_conditions", "market_open": true, "benchmark_symbol": ..., "benchmark_price": ..., "benchmark_ma": ..., "trend": ..., "volatility_index_symbol": ..., "volatility_value": ..., "volatility_regime": ...}`.
   **Informational only** — per `market_conditions.note` in
   `config/strategies/momentum_trade_rules.json`, this reading changes no universe filter, signal
   threshold, or conviction rubric. If `enabled` is `false`, skip this
   sub-step only (the trading-day gate in 2 above always runs
   regardless) and proceed straight to Step 1.

## Step 1 — Build the watchlist

Read `universe.long_watchlist` directly from `config/local/setup.json`
(gitignored, per-deployment — see `config/strategies/momentum_trade_rules.json`'s
`universe.long_watchlist_note` for why) — a fixed array of symbols,
read fresh each run so an edit to the array takes effect immediately,
no watchlist/Robinhood call needed; this list only changes when a
human edits it by hand. Take up to `watchlist_max_candidates`
of it (currently sized to match the array's own length, so this is
normally a no-op cap, not a real filter).

**Supplementary daily-gainers source (not a Robinhood `run_scan` call —
see `universe.supplementary_scan_note`), additive, not a replacement:** `WebFetch` `https://finance.yahoo.com/markets/stocks/gainers/?count=100&offset=0`
(**count=100, not the bare default 25 or a larger count — see the
sizing note below**) with a prompt that pre-filters by `config/local/setup.json`'s
current `universe.min_market_cap_usd` AND `universe.min_avg_daily_volume`
(both read fresh each cycle, substituted into the prompt as real
numbers), asking for explicit **per-ticker, step-by-step reasoning
through both conditions before the final list** — e.g.: "This page
lists stocks with a Market Cap column and an Avg Vol (3-month)
column. For each ticker, evaluate TWO separate conditions: Condition
A = Market Cap >= \$<min_market_cap_usd>. Condition B = Avg Vol
(3-month) >= <min_avg_daily_volume> shares. A ticker must pass BOTH A
AND B to be included — if it fails either one, exclude it, even if it
passes the other. Go through every ticker on the page one at a time
and check both conditions explicitly before deciding. List only the
tickers that pass both conditions, ranked by % gain today, one per
line, ticker only." **Tuned through two real tests before landing on
this exact phrasing:**
- A terser one-shot version ("output ticker,cap,vol on one line, no
  other text, no reasoning shown") was tested first and found
  UNRELIABLE — it correctly enforced the market-cap condition but
  silently let a volume-failing ticker through (FROG, real avg volume
  1.926M, well under a 5M test threshold, included anyway even though
  the market-cap-only version of this filter correctly separates
  market cap from volume).
- The step-by-step version above, which forces the model to show its
  per-ticker reasoning before producing the final list, was re-tested
  against the identical page and correctly excluded both FROG (fails
  volume) and SITM ($12.5B market cap but only 521K avg volume — a
  real example of a large-cap, thin-float name that market-cap alone
  wouldn't catch), leaving only the two tickers that genuinely passed
  both conditions. **Use this step-by-step phrasing, not a terse
  one-liner — the extra verbosity is what makes the two-condition
  filter actually reliable.**
- **Page size tuned to `count=100`**, to get a reasonable number of
  qualifying names on a normal day: the bare 25-row page is dominated by small/micro-caps (daily
  % gainers skew small-cap structurally — large caps rarely move 5%+
  in a day), so on a real test day only ~2 of the 25 passed both
  conditions. Pulling 100 rows via `?count=100&offset=0` instead
  (confirmed the URL parameter works and Yahoo's page supports well
  over 100 rows some days) raised that to 8 on the same real test day
  — spot-checked 5 of the 8 against real `get_equity_fundamentals`
  data and all 5 confirmed genuinely passing both conditions.
  **`count=200` was also tested and found LESS reliable, not more** —
  at that size the same step-by-step prompt incorrectly let both FROG
  and NET back in, the exact two tickers the 100-row pull (and the
  smaller 25-row pull before it) correctly excluded for failing
  volume — the model appears to get measurably less careful checking
  every row once the table grows past roughly 100-150. **Use
  `count=100` specifically — do not raise it further to chase a
  bigger number of candidates; that trades away the reliability this
  whole pre-filter depends on.** 8 (or whatever a given day's real
  count is) is close enough to "10-ish" — a single day's actual
  gainer count varies regardless of page size, and the real
  bottleneck is never this pre-filter's page size, it's genuinely how
  many large-cap, liquid names happen to be moving that day.
- **This remains a best-effort optimization only, NOT a substitute
  for the authoritative `get_equity_fundamentals`-based
  `min_market_cap_usd`/`min_avg_daily_volume` filters later in this
  Step**, which still run in full on whatever this pre-filter lets
  through. The point is purely to cut wasted work:
  `get_equity_fundamentals` caps at 10 symbols per call, so a
  25-candidate list that's mostly going to fail the real filter
  anyway costs 3 batched calls where a pre-filtered handful costs 1.
  An occasional wrongly-included candidate is caught by the real
  filter with no downside; an occasional wrongly-excluded one is a
  rare missed opportunity, not a risk. Parse the response into an
  ordered list of tickers.
- **If the fetch fails outright, or the response doesn't parse into a
  clean list of plausible ticker symbols** (e.g. it's an error page, a
  login wall, or clearly not a ranked gainers list): log `{"stage":
  "screened", "passed_filters": false, "reason": "Yahoo gainers
  WebFetch failed or returned unparseable content this cycle --
  proceeding with zero supplementary candidates, watchlist-sourced
  candidates unaffected"}` and treat this source as empty for the rest
  of this cycle — never halt the whole run over this, same
  graceful-degradation principle used elsewhere in this spec.
- Otherwise, drop any returned symbol already on `long_watchlist`
  (it's already a candidate, not a second one) or already a held
  position (always included regardless, per below). From what's left,
  take up to `universe.supplementary_scan_max_candidates`, preserving
  Yahoo's own ranked order (no re-ranking needed) — and mark each
  `"source": "market_scan"` on its `screened` line (watchlist-sourced
  and held candidates get `"source": "watchlist"`; the label
  `market_scan` is kept as-is for continuity with this field's own
  history even though the actual source changed — it has always meant
  "not from the curated watchlist," never specifically "Robinhood
  scan"). This cap is **separate from and additive to**
  `watchlist_max_candidates` above — gainer results never compete with
  watchlist candidates for the same slots.

**Freestyle digest candidates, also additive:** read
today's `operations/freestyle_ideas/<today's date>.md` if it exists (produced by
the separate Freestyle Research Digest task, scheduled at midnight
Pacific — see that task's own schedule — specifically so it finishes
before this run). Extract the ticker from each
`## #<rank> — <Company Name> (<SYMBOL>)` heading (at most 3 per
day, by that task's own design). Drop any symbol already on the
watchlist/scan list above (not a second candidate) or already a held
position (always included regardless, per below) — mark whatever's
left `"source": "freestyle_digest"` on its `screened` line. This
task's full rigor (universe filters below, the signal
exemption in Step 2, real conviction/risk_flags scoring, Momentum Execution's
existing stop-loss/take-profit/wash-sale machinery) is what decides
whether anything actually gets bought — a freestyle idea gets no
exemption from any of it just for originating here. No cap of
its own beyond the digest's own (at most 3), additive to and never
competing with `watchlist_max_candidates`/`supplementary_scan_max_candidates`
below.

Dedupe the combined (watchlist + capped scan + freestyle digest) list,
filter via `get_equity_fundamentals` against `config/local/setup.json`'s
current `universe.min_market_cap_usd`/`min_avg_daily_volume` AND
`config/strategies/momentum_trade_rules.json`'s current `universe` block
(freestyle-digest candidates get no exemption here — market cap,
volume, penny-stock, leveraged/inverse-ETF, and trend filters all
still apply in full, same bar as every other candidate), and cap the
**watchlist-sourced, non-held** portion at
`universe.watchlist_max_candidates` — the scan's own separate cap above
already bounds its own contribution, so this cap only ever applies to
watchlist candidates.

Pull price history per candidate via `get_equity_historicals`
(`interval="day"`, spanning the last ~300 calendar days — enough to
cover a `trend_filter_lookback_trading_days`-bar moving average plus
buffer for weekends/holidays), fresh every run. **Use the most recent
bar's `close_price` as `current_price` throughout Steps 1–3** — running
at 1am, before today's own open, that bar is yesterday's already-settled
regular-session close, so there is no separate live quote to pull or
reconcile against. This
removes `get_equity_quotes` from this file entirely (previously used
only for `current_price`) — no live-market dependency remains anywhere
in Momentum Scan. This same historicals series is reused in Step 2 for the
60-day price-move signal and in the trend-filter checks just below — no
second historicals call needed for either.

`universe.max_market_cap_usd` is a ceiling, not just a floor — exclude if
market cap exceeds it, regardless of how strong the candidate otherwise
looks. Log as
`"market cap $<X> exceeds universe.max_market_cap_usd ($<threshold>) — excluded per universe filters"`.

`universe.penny_stock_filter_enabled` is a mechanical exclusion, not a
judgment call, active only when true: exclude if current price <
`universe.penny_stock_price_threshold_usd`, regardless of how the stock
is otherwise trading. Log the reason as
`"penny stock (price $<X>, under $<threshold>) — excluded per universe.penny_stock_filter_enabled"`.

`universe.leveraged_etf_filter_enabled`/`universe.inverse_etf_filter_enabled`
are also mechanical, each independently toggleable: when true, exclude if
Step 1's `get_equity_fundamentals` `description` field contains
"leveraged" or "inverse" respectively (case-insensitive substring match)
— fund providers state this directly (e.g. TQQQ: "provides 3x leveraged
exposure...", SQQQ: "provides (-3x) inverse exposure..."), no judgment
about current risk needed. Log the reason as
`"leveraged/inverse ETF (description: \"<matched phrase>\") — excluded per universe.<leveraged_etf_filter_enabled|inverse_etf_filter_enabled>"`.

`universe.trend_filter_lookback_trading_days` is a mechanical downtrend
exclusion, active only when `universe.trend_filter_enabled` is true:
exclude the candidate if `current_price` is below the simple moving
average of its trailing `trend_filter_lookback_trading_days` daily
closes (from the historicals series pulled above), regardless of how
strong the candidate otherwise looks. Log as
`"200-day MA $<X>, current price $<Y> (<Z>% below trend) — excluded per universe.trend_filter_enabled"`.
If fewer than `trend_filter_lookback_trading_days` daily bars are
available (e.g. a recent IPO), skip this specific check for that
candidate rather than excluding or guessing, and log
`"trend filter skipped — fewer than <trend_filter_lookback_trading_days> daily bars available"`.

`universe.medium_trend_filter_lookback_trading_days` is a second,
independent mechanical downtrend exclusion, active only when
`universe.medium_trend_filter_enabled` is true — **but unlike the
200-day filter above, this one uses a buffer zone, not a bare
above/below check.** Exclude the candidate only if `current_price` is
more than `universe.medium_trend_filter_buffer_pct` **below** the
simple moving average of its trailing
`medium_trend_filter_lookback_trading_days` daily closes (from the same
historicals series already pulled above — no second
`get_equity_historicals` call needed): i.e., exclude if
`(moving_avg - current_price) / moving_avg > medium_trend_filter_buffer_pct`.
A candidate within the buffer (a shallow, ordinary pullback) is **not**
excluded here — it stays eligible for a thesis and reaches Momentum Execution's
`pullback_entry_gate`, which is specifically designed to evaluate
entries within a pullback; only a deeper, more sustained downtrend
(beyond the buffer) is excluded outright at this Step 1 stage. This
applies independently of, and in addition to, the `trend_filter_enabled`
check above — a candidate must clear **both** to pass Step 1. Check
`trend_filter_enabled` first; only evaluate this second filter if the
candidate cleared the first one — a candidate already excluded by the
200-day check is excluded regardless of what the 50-day check would
say, so only one `reason` is ever logged per candidate. Log as
`"50-day MA $<X>, current price $<Y> (<Z>% below trend, exceeds medium_trend_filter_buffer_pct of <threshold>%) — excluded per universe.medium_trend_filter_enabled"`.
If fewer than `medium_trend_filter_lookback_trading_days` daily bars are
available, skip this specific check for that candidate rather than
excluding or guessing, and log
`"medium trend filter skipped — fewer than <medium_trend_filter_lookback_trading_days> daily bars available"`.

**Always ensure every held position is in the final list**
(`get_equity_positions`, account_number from `config/local/setup.json`) — if one
already made it through on its own (e.g. it's also on the watchlist),
leave it as-is, don't add a duplicate. `watchlist_max_candidates` is a
cap on **non-held** candidates only: exclude held positions from that
count entirely before checking whether the cap was exceeded, so a held
position can never occupy a slot or cause a non-held candidate to be
dropped. A held position must stay eligible for a fresh thesis
(including `exit_existing`) and never get silently dropped for being
illiquid, small-cap, below either moving-average trend filter, or off
the list. Log as
`"stage": "screened", "passed_filters": true, "reason": "currently held — always included"`
regardless of what the filters would have said.

(This just builds the candidate list — not a risk/stop-loss check; that's
Momentum Execution's job. See Hard stop below.)

## Step 2 — Gather signals

Use the ~210-day price history per candidate already pulled in Step 1
(`get_equity_historicals`) — no second pull needed; take its most recent
60 calendar days' worth of bars for the signal below. Never reuse
`close_60d_ago`, `latest_close`, or any other historicals-derived value
from a prior run's `operations/pending/pending_proposals.jsonl` or `logs/jsonl/momentum/trade_log.jsonl`, even
if today's figure looks unchanged from yesterday's — every number in `signal_check`
must come from this run's own tool call. Whether it's worth a news
search is mechanical, against `config/strategies/momentum_trade_rules.json`'s `signal_thresholds` —
qualifies if it meets **any one** of these three (no extra tool calls
needed):

1. **60-day price move**: `abs(latest_close - close_60d_ago) / close_60d_ago >= signal_thresholds.price_move_60d_pct`.
   **"60 days" = 60 *calendar* days, not trading bars.** Get
   `close_60d_ago` as the earliest bar's `close_price` when
   `get_equity_historicals`'s `start_time` = **this run's own real-world
   date** (the same as Step 0.1's thesis-label date — both are
   "today") minus 60 calendar days — don't pull a longer range and
   count back 60 bars (that drifts to ~85-90 calendar days and
   overstates the move). If less
   than 60 days of history exists (e.g. recent IPO), compute over the
   available window and note it rather than skipping.
2. **Volume spike**: `latest_volume / average_volume_30_days >= signal_thresholds.volume_spike_multiple`
   (both from Step 1's `get_equity_fundamentals` call).
3. **Near a 52-week extreme**: `(high_52_weeks - current_price) / high_52_weeks <= signal_thresholds.pct_from_52wk_extreme`
   **or** `(current_price - low_52_weeks) / low_52_weeks <= signal_thresholds.pct_from_52wk_extreme`
   (`high_52_weeks`/`low_52_weeks` from Step 1's `get_equity_fundamentals`
   call, `current_price` from Step 1's historicals-derived value above).

**Log the raw inputs behind every ratio, not just the ratio** (see
`signal_check` format below) — otherwise it can't be sanity-checked
without re-pulling data.

If none apply, no search/thesis this run — log as `screened`-only.
Qualifying candidates' searches stay within
`cadence.news_search_budget_per_cycle` (per run, not per stock; held
positions draw from their own separate budget above, not this one).

**If more candidates qualify than the budget allows**, prioritize by how
far each one exceeded the specific threshold it tripped — not conviction
or `risk_flags` (those don't exist yet; they're outputs of the search
this budget gates, not inputs to it). Compute a **magnitude score** per
qualifying candidate:
- Price move: `actual_price_move_60d_pct / price_move_60d_pct` (threshold).
- Volume spike: `actual_volume_spike / volume_spike_multiple` (threshold).
- 52-week extreme: `pct_from_52wk_extreme` (threshold) `/ actual_pct_from_52wk_extreme`
  (whichever of the two 52-week-extreme ratios triggered) — inverted,
  since smaller = closer to the extreme = more notable.
If a candidate qualifies under more than one criterion, use its
**highest** score. Process qualifying candidates in descending score
order, spending the budget as you go. Any candidate that would push
spend past `cadence.news_search_budget_per_cycle` is skipped this
cycle — log
`"stage": "screened", "passed_filters": true, "reason": "news search budget exhausted this cycle (<N> of <cadence.news_search_budget_per_cycle> already spent on higher-magnitude signals) — no thesis this run"`.
It remains a normal candidate next cycle, re-screened fresh (no
carryover priority).

**Every qualifying candidate's search — new entry or held position —**
must explicitly check, in addition to whatever catalyst-specific query
satisfied Step 2:
1. Whether any active lawsuit/regulatory investigation naming the
   company has a scheduled ruling, hearing, trial date, or compliance
   deadline in the next ~90 days (the `active_litigation` risk_flags
   criterion below).
2. Whether the company has a confirmed accounting restatement,
   for-cause auditor dismissal/resignation, or an indictment/plea
   involving a current or former executive or employee tied to company
   operations, disclosed within the last 3 years (the
   `governance_history` risk_flags criterion below).
3. First, cheaply, from data already in hand —
   Step 1's `get_equity_fundamentals` `description`/`headquarters_city`/
   `headquarters_state` fields — whether the company reads as
   foreign-domiciled or otherwise concentrated in a single non-US
   country (an ADR, a company headquartered outside the US, or one
   whose own name/description ties it to one country's economy — e.g.
   a Brazilian bank, a national oil company). If so, spend one targeted
   search on whether that country has a scheduled, dated national
   election, referendum, or comparable major political/policy decision
   within the next ~30 days (the `country_event_risk` risk_flags
   criterion below). Skip this search entirely for an ordinary
   US-domiciled company — this is specifically for concentrated
   single-country exposure, not a general macro-calendar check on
   every candidate.
Don't rely on any of these surfacing incidentally from a catalyst-only
search — a stock can carry an open investigation, a past scandal, or
sit in a country heading into a national election indefinitely without
any day's catalyst search happening to mention it.

**Every candidate also gets a mechanical "parabolic move" check** (skip
entirely if `parabolic_move_flag.enabled` is `false`) — no search, no
extra tool call, computed purely from data already pulled in Step 1:
`abs(latest_close - close_1d_ago) / close_1d_ago >=
parabolic_move_flag.move_1d_pct` **and** `latest_volume /
average_volume_30_days >= parabolic_move_flag.volume_spike_multiple`,
where `close_1d_ago` is the second-most-recent daily bar's `close_price`
from Step 1's own `get_equity_historicals` pull (the most recent bar is
`latest_close`) and the volume figures are the same ones already used
for this step's own volume-spike signal test. If both clear, this
candidate carries the `parabolic_move` risk_flags tag (Step 3) —
regardless of whether the news search itself turns up any specific
disclosed raise. This runs for every candidate that gets a thesis, not
just ones that qualified via the volume-spike signal above (a candidate
can clear this on the price-move leg alone, e.g. a 52-week-extreme
qualifier that also happened to gap hard today).

**Exception — held positions always get a fresh thesis**, signal or not.
Run one targeted news search per held position (separate budget from
`cadence.news_search_budget_per_cycle`, bounded by
`max_concurrent_positions`, same pattern as Momentum Execution's Monday weekend-gap
searches) and produce a thesis every run — this is what makes
`exit_existing` reachable, since a slow deterioration with no sharp
signal would otherwise go unnoticed.

**Exception — freestyle-digest candidates also always get a thesis**,
signal or not (same principle as the held-position
exception above but a narrower budget treatment): a `source:
"freestyle_digest"` candidate from Step 1 is exempt from
`signal_thresholds` entirely — the digest's own discretionary research
is what qualifies it for a search, not today's price/volume move. Unlike
held positions, this draws from the **ordinary**
`cadence.news_search_budget_per_cycle` (missing a fresh freestyle idea
for a cycle isn't a risk-management gap the way missing an exit signal
on a held position is), but ranks **ahead of every ordinary non-held
candidate** when the budget is contested, in the digest's own
rank order (`#1` before `#2` before `#3`) — it already cleared a
layer of discretionary curation, so it shouldn't lose out to a
same-day signal-qualifier that hasn't. When researching one, **start
from and cite that day's `operations/freestyle_ideas/<date>.md` write-up for this
symbol** (it already has a dated catalyst, a cited primary source, and
a stated risk/counter-case) rather than researching from scratch —
then independently verify the usual mechanical checks on top
(`active_litigation`/`governance_history`/`parabolic_move` below) and
apply this task's own conviction rubric in full. The digest's own
"Confidence" prose is a useful input, never a substitute for this
step's own high/medium/low scoring — a digest-reported high-confidence
idea with no primary source behind it, or a confirmed catalyst more
than 15 days out, still scores exactly as this rubric says, same as
any other candidate.

## Step 3 — Synthesize thesis

For each flagged candidate, produce the thesis record from `README.md`
(symbol, date, thesis, conviction, invalidation, direction).
- **No price targets.**
- **No forecasting as fact** — "this suggests..." not "this will...".

**`conviction` follows a fixed rubric, not open judgment** — the same
underlying facts must produce the same rating regardless of which day
this runs. Evaluate fresh each run using only what this run's own
research found; never carry forward or average against a prior day's
conviction for the same symbol.

- **`high`** requires **all** of:
  - The catalyst is a specific, already-confirmed, company-disclosed
    event (an earnings result, a signed deal/contract, a completed
    regulatory approval, a disclosed structural risk) — not a rumor,
    analyst opinion, technical pattern, or sector/macro-wide move, and
    not still pending/anticipated (e.g. "ahead of earnings" caps at
    `medium` no matter how bullish/bearish the setup sounds).
  - **For a non-held candidate**, that event is recent — its confirming
    date (earnings date, signing, approval, disclosure) is within the
    last 15 trading days. Older facts can still support a `medium` (they
    haven't expired), but a weeks-old catalyst the market has already
    absorbed can't carry a fresh-money `high`. **Held positions are
    exempt** — a still-valid catalyst can sustain a `high` on an existing
    holding regardless of age.
  - The thesis explicitly names the strongest available counter-evidence
    (a plausible positive if bearish, a plausible negative if bullish)
    and gives a concrete reason it doesn't change the read — silence on
    the counter-case, or listing it without resolving it, doesn't
    qualify. ("...regardless of X" / "even though X" / "even with X" —
    not just piling on more confirming evidence.)
    - The counter-case must be **fundamental or structural** — a
      competitive threat, a demand/margin risk, an execution risk, a
      balance-sheet or liquidity concern, a regulatory/legal exposure.
      **Valuation and price action alone don't qualify** as the sole
      counter-case for `high`: "already up X%," "priced for perfection,"
      "rich multiple," "near its 52-week high," or a stale/split analyst
      rating are not the strongest available counter-evidence. If that is
      genuinely all that can be raised against the thesis, the real bear
      case hasn't been engaged — cap at `medium`.
    - "Analysts raised targets after the print" does not resolve a
      counter-case — sell-side targets following a stock upward aren't
      independent confirmation. Resolve it on the company's own disclosed
      fundamentals.
  - At least one cited source is **primary or wire** — a company filing
    or press release, a regulatory/court document, or a wire service
    (Reuters, AP, Bloomberg, Dow Jones). Aggregator or content-farm
    write-ups (StockStory, StockTitan, Webull, stockanalysis.com, Simply
    Wall St, law-firm blogs, and similar) can support the narrative but
    can't be the sole basis for a `high`. If no primary/wire source for
    the catalyst can be found, cap at `medium`.
  - `risk_flags` is empty (see below).
  - No unresolved binary catalyst (earnings date, court ruling,
    regulatory deadline) falls before this position's next likely
    review that could reverse the read.
- **`low`** applies if **any** of:
  - The thesis itself frames the evidence as mixed, offsetting, or
    unresolved (e.g. "mixed," "offset by," "still isn't fully
    confident," "unpredictable") rather than reaching a clear net read.
  - The move is explained as technical, mechanical, or sentiment-driven
    in a way that discounts its fundamental significance (e.g. "largely
    mechanical," "sentiment-driven rather than a disclosed fundamental
    deterioration").
  - Any `risk_flags` entry is present.
  - The catalyst is macro/sector-wide rather than company-specific
    (e.g. "broad rotation," "sector sentiment").
- **`medium`** is everything else: a real, credible, company-specific
  catalyst exists and doesn't hit a `low` disqualifier, but the catalyst
  is still pending, or multiple contributing factors are listed without
  one clearly resolved as dominant, or no counter-case is explicitly
  engaged and dismissed (a valuation- or price-action-only counter-case
  counts as none here).

**For a held position**, `direction` is `"long"` (still supports holding)
or `"exit_existing"` (no longer does) — never `"avoid"` (that's only for
not-yet-held candidates).

**Include `risk_flags`** for every `direction: "long"` candidate — an
array of zero or more tags from this fixed set, based only on what this
run's sourced research already found (no extra searches):
- `"active_litigation"` — an active lawsuit or regulatory investigation
  naming the company or an executive, with a specific scheduled ruling,
  hearing, trial date, or compliance deadline within the next ~90 days.
  An open-ended investigation or long-running dispute with no scheduled
  next step doesn't qualify on its own (most large companies have one
  of these at any given time) — mention it in the thesis narrative if
  relevant, but don't flag it.
- `"governance_history"` — a confirmed accounting restatement, for-cause
  auditor dismissal/resignation, or an indictment/plea involving a
  current or former executive or employee tied to company operations,
  disclosed within the last 3 years. Must be a completed, sourced event
  (company filing, regulatory action, or named-source reporting) — a
  short-seller report alone, a rumor, or an investigation with no
  confirmed finding yet doesn't qualify on its own (that's
  `active_litigation`'s territory if it has a scheduled next step, or
  just thesis-narrative color otherwise). The point is a track record of
  already-happened failures, not a prediction about an unresolved one.
- `"dilution_risk"` — a completed or pending equity/convertible raise,
  share offering, or ATM program disclosed in the last ~90 days.
- `"parabolic_move"` — the mechanical single-day price-move-and-volume
  check above (Step 2) cleared, independent of whether the news search
  found a specific disclosed raise. A proxy for "this move is violent
  enough, on volume heavy enough, that an opportunistic dilutive
  offering in the days ahead is a real risk regardless of cause." When
  this fires, state the actual 1-day move % and volume multiple in the
  thesis narrative (not just the tag) so the trigger is auditable later.
- `"insolvency_or_liquidity_concern"` — bankruptcy rumor, going-concern
  language, or reliance on an external backer to remain solvent.
- `"leadership_turnover"` — a C-suite departure/replacement in the last
  ~90 days tied to operational or execution problems (not routine
  succession).
- `"country_event_risk"` — validated against a real case: several
  single-country-concentrated holdings were manually de-risked ahead of
  a scheduled national election, and subsequently dropped sharply
  within the week, avoiding real further loss on top of the gain
  already banked by selling early. Nothing in the pipeline was watching
  for that risk at the time; this flag closes that gap. Applies when
  the company's primary revenue/operations are
  concentrated in one non-US country (a foreign-domiciled ADR, or a
  company whose own name/description ties it to one country's economy)
  **and** that country has a scheduled, dated national election,
  referendum, or comparable major political/policy decision within the
  next ~30 days. A routine regulatory-calendar item doesn't qualify —
  this is for an event with a real chance of moving the stock
  meaningfully in either direction (a presidential/parliamentary
  election, independence referendum, major ruling on a sitting
  government, a sovereign-debt/default deadline, and similar). State
  the specific event, its date, and the country in the thesis
  narrative, not just the tag, so the trigger is auditable later — same
  convention as `parabolic_move`. **Deliberately a flag, not an
  automatic sell**: like every other `risk_flags` entry, it caps
  conviction at `low` and feeds Momentum Execution's within-tier tie-break and
  `conviction_trim`, but doesn't force an immediate exit the way a
  stop-loss does — an election's market impact isn't a definable price
  trigger the way a drawdown is, so whether and when to act on it
  stays a judgment call, surfaced clearly rather than decided
  mechanically.
Empty array (`[]`) if none apply. Used by Momentum Execution (Step 7) as the
primary within-tier tie-break, ahead of `pct_below_52wk_high`.

**Include `pct_below_52wk_high`** for every `direction: "long"` candidate:
`(high_52_weeks - current_price) / high_52_weeks` (e.g. `0.15`).
`high_52_weeks` from Step 1's `get_equity_fundamentals` call,
`current_price` from Step 1's historicals-derived value. Used by
Momentum Execution (Step 7) as the secondary within-tier tie-break, after
`risk_flags` — a disclosed "room in the setup" proxy, not a fair-value
calc. Omit for `avoid`/`exit_existing`.

**Also include `current_price` itself** on every `direction: "long"`
thesis line — the exact same Step-1 historicals-derived value just used
above to compute `pct_below_52wk_high`, now additionally persisted onto
the record under its own field name (not just folded into that ratio
and discarded). **Added 2026-12-24, closing a real gap**: this value
was computed every run but never actually written into the `thesis`
JSON line, so it silently went missing from every candidate's record
from 2026-12-18 through 2026-12-24 inclusive. Momentum Execution's
`entry_gate.py` (that task's Step 7) requires it verbatim as
`--thesis-price` for its price-staleness/entry-gap check, for every
buy-side candidate — new entry or top-up alike, not just new ones. With
the field missing, `entry_gate.py` cannot run at all for that candidate
(not a conviction or price rejection — a data-completeness failure),
and it silently blocked every affected new-entry candidate for a week
(PANW, CEG, AVGO, AMD, ANET) before being traced back to this instruction
never having said to write it down. Omit for `avoid`/`exit_existing`,
same as `risk_flags`/`pct_below_52wk_high`.

**Include a `sources` field** listing outlet name + URL for every search
result that informed this thesis (e.g.
`["Reuters: https://...", "Company Q2 press release: https://..."]`) —
this is what makes the reasoning step auditable later instead of just
trusted. Prefer primary sources (company filings/press releases, wire
services like Reuters/AP) and major outlets (Bloomberg, WSJ, CNBC, etc.)
over aggregator/content-farm sites when both turn up in the same search;
if only a lower-tier source is available, use it and cite it rather than
omitting the field. A `high`-conviction thesis additionally requires at
least one primary or wire source (see the `high` rubric): for a confirmed
earnings, deal, or approval catalyst the company's own release or an
8-K/press wire is almost always available — cite it directly rather than a
secondary write-up of it.

## Output

**Overwrite `operations/pending/pending_proposals.jsonl` at the start of this run** — it
should hold only today's candidates; history remains auditable via
`logs/jsonl/momentum/trade_log.jsonl`, which Momentum Execution writes to when acting on a proposal.
Both files are gitignored — this repo is meant to be shared across
more than one person's own account/deployment, so per-account pending/log
state stays local-only on each machine; never commit or push either.

Every line needs a real `"timestamp"` (`HH:mm:ss`, e.g. via
`TZ='America/Chicago' date +'%H:%M:%S'` — never guessed) alongside
`"date"` (today's date, per Step 0.1 — this run happens in the early
morning of the trading day itself, so "today" here is unambiguous:
the same calendar day every line describes).
Time-of-day only, no date prefix. For human readability only — never
used for idempotency or other logic.

Write:
- One `"stage": "screened"` line per candidate (`passed_filters`,
  `source` (`"watchlist"` or `"market_scan"`), `avg_volume`,
  `market_cap`, `reason` if rejected — shape matches
  `config/templates/momentum_trade_log_template.jsonl`), plus `"signal_check"` noting which Step 2
  threshold(s) triggered, **each ratio paired with its raw inputs**
  (examples below) so the arithmetic is checkable — raw numbers must be
  this run's actual pulled values, never back-computed to fit a
  percentage:
  - `"price_move_60d: 0.2925 (close_60d_ago: 424.10 -> latest_close: 548.13)"`
  - `"volume_spike: 2.3x (latest_volume: 68000000 / avg_volume_30d: 29421634)"`
  - `"near_52wk_high: 0.02 (current_price: 314.86 / high_52_weeks: 321.00)"`
  - `"none"` if it didn't qualify for a thesis this run — no raw values
    needed in that case.
- One `"stage": "thesis"` line per flagged candidate (shape matches
  `config/templates/momentum_trade_log_template.jsonl`), plus `pct_below_52wk_high` for `long`
  candidates (Step 3).

Do not touch `logs/jsonl/momentum/trade_log.jsonl` — reserved for Steps 4–9 (Momentum Execution), which
reads `operations/pending/pending_proposals.jsonl` separately.

**After all `screened`/`thesis` lines, append one `"stage": "summary"`
line per decision bucket** (to `operations/pending/pending_proposals.jsonl`) — a plain
symbol list per bucket for at-a-glance readability. Momentum Execution only reads
`"stage": "thesis"` entries, so these are inert to it. Always all five
buckets, in order, even if empty:

```json
{"date": "YYYY-MM-DD", "timestamp": "HH:mm:ss", "stage": "summary", "decision": "rejected", "symbols": ["AMC", "ADDYY"]}
{"date": "YYYY-MM-DD", "timestamp": "HH:mm:ss", "stage": "summary", "decision": "no_signal", "symbols": ["TSLA", "NVDA", "..."]}
{"date": "YYYY-MM-DD", "timestamp": "HH:mm:ss", "stage": "summary", "decision": "avoid", "symbols": ["SPCX", "LCID", "..."]}
{"date": "YYYY-MM-DD", "timestamp": "HH:mm:ss", "stage": "summary", "decision": "long", "symbols": ["AAPL (medium)", "AMD (high)", "..."]}
{"date": "YYYY-MM-DD", "timestamp": "HH:mm:ss", "stage": "summary", "decision": "exit_existing", "symbols": []}
```

`rejected` = failed universe filter. `no_signal` = passed filters, no
Step 2 signal/thesis. `avoid`/`long`/`exit_existing` = matches the
thesis's `direction`. Plain symbol lists throughout, except `long`
appends each symbol's own thesis `conviction` as `"<symbol>
(<conviction>)"` — the one bucket where it drives sizing; the others
carry a conviction too, it's just not decision-relevant there. No other
reason/detail fields — a quick-glance list, not a substitute for the
thesis lines.

## Hard stop

Do not call `review_equity_order`, `place_equity_order`, or any
cancel/order tool, or check `execution.mode`. `get_equity_positions` is
for Step 1's candidate list only — no stop-loss/drawdown computation
here; all risk enforcement is Momentum Execution's job.
