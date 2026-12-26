# Example reports

Two real period reports from live deployments of this framework, kept
here as worked examples of what the daily/weekly/monthly report pipeline
actually produces. The format notes in the main
[README](../README.md#example-output) describe the structure; these are
the structure filled in with real runs.

| File | Deployment | Period | Result |
|---|---|---|---|
| [`2026-10-01_to_2026-12-18_account-a.md`](2026-10-01_to_2026-12-18_account-a.md) | Seasoned — 11 weeks of continuous trading | 2026-10-01 → 2026-12-18 | **−3.47%** (SPY −4.63%, QQQ −8.38%, SMH −22.78%, DIA −2.59%) |
| [`2026-12-01_to_2026-12-18_account-b.md`](2026-12-01_to_2026-12-18_account-b.md) | Fresh — first two active weeks, separate account and machine | 2026-12-01 → 2026-12-18 | **+6.18%** (SPY −0.76%, QQQ +2.99%) |

**Read them as a pair.** Account B's much better headline is largely
*not* strategy quality — it is a brand-new account having no 30-day loss
history, so the wash-sale guard blocks nothing and its full candidate
list stays available. Account A logged 162 blocked symbol-days across 56
symbols over the same framework, and was locked out of the single best
trade of the period for every day of the rally that produced it. Both
reports explain this in detail; it is the most transferable lesson in
either of them, and a caution against reading any short-run comparison
between two accounts as evidence about a strategy.

## On the figures

These are public versions of internal reports:

- **Account identifiers and balances are removed.** All dollar amounts
  are **scaled to a round $5,000 starting stake** — a representative
  base, not either account's actual balance. Both reports use the same
  base so they can be read side by side.
- **Everything else is real and unmodified**: returns, percentages,
  trade counts, dates, symbols, win rates, and the operational failures.
  Benchmark prices are public market data.
- Returns and trade counts come from the broker's own authoritative
  realized-P&L record and settled daily closes.

Neither report is a track record. 11 weeks is one market regime and two
weeks is an anecdote — each report says so in its own caveats section,
and those sections are the part worth reading first.

## Weekly report examples

The two reports above are multi-week narrative write-ups. These two
are a single native **weekly** report straight from the pipeline's own
format (Sections 1–4, orders tables, outstanding items carried week to
week) — what actually lands in `reports/weekly/` every Thursday/Friday,
rather than a retrospective summary.

| File | Deployment | Week | Result |
|---|---|---|---|
| [`weekly_2026-12-21_to_2026-12-25_account-a.md`](weekly_2026-12-21_to_2026-12-25_account-a.md) | Account A (seasoned) | 2026-12-21 → 2026-12-25 | **+0.73%** (SPY +1.75%, QQQ +0.42%) |
| [`weekly_2026-12-21_to_2026-12-25_account-b.md`](weekly_2026-12-21_to_2026-12-25_account-b.md) | Account B (fresh) | 2026-12-21 → 2026-12-25 | **+1.68%** (SPY +1.77%, QQQ +0.43%) |

Same account pair as the period reports above, pulled straight from
each deployment's real `reports/weekly/` output for the week
immediately **after** those reports' own periods end (2026-12-21 →
2026-12-25). Each uses the *same* $5,000 normalization as its period
report — last Friday's close (12-18) here is set to that report's own
ending balance ($4,826.50 for account A, $5,309.18 for account B)
rather than resetting to a fresh $5,000 — so these four reports read
as one continuous dollar trajectory per account, not two disconnected
normalizations.
