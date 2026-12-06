# Contributing

Contributions are welcome — a new strategy sleeve, a fix to the risk
math, a scheduler port, better docs. This file covers the ground rules
and then walks through the thing most people will want to do: **adding
a third sleeve** alongside momentum and swing.

If you're adding a strategy because the current two didn't hold up in
some market regime, say so in the PR. That's the most useful kind of
contribution this project can get, and the reasoning matters as much as
the code.

## Ground rules

These are not style preferences. This repo places real orders against
real money in other people's accounts, and a PR that violates one of
these won't be merged no matter how good the idea is.

1. **Risk limits are mechanical, never the model's judgment.** Every
   gate that can block or size a trade must be a deterministic script
   under `scripts/python/` or a hard numeric value in a
   `config/strategies/*.json`. A task spec may *route* a decision, and
   may make a qualitative call about *what to research* (momentum's
   thesis step), but it may never be the thing that decides whether a
   limit was breached. If your sleeve needs a new gate, write the
   script.
2. **Every sleeve ships defaulting to `dry_run`.** A new sleeve's
   `execution.mode` must be `"dry_run"` in the committed config, with
   its own `dry_run_min_cycles_before_live`. Only a human editing their
   own local config may turn on live orders.
3. **Each sleeve owns its own live-order gate.** Never read another
   sleeve's `execution.mode` to decide whether you may place an order.
   The sleeves deliberately promote to live independently.
4. **No account data, ever.** `logs/`, `reports/`, and `operations/`
   are gitignored because they hold real trades. Do not commit them,
   do not un-ignore them in a PR, and do not put a real account number,
   real dollar balance, real position, or real email in any tracked
   file — including in a comment or an example. Use placeholders the
   way `config/local/setup.json.example` does.
5. **Don't widen an existing gate as a side effect.** If your sleeve
   needs looser behavior than momentum or swing allows, give your
   sleeve its own config key. Changing a shared default changes other
   people's live risk posture.

## Before you write a sleeve

Run the existing system in `dry_run` for a few cycles first. Much of
what looks like a missing strategy turns out to be a config change to
swing's `signal_thresholds` or `breakout_pullback` band — that's a
smaller, more likely-to-merge PR, and you'll know the difference after
watching a real cycle log.

Ask whether you actually need a sleeve:

| You want to… | Do this instead |
|---|---|
| Change entry thresholds, holding period, or tier sizes | Edit the existing sleeve's `config/strategies/*_trade_rules.json` |
| Add a new mechanical entry signal to swing | Extend `scripts/python/breakout_pullback.py` and gate it behind a config flag |
| Feed new candidate ideas into momentum | Write to `operations/freestyle_ideas/<date>.md`, the way `tasks/FREESTYLE_DIGEST_TASK.md` does |
| Trade a genuinely different hypothesis, on its own cadence, with its own exit discipline | Add a sleeve — read on |

A sleeve is justified when its *decision procedure* differs, not when
its numbers differ. Momentum and swing are separate sleeves because one
researches a news thesis over an open-ended hold and the other reads a
retracement band over 1–5 days; they'd be one sleeve with two config
profiles otherwise.

## How to add a sleeve

Worked example below uses a hypothetical `mean_reversion` sleeve.
Substitute your own name throughout — lowercase snake_case for files,
Title Case for human-facing labels.

### 1. Write the rules file

Create `config/strategies/mean_reversion_trade_rules.json`. Copy
`swing_trade_rules.json` as the starting point — it's the more
mechanical of the two and has fewer momentum-specific blocks.

Blocks every sleeve is expected to carry:

| Block | Why it's required |
|---|---|
| `execution` | `mode` + `dry_run_min_cycles_before_live` — your own gate, per rule 3 above |
| `universe` | Filters applied on top of `config/local/setup.json`'s `long_watchlist`; a sleeve may narrow the universe, never widen it past the operator's own watchlist |
| `signal_thresholds` | The numeric entry conditions, so they're auditable without reading the task spec |
| `stop_loss` | Consumed by `scripts/python/stop_loss.py` — see its `--help` for the exact key names |
| `take_profit` | Tiers, consumed by `take_profit.py` |
| `wash_sale_avoidance` | Must be present and enabled; the IRS rule is per taxpayer across all accounts |
| `loss_limits` | Daily and weekly halt thresholds |
| `cadence` | Documents the intended run frequency; the scheduler is what actually enforces it |

**Do not redefine the shared sizing values.** `conviction_pct`,
`max_position_pct_of_account`, and `min_cash_buffer_pct` live in
`config/strategies/momentum_trade_rules.json` as the single canonical
copy, and swing reads them from there rather than duplicating them
(see swing's `position_sizing.unified_sizing_note`). Your sleeve must
do the same, so that a `high`-conviction position is the same percent
of the account no matter which sleeve opened it. What your sleeve does
own is `max_concurrent_*` — its own slot budget.

If your sleeve has no qualitative conviction rating, map a numeric
signal strength onto the shared `high`/`medium`/`low` tiers the way
swing maps `best_margin_ratio` through
`take_profit.conviction_from_margin_ratio`. Don't invent a fourth tier.

Follow the existing convention of a sibling `*_note` string next to any
value whose rationale isn't self-evident. These files are read by both
humans and the model mid-cycle, and the notes are load-bearing.

### 2. Write the task spec

Create `tasks/MEAN_REVERSION_TASK.md`. This is the sleeve — the Python
scripts are just its calculator. `tasks/SWING_TASK.md` is the best
model to follow; its shape:

```
# <Name> Strategy — <what it does> (Automated ~N-Minute Task)

<preamble: what this sleeve is, which account, its own config path,
 its own log path, holding-period target, and how it differs from the
 other sleeves>
<scheduling note>
<the live-order gate: this sleeve's OWN execution.mode, explicitly>
<token/tool-call efficiency note>

## Step 0 — Load state (every run)
## Step 1 — Position monitoring (every position this sleeve owns)
## Step 2 — Signal scan for new entries
## Step 3 — Capacity and sizing
## Step 4 — Execution
## Step 5 — Logging
## Hard rules
```

Requirements:

- **Self-contained.** The spec is handed to a fresh session with no
  memory of the last cycle. Everything the session needs must be in the
  file or on disk.
- **Read config and logs fresh every cycle**, never assume unchanged
  from a prior run. The runner prompt says this too; say it here as
  well.
- **Positions before entries.** Step 1 manages what's already open
  before Step 2 looks for anything new. A cycle that runs out of budget
  mid-way should have already done the risk-reducing work.
- **Log immediately on order placement**, not batched at the end of the
  cycle. A crashed cycle must not be able to place a live order and
  lose it from the log — see `SWING_TASK.md` Step 5's note.
- **A `Hard rules` section** at the end, restating the gates in
  imperative form.

Keep the prose tight. These specs are re-sent to the model on every
turn of every cycle, so wordiness is a direct, recurring token cost —
several commits in this repo exist purely to trim it.

### 3. Reuse the risk math

Don't reimplement any of this. Every decision script takes its
thresholds as explicit CLI flags and reads no config file of its own —
the caller passes the numbers in — precisely so a new sleeve can call
it with its own values. (The reporting scripts are the exception:
`dry_run_performance.py` reads `config/local/setup.json` and each
sleeve's `execution.mode` directly.)

| Script | What it does |
|---|---|
| `stop_loss.py` | Volatility-scaled stop price, `stop_pct`, trigger decision |
| `take_profit.py` | Tiered partial-sell fractions, cascading across multiple tiers |
| `position_sizing.py` | Per-candidate sizing over a pre-sorted candidate list, compounding cash and slot limits down the list |
| `pnl_pct.py` | P&L percentage, one place so rounding is consistent |
| `entry_gate.py` | Blacklist, gap-above-thesis, over-extension, wash-sale and re-entry locks |
| `time_exit.py` | Holding-period cap |
| `conviction_filter.py` | Margin-over-threshold and volatility-vs-target feasibility |
| `rank_candidates.py` | Priority ordering |
| `breakout_pullback.py` | Swing's retracement tracking |
| `conviction_trim.py` | Overweight-plus-decayed-conviction trim |

`stop_loss.py`, `take_profit.py`, `conviction_filter.py`, and
`breakout_pullback.py` support `--batch`: a JSON array of positions on
stdin, processed in one call. **Use it.** Turn count drives token cost
roughly quadratically, and one-Bash-call-per-symbol was the dominant
cost driver in this repo's own usage audits.

If you genuinely need new math, add a new script in the same style —
`argparse` flags for every threshold, a module-level docstring stating
which spec step it serves, a `--batch` mode, and no config-file reads.

### 4. Set up the log and its template

Your sleeve writes an append-only JSONL log at
`logs/jsonl/mean_reversion/trade_log.jsonl` (gitignored, local only).
Ship the schema as `config/templates/mean_reversion_trade_log_template.jsonl`
with illustrative entries only — `"symbol": "EXAMPLE"`, invented
prices — and cite it from your task spec's Step 5 the way the existing
specs cite theirs.

Add your log directory to `scripts/shell/ensure_state_dirs.sh` and
`scripts/windows/ensure_state_dirs.ps1`. Those two scripts create every
state directory and run at the top of every cycle (and at install
time); since `logs/` is gitignored in its entirety, a fresh clone has
none of these directories and nothing else will create yours.

Match the existing `stage` vocabulary where it fits. Shared across
both current sleeves: `risk_check`, `order`, `stop_loss`,
`take_profit`, `breakeven_stop`. Sleeve-specific ones exist too
(momentum: `screened`, `thesis`, `rotation`; swing: `signal`,
`conviction_filter`, `time_exit`, `market_conditions`,
`cycle_summary`) — reuse a name only if it means the same thing, and
add your own rather than overloading one. `order` and the exit stages
are the ones the report scripts key on, so get those right.

### 5. Wire up the scheduler

Four files, one per platform plus the launcher:

1. **`scripts/shell/mean_reversion_cron_run.sh`** — copy
   `swing_cron_run.sh`. It resolves `REPO_ROOT` from its own location,
   `cd`s there, creates `logs/runtime`, and invokes `claude -p` with a
   `BASE_PROMPT` naming your task file. Set `--max-budget-usd` to
   something defensible for your cycle's size.
2. **`scripts/windows/mean_reversion_cron_run.ps1`** — the PowerShell
   equivalent.
3. **`config/plist/lab.renwayai.mean-reversion.plist`** — the macOS
   LaunchAgent. Use the literal placeholder `__REPO_ROOT__` for all
   absolute paths; `install_tasks.sh` substitutes the real clone path
   at install time and the committed template is never loaded directly.
   You do **not** need to touch the installer: it globs
   `config/plist/lab.renwayai.*.plist`. It does call
   `ensure_state_dirs.sh`, so your directories exist before the first
   cycle fires.
4. **`scripts/windows/install_tasks.ps1`** — this one *does* need an
   edit. Add a row to the `$jobs` table (around line 67) with your task
   name, script, and triggers; the Windows installer is an explicit
   table, not a glob.

**Pick fire times that don't cluster with the existing ones.** All
sleeves share one account-wide Claude usage budget, so the current
schedule deliberately spreads them out — Monitor at 6:40am/12:40pm,
Momentum Execution at 6:50am/12:15pm, Swing at 7:20am/11:50am PT. Slot
into a gap and say why in your plist's comment, as the existing ones do.

### 6. Register with the shared machinery

This is the step people miss, and it's the one that makes a sleeve part
of the system instead of a third script sharing an account.

- **`tasks/MONITOR_TASK.md`** — the shared safety net. It currently
  enumerates exactly two sleeves across ~50 references, including an
  ownership-split rule (around line 354) that decides which sleeve owns
  an open position by looking for the most recent unclosed `buy` in
  each sleeve's log. Add your log to that split and to Monitor's
  stop-loss/take-profit/time-exit coverage, or your positions will have
  **no between-cycle safety net at all**. Expect this to be the
  largest diff in your PR.
- **Cross-sleeve guards** — `cross_sleeve_guard`,
  `cross_sleeve_risk_flag_guard`, and
  `cross_sleeve_same_day_sell_lock` exist so two sleeves can't quietly
  manufacture a wash sale or double an exposure. Your sleeve must
  honor them in both directions: read
  `operations/pending/sells_today.json` before opening, and write to it
  when you sell.
- **Shared state** — honor `operations/blacklist/symbol_blacklist.json`
  and the account-wide loss-limit halt. A blacklisted symbol is
  blacklisted for every sleeve.
- **`scripts/python/dry_run_ledger.py`** — add your sleeve and log path
  to the table at lines 37–39.
- **`scripts/python/dry_run_performance.py`** — the sleeve list (line
  171) and per-sleeve report columns (line 273) are hardcoded to two
  sleeves. Generalizing these two files rather than adding a third
  hardcoded branch is a welcome PR on its own, independent of any new
  sleeve.
- **`README.md`** — add a column to the strategies table and a
  subsection describing the sleeve. Someone evaluating whether to trust
  this with money reads that table first.

## Verifying without risking money

There's no test suite — the repo ships none, because the per-account
state the tests would need is gitignored. What there is:

- **Every script is independently callable.** Run it with `--help`,
  feed it known inputs, and check the arithmetic by hand. A PR touching
  risk math should show this in the description: the exact command, the
  input, the output, and why that's correct.
- **Run your sleeve in `dry_run` for real cycles** before proposing it.
  `dry_run` logs the orders it would have placed;
  `dry_run_ledger.py` and `dry_run_performance.py` turn those into a
  paper P&L. A sleeve that hasn't completed its own
  `dry_run_min_cycles_before_live` isn't ready to propose.
- **Report what it actually did**, including the losing cycles.
  Relative performance against SPY/QQQ in a falling market is a real
  result; so is "this underperformed and here's the regime where it
  breaks." Don't tune a strategy until the paper record looks good and
  then present that as evidence.

## Required: one week of performance in the PR

**A PR adding or materially changing a sleeve must paste at least one
full week of that sleeve's own performance into the description** —
daily, weekly, and month-to-date if you have it. Not a backtest, not a
screenshot of an equity curve: the actual numbers the repo's own
tooling produced from cycles that actually ran.

The repo generates this for you. From the repo root, with `<friday>`
the last trading day of the week you're reporting:

```
python scripts/python/dry_run_performance.py --week --date <friday>
```

That emits a Markdown table with one row per trading day Monday
through Friday, each sleeve's paper P&L for that day, the paper total
and percentage, SPY and QQQ close-to-close returns over the same
period, and your paper exposure at each close — then a bold **Week**
total row. Paste it as-is. It covers the daily and weekly asks
together: the per-day rows *are* the daily numbers, so you don't need
to run `--date` once per day as well.

**Month-to-date has no tooling** — `dry_run_performance.py` supports
daily and week-to-date only. If your deployment has been running long
enough to have a `reports/monthly/` rollup, take MTD from there and
say which file. If it hasn't, write "MTD: not available, sleeve has
only run N days" and leave it at that. Don't hand-assemble an MTD
figure from partial data and present it as measured.

What the numbers have to show:

- **The full week, losing days included.** A week where your sleeve
  lost 1% while SPY lost 3% is a real, reportable result and a decent
  argument for the sleeve. A week with Wednesday quietly missing is
  not. If cycles failed or were skipped, say which and why.
- **The benchmark columns.** Absolute P&L on its own says almost
  nothing about a strategy over one week; the SPY/QQQ comparison is
  the part a reviewer can actually judge. The script emits those
  columns — don't strip them.
- **Your sleeve's own column**, separable from the others. If you ran
  alongside momentum and swing, their columns coming along is fine and
  useful context, but your sleeve's contribution has to be visible on
  its own.

**On publishing your own dollar figures.** The script's percentages are
of your `starting_capital_usd`, and the exposure column is in real
dollars, so pasting the raw table publishes your account size. You do
not have to. Scrub or scale the absolute dollar columns, keep the
percentages and the benchmark columns, and add one line saying you
scaled them. A reviewer needs the shape of the result and the relative
performance, never your balance — and ground rule 4 above still
applies to anything that ends up in a tracked file.

## Pull requests

- One logical change per PR. A new sleeve is one change, even though it
  touches a dozen files; a new sleeve plus a refactor of the stop-loss
  math is two.
- Commit messages: imperative subject line, then a body explaining
  **why** — what the prior behavior was and what went wrong with it.
  The existing history is written this way and is used as a changelog.
- In the PR description, state plainly whether you've run this against
  a live account, a dry-run account, or neither — and for a sleeve,
  include the week of performance described above. A sleeve PR without
  it can't be evaluated and will be asked for it before anything else.
- If your change alters anyone's risk posture — a shared default, a
  gate condition, Monitor's coverage — lead with that.

## A note on what this is

This is a template extracted from a live deployment, not a product. It
has no warranty, and neither does your contribution (see `LICENSE`).
Anyone merging a change here should assume someone will point it at
real money within the week. Write accordingly.
