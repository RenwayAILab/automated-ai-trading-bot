#!/bin/bash
# Part of RenwayAiLab -- weekly combined report launcher, invoked by the
# weekly-report LaunchAgent once per week, Friday afternoon after that
# day's daily_report_run.sh has already run (1:15pm PT). Covers the two
# real-money sleeves (momentum, swing) rolled up over the trading week,
# plus a performance comparison against SPY/QQQ. No freestyle section --
# that sleeve is retired, nothing to report there.
# NOT part of the trading logic itself -- this script only exists to
# give launchd a single, quotation-safe executable to call.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT" || exit 1

LOGDIR="$REPO_ROOT/logs/runtime"
mkdir -p "$LOGDIR"
bash "$REPO_ROOT/scripts/shell/ensure_state_dirs.sh"
CLAUDE_BIN="$(bash "$REPO_ROOT/scripts/shell/find_claude.sh")" || exit 1
STAMP=$(date +"%Y-%m-%d_%H-%M-%S")
FRIDAY=$(date +"%Y-%m-%d")
MONDAY=$(date -v-4d +"%Y-%m-%d")

# config/local/setup.json's TZ field (default America/Los_Angeles) -- used below for the
# report's own closing timestamp line, not for this file's own scheduling (see README.md).
DEPLOY_TZ=$(python3 -c "import json; print(json.load(open('config/local/setup.json')).get('TZ','America/Los_Angeles'))" 2>/dev/null || echo "America/Los_Angeles")

REPORT_PROMPT="Write this week's combined weekly trading report to reports/weekly/${MONDAY}_to_${FRIDAY}.md (create the directory if needed; this is a new file per week, never overwritten later). Today is Friday ${FRIDAY}; the trading week runs Monday ${MONDAY} through today.

**Format**: Four sections, IN THIS ORDER: 1) Performance vs. benchmarks (SPY, QQQ), 2) Momentum sleeve, 3) Swing sleeve, 4) Combined summary. Match the tone/formatting (tables, narrative style) of your own most recent prior report in reports/weekly/*.md, if one exists -- if this is the first weekly report ever written, follow the section descriptions below directly. Section 1 also opens with a 'Week in Review' narrative (see its own paragraph below) before the benchmark table. Each of Sections 2-3 needs an orders-placed table, a realized-P&L-by-day table, a current-open-positions table (symbol/qty/avg cost/price/unrealized \$/unrealized %), and a short 'net book change this week' narrative paragraph. Section 4 needs the authoritative realized P&L table (from get_realized_pnl, bucketed by day), the by-sleeve reconciliation, the combined unrealized total, the current get_portfolio snapshot, a notable-position-movers list (see its own paragraph below), a notable-operational-events subsection (pull this week's git log for config/risk-rule changes and infra fixes), and an outstanding-items-carried-into-next-week list.

**Sourcing for Sections 2-4**: Read all five of this week's reports/daily/${MONDAY}.md through reports/daily/${FRIDAY}.md (they exist; built the same way this report rolls them up) -- pull each day's orders-attempted table, realized P&L, and open-positions table directly from them rather than re-deriving from raw logs. Cross-check the week's total realized P&L against a fresh get_realized_pnl call (start_date=${MONDAY}, end_date=${FRIDAY}, asset_classes=[equity]) -- its data_points are the authoritative per-day bucket figures for Section 4's table; reconcile against the daily reports' own sleeve-level sums and flag if they diverge by more than a few cents. For the week-end open-positions tables in Sections 2-3, re-pull fresh get_equity_positions and get_equity_quotes (regular-session last_trade_price once the session has closed) rather than trusting Friday's own daily report snapshot verbatim -- Friday's daily report is generated at 1:15pm PT, before this script runs at 1:30pm PT, so prices will already have moved. Get a fresh get_portfolio call for Section 4's account-state line -- Section 1 below needs this same fresh pull (total_value, cash, pending_deposits) for its own benchmark math, so get it before writing Section 1's text even though Section 1 appears first in the final document.

**Week in Review (write this first, right before the benchmark table, same relative order the daily report uses for its own 'Overall' line + driver sentence before ITS OWN benchmark table):** Read all five of this week's reports/daily/${MONDAY}.md through reports/daily/${FRIDAY}.md Section 1 headers -- each already has its own 'Overall: <Regime> <Direction> Day.' line plus a 1-2 sentence concrete driver (a real news event/data print/macro move, already cited). Reusing what the daily reports already sourced is both correct and the efficient choice -- only run a fresh WebSearch if something material happened that none of the five daily 'Overall' lines already covers (e.g. a late-Friday-afternoon or weekend development after that day's own report was generated). Cite real events -- never invent or vaguely round a cause. **Readability matters here as much as content** -- do NOT compress the whole week into one dense run-on sentence; instead use four short, clearly separated parts:
1. One classifying line, same style the daily report uses: 'Overall: <Regime> <Direction> Week.' -- direction is 'Down Week' if the week's own SPY or QQQ close-to-close return (computed below) is <= -2%, 'Up Week' if either is >= +2%, 'Flat Week' if neither crosses 2% either direction, 'Mixed Week' if SPY and QQQ moved opposite directions by at least 1% each; regime reuses this week's own highest single VIX reading across the five daily reports ('Calm' <15, 'Normal' 15-20, 'Volatile' >=20, same bands as the daily report's own).
2. A short day-by-day recap, one line per trading day (Monday through Friday, or however many traded this week), each condensing that day's own driver sentence down to its essential point -- a bulleted list, not prose.
3. A 1-2 sentence synthesis naming the dominant theme that ran through the week and tying it to how SPY/QQQ actually performed (reuse the benchmark table's own numbers, written right after this section -- no need to restate the full table here, just reference the headline move, e.g. which of the two fell harder and by roughly how much).
4. A short closing paragraph (2-3 sentences) on how the account itself responded this week, in qualitative/structural terms -- real stop-losses/breakeven floors/take-profit tiers that fired, whether that trimmed exposure into the move or let winners run, and roughly how many positions each sleeve ended the week holding. Keep this qualitative; the specific $ amounts and symbols for the week's biggest movers belong in Section 4's own 'Notable position movers' list below, not duplicated here.

**Section 1 (benchmark comparison), written first but computed using Section 4's own figures**: Pull get_equity_historicals for SPY and QQQ (day interval) spanning from the last trading day of the PRIOR month through today (not just back to the Monday before last Friday -- the wider range is needed for the MTD column below), and identify last Friday's official close, today's official close, AND the prior month's final trading-day close for both symbols (use get_equity_quotes if today's close isn't yet in the historicals' settled-close field). Pull last week's own reports/weekly/*.md file (whichever file covers the 5 trading days immediately preceding this week -- find it by filename date range, don't assume a fixed name) to get that week's own week-end total_value and week-end unrealized P&L totals (both sleeves). Then:

1. Check whether get_portfolio's pending_deposits was nonzero on ANY of this week's five daily reports, OR differs between last week's end-of-week report and this week's fresh get_portfolio pull in a way that suggests a deposit settled mid-week (i.e. cash/total_value jumped by more than this week's own realized+unrealized P&L can explain). If deposits are clean (no pending_deposits changes, no unexplained jump): compute the account's week return directly as (this Friday's total_value − last Friday's total_value) / last Friday's total_value -- this is the honest, directly-comparable figure, NOT the realized+unrealized snapshot sum.
2. If a deposit settled mid-week: do NOT use raw total_value change. Instead compute the deposit-independent trading P&L as (this week's authoritative realized P&L, from Section 4) + (this week's end-of-week combined unrealized P&L (also Section 4) − last week's end-of-week combined unrealized P&L), and express that as a return on last Friday's starting total_value, clearly labeled as a deposit-adjusted approximation (new capital arrived mid-week and was only exposed to part of the week's price action, so this slightly overstates a true time-weighted return, but is far more honest than comparing raw totals across a deposit event). Show the arithmetic plainly.
3. Compute SPY and QQQ's own week return the same close-to-close way (last Friday's close to this Friday's close), and build a two-paragraph comparison table + hypothetical-dollar-equivalent framing (\"if last Friday's balance had instead been parked in SPY/QQQ, it would be worth \$X today, \$Y more/less than the account's actual close\"). State plainly whether the account over- or under-performed each benchmark this week, and by how many percentage points.
4. **Two extra columns in every row of the same table**: 'End of Last Month Close' and 'MTD %'. For SPY/QQQ, 'End of Last Month Close' is that symbol's official close on the last trading day of the prior calendar month (from the wider historicals pull above); 'MTD %' is (today's close − that close) / that close. For the Account row, 'End of Last Month Close' is the account's total_value as of that same prior-month-end trading day -- source it from that date's own reports/daily/<date>.md if it exists, else from the most recent reports/monthly/*.md MTD report's own stated baseline figure (reuse that figure rather than re-deriving it); 'MTD %' is the account's month-to-date return computed the same deposit-aware way as point 1/2 above (raw total_value change if no mid-month deposit intervened, deposit-adjusted trading P&L on the prior-month-end base otherwise). Flag plainly if no clean source for the account's prior-month-end total_value can be found, rather than guessing a number.

**Notable position movers this week (part of Section 4):** across both sleeves' this week's activity, call out up to four: the single biggest realized gain, biggest realized loss, biggest unrealized gain on a currently-open position, and biggest unrealized loss on a currently-open position, each by dollar amount. Reuse the numbers already sitting in Sections 2-3's own tables -- don't re-derive or re-pull anything new for this. One line each: symbol, sleeve, \$ amount, and a short reason (the stop/tier/rotation reason already logged for a realized move, or the thesis/catalyst/entry-date context for an open position's unrealized move). Skip any of the four categories that doesn't apply this week (e.g. no realized loss at all) rather than forcing an empty or padded line.

Quote actual logged/pulled numbers precisely -- don't estimate or round anything a source already states exactly, except where Section 1 explicitly calls for an approximation (and label it as such). Get a real timestamp (TZ='$DEPLOY_TZ' date +'%Y-%m-%d %H:%M:%S') for the report's own closing timestamp line. reports/ is gitignored -- this repo is meant to be shared across more than one person's own account/deployment, so per-account reports stay local-only -- do NOT commit or push this file; write and save it locally and stop. If a needed tool is unavailable, or last week's reports/weekly file can't be found (skip Section 1's comparison table rather than guessing, but still write Sections 2-4 and clearly flag what's missing), still write and save whatever you can, and clearly report exactly what failed rather than silently giving up or fabricating results."

"$CLAUDE_BIN" -p "$REPORT_PROMPT" \
  --dangerously-skip-permissions \
  --max-budget-usd 15 \
  --output-format text \
  >> "$LOGDIR/weekly-report-$STAMP.log" 2>&1

echo "exit_code=$?" >> "$LOGDIR/weekly-report-$STAMP.log"

# Email the report file directly off disk -- same deterministic pattern as
# scripts/shell/daily_report_run.sh.
REPORT_FILE="$REPO_ROOT/reports/weekly/${MONDAY}_to_${FRIDAY}.md"

# Dry-run (paper) week vs SPY/QQQ (added 2026-12-04): deterministic, no Claude budget.
if [ -f "$REPORT_FILE" ]; then
  python3 "$REPO_ROOT/scripts/python/dry_run_performance.py" --repo "$REPO_ROOT" --week --date "$FRIDAY" --insert-into "$REPORT_FILE" \
    >> "$LOGDIR/weekly-report-$STAMP.log" 2>&1
fi

# Promo footer (operator request): appended once per file, after the dry-run section so a
# re-run of the same week's file never duplicates it. No "---" of its own, so it can't be
# mistaken by dry_run_performance.py's own "insert before the trailing ---" logic above.
if [ -f "$REPORT_FILE" ] && ! grep -qF "Enjoy the trading so far?" "$REPORT_FILE"; then
  printf '\n**Enjoy the trading so far?** Sharing it — an installation guide, your own results, even a livestream of it trading — on social media or anywhere else is genuinely welcome and appreciated. The only ask: mention **Renway AI Lab** and link back to this project: [github.com/RenwayAILab/automated-ai-trading-bot](https://github.com/RenwayAILab/automated-ai-trading-bot)\n' >> "$REPORT_FILE"
fi

EMAIL_ENV="$REPO_ROOT/config/local/email.env"
if [ -f "$REPORT_FILE" ] && [ -f "$EMAIL_ENV" ]; then
  set -a
  # shellcheck disable=SC1090
  source "$EMAIL_ENV"
  set +a
  python3 "$REPO_ROOT/scripts/python/send_report_email.py" "$REPORT_FILE" "Weekly Report" \
    >> "$LOGDIR/weekly-report-$STAMP.log" 2>&1
else
  echo "email skipped: report_file_exists=$([ -f "$REPORT_FILE" ] && echo true || echo false) email_env_exists=$([ -f "$EMAIL_ENV" ] && echo true || echo false)" \
    >> "$LOGDIR/weekly-report-$STAMP.log"
fi
