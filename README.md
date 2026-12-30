# RENWAY AI LAB

> **Your Money, Your Decision**
> 1. You pick the stock watchlist — nothing trades a symbol you haven't
>    put in `universe.long_watchlist` yourself (plus whatever positions
>    you already hold and whatever supplementary candidates your own
>    config allows in).
> 2. Only you can turn on live trading — every deployment starts in
>    `dry_run`, and only a human flipping `execution.mode` by hand in
>    your own config file can make either sleeve place a real order.
> 3. All your data stays on your own computer, and any reports go only
>    to you — trade logs, proposals, and reports are gitignored by
>    default and never leave your own machine/repo; this template
>    sends nothing to any third party.

An AI trading system built to run cheap and fully on its own, trading
real orders on [Robinhood](https://robinhood.com) using its
[Agentic Trading MCP server](https://robinhood.com/us/en/agentic-trading/).
As of January 1, 2027, this configuration runs **two independent
strategies in the same account** — a research-driven **momentum**
sleeve and a mechanical, technical **swing** sleeve — plus a
lightweight shared safety net that re-checks both sleeves' open
positions between their full cycles. Once set up,
it runs unattended on its own schedule every weekday, no manual
triggering needed, and the actual safety mechanism is mechanical,
auditable risk rules, not the model's judgment. A handful of short
scheduled Claude Code sessions a day screen stocks, write out their
reasoning (or run a purely mechanical signal check), and — only under a
narrow, explicit gate — place real trades, without a team of
specialized sub-agents burning tokens on every decision. Because each
cycle is one lean session instead of a multi-agent pipeline, this runs
comfortably on a Claude Pro subscription (as low as $200/year on the
annual plan), no Claude Max or metered API spend required.

This is a template/framework extracted from a real, live deployment.
Adapt it, don't just run it blind — read "What this does and doesn't
solve" below before pointing it at real money.

> **Download:** [`renway-ai-lab-trader.zip`](https://s3.us-east-1.amazonaws.com/lab.renwayai.beta/trader/renway-ai-lab-trader.zip) — a packaged snapshot
> of this repo, if you'd rather not use `git`. It contains the code,
> config templates, and task specs only; no trading data, logs, or
> credentials. This is a **temporary early-access link** and may move
> or go away — for anything long-lived, clone the repo instead so
> `git pull` keeps you up to date.

> If you build on this, a star, a fork, or a link back to this repo is
> always appreciated. Contributions — a new strategy sleeve, a fix, or
> any other improvement — are welcome via pull request, and any
> feedback is appreciated too. See
> [`CONTRIBUTING.md`](CONTRIBUTING.md) for the ground rules and a
> walkthrough of adding your own strategy sleeve.
>
> Running this yourself, or helping a friend or family member set it
> up? Sharing it — an installation guide, your own results, even a
> livestream of it trading — on social media or anywhere else is
> genuinely welcome and appreciated. The only ask: mention **Renway AI
> Lab** and link back to this project.

## Requirements

- A [Robinhood](https://robinhood.com) account with
  [Agentic Trading](https://robinhood.com/us/en/agentic-trading/) enabled,
  connected via Robinhood's own MCP server.
- [Claude Code](https://claude.com/claude-code), on a Pro subscription or
  higher.
- A GitHub account, to host your own copy of this repo — only needed
  for the cloud-hosted deployment (see "How it works" below for the
  cloud vs. local tradeoff).
- **macOS or Windows**, if you're running it on your own machine rather
  than as a cloud routine. Both are first-class and kept at parity:
  `scripts/shell/*.sh` driven by `launchd` on macOS,
  `scripts/windows/*.ps1` driven by Task Scheduler on Windows, each
  with a one-command installer (`install_tasks.sh` /
  `install_tasks.ps1`). The two sets of launchers mirror each other
  1:1 — see "Running it" below. The launchers locate the `claude` CLI
  themselves (`scripts/shell/find_claude.sh` /
  `scripts/windows/find_claude.ps1`, overridable with a `CLAUDE_BIN`
  environment variable), so no path needs hand-editing wherever it's
  installed. Linux isn't packaged or tested, but the only known blocker
  is BSD `date -v` in `weekly_report_run.sh`; replace the plists with
  `cron` entries and that one call, and the rest is portable `bash` —
  a small, welcome PR if you do it.

## How it works

Both sleeves — and the shared Monitor safety net — are just **Claude
Code sessions following a self-contained spec file in `tasks/`**, on a
schedule, against the same live Robinhood account. There's no
orchestrator process and no shared runtime state between sessions
beyond what's on disk: each session reads the current config/logs
fresh, does its job, and writes the result back before exiting.

```mermaid
graph TD
    RH[Robinhood MCP]

    MS["Momentum Scan<br/>(screen + thesis, no orders)"]
    PP[operations/pending/pending_proposals.jsonl]
    ME["Momentum Execution<br/>(re-verify, risk, orders)"]
    SW["Swing cycle<br/>(scan + risk + orders, one pass)"]
    MON["Monitor<br/>(sell-only safety net, both sleeves)"]

    RRM[config/strategies/momentum_trade_rules.json]
    RRS[config/strategies/swing_trade_rules.json]
    SCR["scripts/python/*.py<br/>(deterministic risk math)"]

    MS -- thesis --> PP --> ME
    RH <--> MS
    RH <--> ME
    RH <--> SW
    RH <--> MON

    RRM --> SCR
    RRS --> SCR
    SCR --> ME
    SCR --> SW
    SCR --> MON

    ME -- logged --> LM[logs/jsonl/momentum/trade_log.jsonl]
    SW -- logged --> LS[logs/jsonl/swing/trade_log_swing.jsonl]
    MON -- logged --> LM
    MON -- logged --> LS
```

What's shared across both sleeves, so they behave as one coherent
system rather than two scripts that happen to trade the same account:

- **One conviction/position-sizing table** (`position_sizing.conviction_pct`
  in `config/strategies/momentum_trade_rules.json`, the single canonical
  copy swing also reads) — both sleeves size a `high`/`medium`/`low`
  conviction entry as the same percent of the account, even though they
  arrive at "conviction" completely differently (see below).
- **The same per-position cap and loss-limit basis** — every position in
  either sleeve is capped at the same percent of the account, computed
  against the account's real, live `total_value`, not a frozen starting
  balance.
- **A cross-sleeve wash-sale guard and same-day sell lock** — a loss
  realized by one sleeve can block the other sleeve's buy in the same
  symbol, and a same-day sell by one sleeve is visible to the other
  before it opens a new position, so the two sleeves can't quietly
  create a wash-sale or a duplicate-exposure problem by not talking to
  each other.
- **A shared symbol blacklist and account-wide loss-limit halt**
  (`operations/blacklist/symbol_blacklist.json`,
  `loss_limits.daily_loss_limit_pct_of_account`/`weekly_loss_limit_pct_of_account`)
  that pause entries across both sleeves, not just one.

**Cloud vs. local — the real tradeoff.** Every task below can run
either as a Claude Code cloud-scheduled routine or via a local
scheduler (macOS `launchd`, Windows Task Scheduler) invoking the
`claude` CLI. A cloud routine runs independent of any machine being
on — the actual point of "fully automated" — but each invocation is a
separate, ephemeral environment with no shared local disk, so state
that needs to survive between runs (`operations/pending/pending_proposals.jsonl`,
both trade logs) has to round-trip through a `git commit`/`push` at
the end of one run and a fresh clone at the start of the next. A local
scheduler has the opposite shape: it only runs while that machine is
on, but since the same machine runs every cycle, state just lives on
local disk — no git round-trip needed, and (per this template's
`.gitignore`) no per-account trading data ever needs to touch the
repo at all. This project's own live deployment uses the local-scheduler
path for exactly that reason — see `scripts/shell/*.sh` /
`scripts/windows/*.ps1` and "Running it" below.

## The two strategies

| | **Momentum** | **Swing** |
|---|---|---|
| Entry logic | News-backed thesis, researched by the model | Purely mechanical breakout-pullback / breakdown-bounce signal |
| Conviction | Qualitative (`high`/`medium`/`low`), graded against a fixed rubric so the same facts give the same rating | Quantitative: how far the signal cleared its own threshold (`best_margin_ratio`), bucketed into the same `high`/`medium`/`low` tiers |
| Cycle shape | Split in two: screen-and-thesis, then separately re-verify-and-execute | One combined cycle: scan, risk checks, and execution together |
| Target holding period | Open-ended — exits on stop-loss, take-profit, or rotation, no fixed cap | 1–5 trading days, hard-capped at `time_exit.max_holding_trading_days`/`max_holding_calendar_days` |
| Spec | `tasks/MOMENTUM_SCAN_TASK.md` + `tasks/MOMENTUM_EXECUTION_TASK.md` | `tasks/SWING_TASK.md` |
| Config | `config/strategies/momentum_trade_rules.json` | `config/strategies/swing_trade_rules.json` |
| Log | `logs/jsonl/momentum/trade_log.jsonl` | `logs/jsonl/swing/trade_log_swing.jsonl` |

Both sleeves share the stop-loss/take-profit math (`scripts/python/stop_loss.py`,
`take_profit.py`) and the sizing math (`position_sizing.py`) — a
volatility-scaled stop (sample stdev of daily returns, clamped to a
configured band, tightening once a take-profit tier fires or a
"profit trail" activates) and conviction-scaled tiered partial
take-profits, cascading correctly when a single cycle's gain jumps past
more than one not-yet-fired tier at once. What differs is how each
sleeve decides *what* to buy and *how long* to hold it.

### Momentum — research-driven thesis

A candidate only gets researched if it clears a **signal gate** first
— a 60-day price move, a volume spike, or proximity to its 52-week
high/low — so the model isn't running a news search on every ticker in
the universe every cycle. For anything that clears it, the model runs
a real news search and writes a thesis: `direction` (`long`/`avoid`/
`exit_existing`), `conviction`, `risk_flags`, and how far below the
52-week high it sits. That's the only judgment call in the whole
pipeline — everything downstream of it is a deterministic script:

- **Buy gate** (`entry_gate.py`) blocks a candidate still on the
  blacklist, that gapped too far above its thesis price, that's
  extended too far above its own 20-day average, or that's under a
  wash-sale or sell-re-entry lock.
- **Rank** (`rank_candidates.py`) by conviction, then fewer risk flags,
  then furthest below the 52-week high — new entries and top-ups
  compete on one list.
- **Size** (`position_sizing.py`) at the candidate's conviction-tier
  percent of the account, in ranked order, until the concurrency limit
  or cash-buffer floor is hit.
- **Rotation**, unique to this sleeve: a position held at least
  `rotation.min_holding_trading_days_before_rotation` trading days with
  almost no unrealized gain (≤ `max_unrealized_gain_pct_for_rotation`)
  can be swapped out for a higher-conviction candidate, instead of
  tying up a slot indefinitely waiting for a thesis to play out.
- **Conviction-trim**, also unique here: a held position that rates
  `low` conviction for `min_low_conviction_cycles` consecutive cycles
  *and* sits meaningfully overweight its own target size gets
  mechanically trimmed back toward target — conviction decay has a
  real consequence even without a stop-loss firing.
- **52-week-high exit**: once per holding period, a position within a
  couple percent of its trailing 252-trading-day high sells half of
  whatever's left after that cycle's gain tiers, banking the spike
  rather than riding it blind.

Screening (Momentum Scan) and execution (Momentum Execution) are
deliberately two separate sessions on two separate schedules — the
thesis is written from the prior close, and the actual order checks a
fresh opening price the next trading session, rather than trading on a
stale overnight price.

**Freestyle Digest** is a separate, informational-only research pass
(`tasks/FREESTYLE_DIGEST_TASK.md`, midnight PT, finishing just before
Momentum Scan's 1:00am run) that feeds this sleeve rather than trading
on its own. It has no order-placement authority at all — it never
touches `review_equity_order`/`place_equity_order`/any cancellation
tool, and never reads or writes either sleeve's config or trade log.
Each run researches and writes up to three ranked ideas to
`operations/freestyle_ideas/<date>.md`; Momentum Scan's Step 1 reads
that file and pulls each ticker in as an additional candidate
(`"source": "freestyle_digest"`), additive to the watchlist and
supplementary-scan candidates, never competing with them for a slot.
Critically, a freestyle idea gets **no exemption** once it's in: it
still has to clear the same universe filters, the same signal gate,
and the same conviction/risk-flag thesis scoring as every other
candidate, and any resulting position is governed by the exact same
stop-loss/take-profit/wash-sale machinery as a watchlist-sourced one.
This replaced an earlier manual workflow where a human read the digest
and hand-tracked ideas in a separate, less-rigorous paper book — now
this sleeve's own full rigor is what decides whether a freestyle idea
ever actually gets bought, not a human copying a symbol over by hand.

### Swing — mechanical breakout-pullback

No news search, no thesis, no qualitative judgment anywhere in this
sleeve — entries are driven entirely by `scripts/python/breakout_pullback.py`,
and conviction is a number, not a rating. The sequence per candidate:

1. **Flag**, not buy, when a price move *and* a volume spike confirm
   together in the same cycle — either direction:
   - **Up breakout**: price has spiked up on volume. The position being
     built is still a long — this flags the spike as a candidate to buy
     *on its way back down*, not at the top.
   - **Down breakdown**: price has dropped hard on volume. This flags
     the decline as a candidate to buy a confirmed bounce off it, on the
     theory that heavy, climactic selling volume tends to dry up once
     price reaches a bottom-like level — the same "volume calms after
     the frenzy" dynamic as an up breakout, just mirrored.
2. **Track the retracement — the "never chase the extreme" rule.**
   Every cycle after flagging, the script updates the running extreme
   since flagging (the HIGH for an up breakout, the LOW for a down
   breakdown) and computes how far price has moved back *toward* the
   pre-move baseline, as a fraction of the total move — a small move
   gets a shallow entry zone, a big move gets a deep one, both landing
   near a standard 38.2%–61.8% technical retracement band
   (`breakout_pullback.min_retracement_pct`/`max_retracement_pct`). This
   sleeve never buys the spike or the crash itself: an up breakout is
   only bought after it has given back 38–62% of its gain, and a down
   breakdown is only bought after it has recovered 38–62% of its loss —
   the entry is always in the *middle* of the retracement, never at the
   high, and never by chasing price further in the direction it already
   moved.
3. **Two more conditions have to hold in the same cycle before entry,
   on top of being in that retracement zone — both equally mechanical:**
   - **Price has to be stable, not still falling.** The literal check
     (`current_price > prior_close`) is identical for both directions,
     because the position entered is always a long: for an up breakout
     it confirms the pullback itself has ended and price is turning
     back toward the original move; for a down breakdown it confirms
     the bounce is genuinely underway, not a one-tick dead-cat blip.
   - **Volume has to be back to normal, not still elevated.** Entry is
     blocked while `current_volume` is still above
     `volume_calm_multiple × avg_volume_30d` — a candidate sitting
     exactly in the retracement band on panicky, still-elevated volume
     is not a confirmed setup yet, just a ticker in motion.
4. **Conviction filter** (`conviction_filter.py`) — two independent
   checks, both must pass: the signal has to have cleared its own
   threshold by a real margin (`required_margin_multiplier`, not just
   barely crossed it), and the symbol's own historical volatility has
   to plausibly reach the take-profit target within the holding window
   at all (a sqrt-of-time volatility-vs-target feasibility check). Fail
   either one and the candidate sits idle rather than forcing a
   low-conviction trade.
5. **Mechanical time-exit** (`time_exit.py`) — always fires when the
   holding-period cap is hit, regardless of P&L, same principle as a
   stop-loss: a good setup doesn't cancel a time-based exit. The one
   exception: a position that has already banked at least one
   take-profit tier this holding period is exempt, since the point of
   the cap is to stop capital sitting idle in a setup that never played
   out, not to force out a position that's already working.

This sleeve's take-profit tiers are set *lower* than momentum's (8%/15%/25%
vs. momentum's 12%/25%/50%) on purpose — the much shorter holding window
means the operator wants gains banked and a slot freed sooner, rather
than tying up a limited slot waiting for a bigger move that the
time-exit may force out at breakeven anyway. Because scan, risk
checks, and execution all happen in one ~30-minute cycle (no
separate screen-then-verify handoff the way momentum has), swing runs
more frequently through the trading day, plus a watchlist-only pass
near the close to catch late-session volume surges the two full cycles
would otherwise miss entirely.

### Monitor — the shared safety net

Monitor is a pure risk-management task — it never screens, scans, or
sizes anything, and it holds no opinion about whether a position is a
good idea. Its only job is to check whether an already-open position
in *either* sleeve has hit a mechanical, price-reactive exit (stop-loss,
take-profit, swing's time-exit) and act if so, never opening a new
position, topping one up, or rotating. That narrow scope is a direct
expression of this whole system's core risk principle: **cut losses
short is the first priority, ahead of letting any single position's
story play out.** A stop-loss is unconditional and unopinionated on
purpose — it fires on the drawdown number alone, regardless of
conviction, thesis, or how close a bounce might look, because keeping
the capital is worth more than any one position's upside. Take-profit
and time-exit sit on the other side of the same principle — "let
profits run, cut losses short" — which is why they're allowed to be
more forgiving (a position that's already banked a gain is exempt from
swing's time-exit, and partial take-profit tiers bank gains in slices
rather than forcing a full exit) in a way a stop-loss never is.

Both sleeves' full cycles only run twice a day — a full cycle (scan,
signal checks, sizing, rotation) is expensive enough in tokens that
running it more often risks session-usage limits. That leaves a gap: a
position can run up and give the whole move back, or keep drawing down,
between two full cycles. Monitor closes that gap cheaply, firing
roughly hourly so a stop-loss or take-profit never has to wait for the
next full cycle to fire. It's self-contained by design: its own spec
inlines every mechanical step it needs rather than opening either
sleeve's full spec, because reading those for a handful of checks was
measured burning millions of tokens on a single quiet tick.

## See it in action

**Momentum** — a real cycle's recap (`logs/md/momentum/trade_log_recent.md`,
regenerated every run, symbols genericized):

> **2026-07-09**
>
> **Loss limit**: OK — daily 0.0%, weekly -2.1%, within -5%/-10% limits.
>
> **Held positions** (stop-loss / take-profit):
> - EXAMPLE — stop 7.00% (vol-scaled), drawdown -2.3% — holding
>
> **New-entry candidates considered**: OTHER, ANOTHER
> - OTHER — approved: medium conviction, $60.00 (12% of account)
> - ANOTHER — rejected: max_concurrent_positions already filled this cycle
>
> **Orders placed**: OTHER — buy $60.00 (dry_run)

**Swing** — the same cycle shape, but every line is a number, not a
rating (symbols genericized):

> **2026-07-09**
>
> **EXAMPLE** — flagged 2026-07-07 (breakout), retracement 48.2% of the
> move — within entry zone — conviction_filter: margin 2.6x (required
> 2.0x) ✓, volatility/target ratio 1.4 (required 1.1) ✓ — **entered**,
> medium conviction (margin bucket), $38.40 (8% of account)
>
> **OTHER** — held since 2026-07-05, day 3 of 10 — stop 6.50%
> (vol-scaled), drawdown -1.1% — holding
>
> **ANOTHER** — signal margin 1.3x, below required 2.0x — sit idle, not
> treated as noise-free enough to trade

No JSON parsing required to see what either sleeve did and why. Full
field-level examples are further down in Example output.

## What this does and doesn't solve

- It gives you a structured, auditable version of "let an LLM screen
  and reason about trades" (momentum) alongside a purely mechanical,
  rules-only strategy (swing) — instead of either being an opaque
  black box.
- It does **not** make LLM-driven stock picking more likely to beat a
  simple index fund — there's no established track record for that,
  and this can't backtest momentum's reasoning step honestly
  (news-based reasoning can't be validated against historical data the
  model may already know the outcome of).
- Swing's mechanical signals sidestep that specific problem — there's
  no reasoning to second-guess — but trade a different one: its
  thresholds and tier cutoffs (retracement bands, margin-ratio
  conviction buckets, take-profit tiers) are calibrated against a
  handful of real trades, not a rigorous backtest. Treat them as a
  first pass, not a validated edge.
- The risk rules are the actual safety mechanism in both sleeves, not
  the reasoning quality or the signal's cleverness. Treat loosening
  them — in either `config/strategies/*.json` file — as the
  highest-risk change you can make to this system.
- This is a template extracted from a real deployment trading a small
  personal account, shared for others to learn from or adapt. It is
  genuinely not financial advice, and running it against real money is
  entirely your own decision and risk.

## First-time setup

**Get your own copy first:**

- **Cloud-hosted scheduled sessions**: need a repo you actually
  control, since each ephemeral run hands state to the next one via
  `git` — see the cloud-vs-local caveat under "Running it" below;
  `logs/`/`operations/`/`reports/` are gitignored by default in this
  template, so you'll need to un-ignore the specific files each task
  needs to round-trip (e.g. `operations/pending/pending_proposals.jsonl`,
  `logs/jsonl/momentum/trade_log.jsonl`, `logs/jsonl/swing/trade_log_swing.jsonl`)
  in your own copy for this path to actually work.
  - **Running this against your own account**: click **"Use this
    template"** (top of this repo's GitHub page) and make the result
    **private** — it'll accumulate real trading data once running, if
    you've re-tracked those files per the note above.
  - **Building a public variant**, not running your own account:
    **Fork** it — keeps a link back here and an easy "Sync fork" button
    for updates.
- **Running locally (recommended)**: skip this — just clone or
  [download the zip](https://s3.us-east-1.amazonaws.com/lab.renwayai.beta/trader/renway-ai-lab-trader.zip); state lives on local disk, gitignored by default,
  but your machine needs to be on and available at each scheduled run
  time.

1. Robinhood's [Agentic Trading](https://robinhood.com/us/en/agentic-trading/)
   requires a separate, dedicated account — distinct from your regular
   investing account, and restricted to only the funds you put in it.
   See that page to open one, and
   [Onboarding an external agent](https://robinhood.com/us/en/support/articles/onboarding-an-external-agent/)
   for the actual steps to connect its MCP server to Claude Code (or to
   your routine's MCP connections). Nothing below works without this:
   every tool call in every `tasks/*.md` spec (quotes, positions,
   orders, etc.) goes through it.
2. Copy `config/local/setup.json.example` to `config/local/setup.json`
   (gitignored — never committed, since it holds your personal account
   details) and fill in:

   - `account_number` — your Robinhood Agentic Trading account number
     (the dedicated account from step 1, not your regular investing
     account).
   - `TZ` — the IANA timezone (e.g. `America/New_York`,
     `America/Chicago`, `Europe/London`) used for report dates and
     closing-timestamp lines in the daily/weekly reports, VIX watcher,
     and freestyle digest. Defaults to `America/Los_Angeles`, since
     that's what this repo's own deployment and `config/plist/`
     fire times were built around. Changing it only affects what
     those reports/timestamps read as — it does **not** retime the
     scheduled tasks themselves (`config/plist/*.plist` on macOS,
     `scripts/windows/install_tasks.ps1` on Windows), which always
     fire by this machine's own local clock; see
     `scripts/windows/README.md`'s timezone note if you're on Windows
     and want those retimed too.
   - `starting_capital_usd` — your real net deposits into that
     account so far (deposits minus withdrawals). Kept for reference
     and one precondition check; not the basis loss limits are
     computed against (that's the account's live `total_value`).
   - `universe.long_watchlist` — your own picks, as a plain array of
     symbols, no Robinhood watchlist needed. Shared by both sleeves.
     Recommend keeping it under 25 symbols or so — every entry gets
     pulled and filtered every cycle, and a long watchlist costs real
     tokens for little benefit once `universe.min_avg_daily_volume`/
     `min_market_cap_usd` have already narrowed the field.
   - `universe.min_avg_daily_volume`/`min_market_cap_usd` — the
     liquidity/size floor applied to your watchlist and to
     supplementary candidates, shared by both sleeves. The example
     values are illustrative, not a recommendation.
   - `wash_sale_avoidance.linked_accounts` — every Robinhood account
     number you personally control, not just this one — the IRS
     wash-sale rule applies per taxpayer across ALL accounts. If this
     is genuinely the only account you trade in, a single-entry list
     (just this account's number) is enough.

   Review every other threshold in **both**
   `config/strategies/momentum_trade_rules.json` and
   `config/strategies/swing_trade_rules.json` too — the defaults there
   are illustrative, not a recommendation, and the two files are
   independent of each other except for the shared tables noted in
   "How it works" above.
3. Supplementary candidates (names outside your fixed watchlist) come
   from Yahoo Finance's own daily top-gainers page via `WebFetch`, no
   setup needed — see `tasks/MOMENTUM_SCAN_TASK.md` Step 1 for the exact
   fetch/extraction/fallback procedure. Adjust
   `universe.supplementary_scan_max_candidates` (momentum) or the
   equivalent swing field if you want more or fewer of them considered
   each cycle.
4. Leave `wash_sale_avoidance.enabled: true` (in **both** config files)
   unless you specifically want buys never blocked on wash-sale grounds.
5. Optional: to permanently exclude a symbol from new entries in
   **either** sleeve (e.g. one you never want bought regardless of
   signal strength), add it to `operations/blacklist/symbol_blacklist.json`
   (gitignored, create it if it doesn't exist yet):
   ```json
   {
     "symbols": [
       {"symbol": "MSTR", "added_date": "2026-01-01", "reason": "why you're excluding it"}
     ]
   }
   ```
   Doesn't affect a symbol you already hold — exiting an existing
   position is still a separate, manual decision.
6. Keep `execution.mode` set to `"dry_run"` **in both files** — they're
   independent switches. New deployments start here and stay there for
   a minimum number of cycles (`dry_run_min_cycles_before_live`, set
   independently per sleeve) before a live order is even possible, so
   you can watch each sleeve screen and reason before it touches real
   money — don't shortcut this.
7. After each cycle, read `logs/jsonl/momentum/trade_log.jsonl` and
   `logs/jsonl/swing/trade_log_swing.jsonl` yourself. Look specifically
   at rejected candidates and stop-loss triggers, not just the trades
   that "worked" — that's where you'll see if momentum's reasoning step
   is actually sound (or just getting lucky with an uptrend), and
   whether swing's mechanical thresholds are well-calibrated for the
   symbols you've chosen.
8. Only you can flip either file's `execution.mode` to `"live"` — the
   agent is explicitly barred from ever changing this itself, and
   refuses to place live orders while `dry_run`. Do it yourself, by
   hand, after you've reviewed enough dry-run cycles of that sleeve to
   trust its output, and don't feel obligated to go live on both
   sleeves at the same time.
9. Optional: to get the daily/weekly report emailed to you instead of
   just written to `reports/`, copy `config/local/email.env.example`
   to `config/local/email.env` (gitignored, same as `setup.json`) and
   fill in `SMTP_USER`/`SMTP_APP_PASSWORD` (a Gmail address + an
   [App Password](https://myaccount.google.com/apppasswords), not your
   normal password — any other SMTP provider works too, just adjust
   `SMTP_HOST`/`SMTP_PORT`) and `REPORT_TO_EMAIL`. Entirely optional —
   if `config/local/email.env` doesn't exist, `daily_report_run.sh`/
   `weekly_report_run.sh` just skip the email step and leave the
   report file in place.

## Running it

Every task below is its own short Claude Code session, on its own
schedule, following a self-contained spec. The two real-money sleeves
and the shared safety net are the ones that place orders; everything
else is scanning, reporting, or housekeeping.

| Task | Spec / script | Suggested Cadence (PT, weekdays) | Places orders? |
|---|---|---|---|
| Freestyle Digest | `tasks/FREESTYLE_DIGEST_TASK.md` | midnight | No — informational research only, feeds Momentum Scan |
| Momentum Scan | `tasks/MOMENTUM_SCAN_TASK.md` | 1:00am | No — thesis only |
| Momentum Execution | `tasks/MOMENTUM_EXECUTION_TASK.md` | 6:50am, 12:15pm | Yes, under its live-order gate |
| Swing | `tasks/SWING_TASK.md` | 7:20am, 11:50am | Yes, under its own live-order gate |
| Monitor | `tasks/MONITOR_TASK.md` | 6:40am, 12:40pm | Yes — sells only, both sleeves |
| Swing watchlist-only | `scripts/shell/swing_watchlist_run.sh` | 5:00pm | No — flags late-session breakouts for tomorrow |
| Market warmup | `scripts/shell/market_warmup_cron_run.sh` | 5:30am | No — just anchors the day's Claude usage session window |
| VIX watch | `scripts/shell/vix_watch_run.sh` | every 30 min, 6:30am–1:00pm | No — pure Python, maintains volatility-opportunism state only |
| Daily report | `scripts/shell/daily_report_run.sh` | 1:15pm | No — combined performance recap, emailed |
| Weekly report | `scripts/shell/weekly_report_run.sh` | Friday 1:30pm | No — weekly rollup vs. SPY/QQQ |
| Archive | `scripts/shell/archive_cron_run.sh` | Sunday 3:00am | No — pure Python, trims stale log entries |

All times above are Pacific (`America/Los_Angeles`) — this project's
own deployment runs on that timezone, and every launcher/task file was
written assuming it. Running on a machine in a different timezone?
Don't hand-retime these yourself — a schedule change here touches
`config/plist/`, `scripts/shell/`/`scripts/windows/*.ps1`, and the
`TZ=...`/market-hours logic baked into several task files all at once,
and a flat hour offset isn't even correct once the two zones' DST
transitions fall on different dates. Ask your own local Claude Code
client to retime the whole schedule for you instead — point it at your
copy of this repo and have it work through every file consistently,
reviewed as a diff before you apply it, the same way every other
schedule change in this repo's history has been made.

Two ways to actually fire these on schedule:

- **Claude Code's own scheduled cloud routines.** One routine per task
  above that needs a Claude Code session (not the pure-Python ones),
  pointed at **your copy** from First-time setup, not this repo. Runs
  independent of any machine being on. **Caveat (see "How it works"
  above):** each routine invocation is a separate ephemeral
  environment with no shared local disk, so this pattern needs the
  relevant state files to round-trip through `git` between runs —
  which conflicts with this repo gitignoring per-account state by
  default. Only use this against a copy that is **not** shared with
  anyone else's deployment (fork it privately, or re-track just the
  files each task needs in your own copy's `.gitignore`). If you're
  sharing a repo with another person's account, use the local-scheduler
  alternative instead.
- **A local scheduler** (macOS `launchd`, Windows Task Scheduler, cron,
  etc.) invoking the Claude Code CLI against your copy on the schedules
  above. Works, but only while that machine is running. This is what
  this project's own live deployment actually uses:
  - **macOS**: `scripts/shell/*_run.sh` are the exact launchers in
    production, each with its real prompt and budget baked in — run
    `scripts/shell/install_tasks.sh` once to install every
    `config/plist/lab.renwayai.*.plist` as a `launchd` LaunchAgent
    under `~/Library/LaunchAgents` (it resolves this clone's own real
    path itself, nothing to hand-edit); `scripts/shell/uninstall_tasks.sh`
    removes them all.
  - **Windows**: `scripts/windows/*_run.ps1` mirror the shell scripts
    1:1 — see `scripts/windows/install_tasks.ps1` to register them with
    Task Scheduler, and `scripts/windows/README.md` for the Bash-tool
    compatibility notes (Git Bash, `python3` vs `python`) a Windows
    deployment needs that macOS doesn't.
  `operations/`, `logs/`, and `reports/` are gitignored (this repo may
  be shared across more than one person's own account/deployment, so
  per-account state stays local-only, never committed/pushed); local
  disk, not the repo, is the source of truth for these files. Since the
  SAME machine runs every task, nothing needs a git step at all — e.g.
  Momentum Execution just reads `operations/pending/pending_proposals.jsonl`
  straight off disk, written by that same morning's Momentum Scan run.
  If you go this route, make sure only one scheduler is ever active for
  a given task — two schedulers firing the same task in the same cycle
  risks duplicate log entries, or duplicate real orders once
  `execution.mode` is `"live"`.

Each launcher script's own comments explain its specific history and
any schedule-timing tradeoffs (e.g. why Momentum Scan runs at 1:00am
rather than the night before, or why Monitor and Momentum Execution's
morning fires are staggered 10 minutes apart) — read the one you're
adapting before changing its time.

### Example output

> **Four complete real reports** from live deployments are checked in
> under [`examples/`](examples/) — two multi-week period write-ups (an
> 11-week run at −3.47%, vs. SPY −4.63% / QQQ −8.38%, and a fresh
> account's first two weeks at +6.18%) plus a native single-**weekly**
> report from each of those same two accounts, straight from the
> pipeline's own Section 1–4 format. All four have benchmark tables,
> trade counts, caveats, and operational failures intact. Account
> balances are scaled to a round $5,000 base; returns, percentages,
> trade counts, dates and symbols are real. The inline snippets below
> show the *format*; those files show the format filled in.

**Running your own deployment?** Post your daily or weekly report (full
or abbreviated, real numbers or scaled — your call) in
[Discussions → Share Your Results](https://github.com/orgs/RenwayAILab/discussions/categories/share-your-results).
Seeing how this performs across different accounts, watchlists, and
market stretches is more informative than any single deployment's own
track record — including the ones in `examples/` above.

**Momentum — thesis record** (one JSON line per candidate in
`operations/pending/pending_proposals.jsonl`):

```json
{
  "date": "YYYY-MM-DD",
  "timestamp": "HH:mm:ss",
  "symbol": "XXXX",
  "stage": "thesis",
  "thesis": "1-3 sentences on what changed and why it might matter",
  "conviction": "low | medium | high",
  "invalidation": "what would prove this thesis wrong",
  "direction": "long | avoid | exit_existing",
  "risk_flags": ["..."],
  "pct_below_52wk_high": 0.15,
  "sources": ["Outlet Name: https://...", "..."]
}
```

`risk_flags` and `pct_below_52wk_high` are only included when
`direction` is `"long"` — omitted for `avoid`/`exit_existing`.

- **No price targets** — no reliable basis for a specific number, and it
  invites false precision.
- **No forecasting language treated as fact** — "this suggests...", not
  "this will...".

**Momentum — `logs/jsonl/momentum/trade_log.jsonl`** (the durable,
append-only source of truth — one line per decision;
`logs/md/momentum/trade_log_recent.md`, shown under "See it in action"
above, is just its daily recap):

```json
{"date": "2026-07-10", "timestamp": "08:38:10", "symbol": "EXAMPLE", "stage": "risk_check", "passed": true, "conviction": "medium", "risk_flags": [], "pct_below_52wk_high": 0.08, "proposal_date": "2026-07-09", "position_size_usd": 60.00, "concurrent_positions_after": 2, "cash_remaining_after": 340.00, "cash_buffer_after_pct": 0.34}
{"date": "2026-07-09", "timestamp": "08:35:12", "symbol": "EXAMPLE", "stage": "order", "mode": "dry_run", "action": "buy", "dollar_amount": 60.00, "quote_ask": 84.20, "quantity": 0.712, "would_execute": true, "review_alerts": "none (order_checks empty)", "proposal_date": "2026-07-09"}
{"date": "2026-07-10", "timestamp": "08:38:30", "symbol": "OTHER", "stage": "stop_loss", "entry_price": 100.00, "current_price": 92.50, "stop_pct_used": 0.075, "stdev_20d": 0.030, "drawdown_pct": 0.075, "triggered": true, "action": "sell_full_position"}
```

**Swing — `logs/jsonl/swing/trade_log_swing.jsonl`** (same append-only
shape, but every line is a mechanical check, not a thesis):

```json
{"date": "2026-07-07", "timestamp": "09:35:05", "symbol": "EXAMPLE", "stage": "signal", "side": "long", "signal_check": "price_move_5d: 0.052, volume_spike: 1.8x", "triggered": true}
{"date": "2026-07-09", "timestamp": "09:35:06", "symbol": "EXAMPLE", "stage": "breakout_pullback", "direction": "up", "extreme_since_flag": 45.10, "retracement_pct": 0.482, "min_retracement_pct": 0.382, "max_retracement_pct": 0.618, "in_entry_zone": true}
{"date": "2026-07-09", "timestamp": "09:35:06", "symbol": "EXAMPLE", "stage": "conviction_filter", "best_margin_ratio": 2.60, "required_margin_multiplier": 2.0, "margin_check_passed": true, "volatility_target_ratio": 1.40, "min_volatility_to_target_ratio": 1.1, "volatility_check_passed": true, "passed": true, "action": "trade"}
{"date": "2026-07-09", "timestamp": "09:35:12", "symbol": "EXAMPLE", "stage": "order", "mode": "dry_run", "action": "buy", "dollar_amount": 38.40, "conviction": "medium", "would_execute": true}
```

**Daily — benchmark comparison** (`reports/daily/<date>.md` Section 1's
market-conditions + benchmark table, illustrative numbers, not a real
account's figures):

**Overall: Calm Up Day.** A quiet, broadly positive session with no
single dominant headline driving the move.

| | Last close | Today's close | Day return |
|---|---|---|---|
| **Account** (total_value, real money) | $4,825.00 | $4,888.69 | **+1.32%** |
| SPY | $728.32 | $732.06 | +0.51% |
| QQQ | $650.99 | $658.00 | +1.08% |

If yesterday's $4,825.00 had instead been parked in SPY: it would be
worth $4,849.78 today — $38.91 less than the account's actual $4,888.69.
In QQQ: $4,876.96 — $11.73 less.

**Account outperformed SPY by ~0.81 percentage points and QQQ by ~0.24
percentage points today.** Section 4's combined summary below the fold
adds one line each for realized P&L (e.g. **+$18.50** today) and
unrealized P&L (e.g. **+$95.20** across both sleeves' open positions).

**Weekly — benchmark comparison** (`reports/weekly/<date-range>.md`
Section 1's Week-in-Review + benchmark table, illustrative numbers):

**Overall: Calm Up Week.** A steady week with no major reversals —
momentum held its positions unchanged while swing's usual higher
turnover did most of the week's trading.

| | End of Last Month Close | Last Friday close | This Friday close | Week return | MTD % |
|---|---|---|---|---|---|
| **Account** (total_value, real money) | $4,700.00 | $4,805.00 | $4,850.00 | **+0.94%** | **+3.19%** |
| SPY | $720.00 | $728.32 | $732.06 | +0.51% | +1.67% |
| QQQ | $640.00 | $650.99 | $658.00 | +1.08% | +2.81% |

If last Friday's $4,805.00 had instead been parked in SPY: it would be
worth $4,829.67 today — $20.33 less than the account's actual $4,850.00.
In QQQ: $4,856.74 — $6.74 more.

**Account outperformed SPY by ~0.42 percentage points this week, but
trailed QQQ by ~0.14 points** — a reminder that neither sleeve is tuned
to beat every benchmark every week. Section 4's combined summary adds
the week's authoritative realized P&L (e.g. **+$42.75** across 8 trades)
and current unrealized P&L (e.g. **+$68.10** combined).

**Monthly — benchmark comparison** (`reports/monthly/<date-range>.md`, an
ad hoc/periodic rollup vs. SPY/QQQ/SMH/DIA, same deposit-adjusted
trading-P&L methodology the daily/weekly reports use — illustrative
numbers, not a real account's figures):

**Performance vs. benchmarks (SPY, QQQ, SMH, DIA)**

| | Period start | Period end | Return |
|---|---|---|---|
| **Account (trading P&L / starting base, deposit-adjusted)** | $5,000.00 | $4,825.00 (hypothetical, ex-deposit) | **−3.50%** |
| SPY | $762.63 | $732.06 | **−4.01%** |
| QQQ | $739.77 | $658.00 | **−11.05%** |
| SMH | $609.00 | $449.22 | **−26.24%** |
| DIA | $508.55 | $507.43 | **−0.22%** |

**If $5,000.00 (period-start base) had instead been parked in each benchmark:**

| Benchmark | Hypothetical value today | vs. account's $4,825.00 |
|---|---|---|
| SPY | $4,799.58 | **$25.42 less** |
| QQQ | $4,447.33 | **$377.67 less** |
| SMH | $3,688.18 | **$1,136.82 less** |
| DIA | $4,988.99 | **$163.99 more** |

**Account outperforms SPY, QQQ, and SMH over the period** — but
underperforms DIA, a defensive, less tech/semi-weighted benchmark that
happened to hold up better this particular stretch. The narrative below
each table names the dominant theme for the period (e.g. a sector
pullback) and states plainly which benchmarks the account beat or
trailed, by how many percentage points — never just the raw numbers
without that comparison.

## Acknowledgments

This project draws on ideas from Yizhi Song's
[FriesTrader](https://github.com/YizhiSong/FriesTrader) — an earlier
Robinhood Agentic Trading project built on the same core approach
(Claude Code sessions placing real orders through Robinhood's Agentic
Trading MCP server, gated by mechanical, auditable risk rules rather
than model judgment). Credit to her for that foundation.

## License

MIT — see `LICENSE`. Provided as-is, with no warranty; see the license
for the full disclaimer.
