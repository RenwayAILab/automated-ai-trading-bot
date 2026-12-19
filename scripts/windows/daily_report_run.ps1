# Part of RenwayAiLab -- Windows PowerShell equivalent of
# scripts/shell/daily_report_run.sh. Daily combined report launcher,
# invoked once per weekday afternoon (1:15pm PT). Covers the momentum
# sleeve (config/strategies/momentum_trade_rules.json / tasks/MOMENTUM_SCAN_TASK.md /
# tasks/MOMENTUM_EXECUTION_TASK.md) and the swing sleeve
# (config/strategies/swing_trade_rules.json / tasks/SWING_TASK.md) in one report:
# Section 1 market conditions (SPY/QQQ/VIX) + benchmark comparison,
# Section 2 momentum, Section 3 swing, Section 4 combined summary.
# NOT part of the trading logic itself -- this script only exists to
# give Task Scheduler a single, quotation-safe command to call.
#
# Assumes the `claude` CLI (Claude Code) is installed and resolves on
# PATH, and `python` resolves to a working Python 3 interpreter -- see
# scripts/windows/README.md for setup. Schedule time is PT -- make sure
# this machine's Windows clock/timezone matches, or adjust
# install_tasks.ps1's trigger time to the equivalent local time.

$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
if (-not (Test-Path $RepoRoot)) {
    Write-Error "Repo root not found: $RepoRoot"
    exit 1
}
Set-Location -Path $RepoRoot

$LogDir = Join-Path $RepoRoot 'logs\runtime'
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
& (Join-Path $PSScriptRoot 'ensure_state_dirs.ps1')
$ClaudeBin = & (Join-Path $PSScriptRoot 'find_claude.ps1')
$Stamp = Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'

# config/local/setup.json's TZ field (default America/Los_Angeles) -- used below for the
# report's own closing timestamp line, not for this file's own scheduling (see README.md).
$DeployTz = 'America/Los_Angeles'
$SetupPath = Join-Path $RepoRoot 'config\local\setup.json'
if (Test-Path $SetupPath) {
    try {
        $Setup = Get-Content $SetupPath -Raw | ConvertFrom-Json
        if ($Setup.TZ) { $DeployTz = $Setup.TZ }
    } catch {}
}

$Today = Get-Date -Format 'yyyy-MM-dd'

$ReportPrompt = @"
Write today's combined daily trading report to reports/daily/$Today.md (create the directory if needed; this is a new file per day, never overwritten later). Cover both sleeves that trade this account, in clearly separate sections.

DOCUMENT STRUCTURE (keep this terse, not chatty): the file must start with the title line, then go STRAIGHT into '## Section 1' -- no ownership-check writeup, no data-integrity narrative, no other prose before Section 1. Perform the ownership check and sourcing rule below as silent computation (needed for every section's own tables) and do NOT narrate the process. Only if the ownership check or any other check surfaces something that genuinely needs the operator's attention (a newly-discovered unattributed position, a real logging gap, a broker-side anomaly) does it get written up -- terse, bullet points over paragraphs -- in a final '## Appendix' section after Section 4. A quiet day with nothing needing attention gets no Appendix section at all.

Ownership check (do this BEFORE writing any section's open-positions list -- validated against a real incident where a swing-owned position was mislabeled as momentum's): get_equity_positions returns every live position in the shared account regardless of which sleeve actually owns it, so never list a symbol under a sleeve just because it appears there. For each live symbol, reconstruct which sleeve genuinely owns it purely from that sleeve's own book of record, entirely self-contained (never cross-reference another sleeve's log/book for this):
- Momentum-owned: scanning logs/jsonl/momentum/trade_log.jsonl's own order-stage entries for that symbol in chronological order, summing live buy fill_quantity minus live sell fill_quantity (ignore dry_run/would_execute entries), the running total is positive.
- Swing-owned: logs/jsonl/swing/trade_log_swing.jsonl's most recent order entry for that symbol is a buy not yet fully closed by a later swing sell.
A symbol can be owned by at most one sleeve by this test; a symbol owned by one sleeve belongs ONLY in that sleeve's own open-positions list, never another's, even if e.g. Momentum Scan also happened to screen it today (see tasks/MOMENTUM_EXECUTION_TASK.md's own held/held_external distinction, for the same reason). A symbol owned by neither sleeve by this test does not belong in any section's open-positions table; note it in the Appendix if worth mentioning.

Current-price sourcing: for every 'current price'/unrealized-P&L figure in this report, use get_equity_quotes' official regular-session price -- quote.last_trade_price (today's last REGULAR-hours print) once the session has closed, or the paired close.price (the official settled close) when available for today's date -- never quote.last_non_reg_trade_price (extended/after-hours prints). None of the three sleeves trades extended hours, so this report should never reflect an extended-hours mark-to-market.

## Section 1: Market conditions & benchmark comparison
**Market conditions today:** pull get_equity_quotes for SPY and QQQ -- for each, report the current price (per the sourcing rule above). Pull VIX's level via get_indexes(symbols='VIX') to resolve its instrument id, then get_index_quotes with that id -- classify the reading against config/strategies/momentum_trade_rules.json's market_conditions.volatility_calm_max (15) / volatility_elevated_min (20) thresholds exactly like tasks/SWING_TASK.md's own Step 0.7 does ('calm' below 15, 'elevated' at or above 20, 'normal' in between -- this band follows CBOE's own published VIX-reading guidance: below ~12-15 is low/complacent, 15-20 is normal/historical-average, above ~20-30+ signals heightened fear/uncertainty/sharp-selloff risk). Also read operations/pending/vix_buy_big_state.json (only if its own 'date' field is today's date, otherwise ignore it as stale) for today's max_vix_today and touched_today -- it's sampled every 30 minutes all day by a separate job, so it gives a fuller intraday picture than this one fresh reading alone.

Right after the VIX line, add one plain-language 'Overall:' line classifying the day -- always state BOTH the VIX regime word and the direction word, never omit the regime word on a normal-VIX day. Direction word: 'Down Day' if SPY's or QQQ's day return is <= -1%; 'Up Day' if either is >= +1%; 'Flat Day' if neither crosses 1% either direction; 'Mixed Day' if one benchmark is up >=1% while the other is down >=1% at the same time (reuse the SPY/QQQ day-return figures computed below -- compute them once, use them in both places). Regime word, always present: 'Calm' (VIX <15), 'Normal' (15-20), 'Volatile' (>=20). Combine as '<Regime> <Direction> Day', e.g. 'Normal Down Day', 'Calm Up Day', 'Volatile Flat Day'. State it plainly as a single line: 'Overall: Normal Down Day.' -- no further explanatory sentence about why the prefix did or didn't apply.

Immediately under the Overall line, in 1-2 short sentences, name the real, concrete driver(s) behind today's market move -- a specific news event, data print, or macro move (e.g. a notable CEO change, a Fed decision, an inflation/jobs report, Treasury yields crossing a level), not a vague 'profit-taking' or 'risk-off sentiment' placeholder. Source this with a quick WebSearch (something like 'stock market today <date> why stocks rose/fell') and cite only what multiple results agree on. Skip this sentence entirely (don't force one) if the search turns up no clear single driver, or the day's move is too small to have an obvious cause.

Then, immediately after that (table comes right after the Overall+driver lines now, not after a separate market-conditions-methodology paragraph): the performance comparison table, same shape as reports/weekly/*.md's own benchmark table -- columns 'Last close (<prior date>)' / 'Today's close (<today>)' / 'Day return', rows Account (total_value, real money) / SPY / QQQ.

**Benchmark comparison methodology (same as reports/weekly/*.md's own benchmark section, used to produce the table above):** find the most recently dated reports/daily/*.md file that exists before today (by filename date, NOT a fixed one-calendar-day offset -- this correctly finds Friday's report when today is Monday). Pull a fresh get_portfolio (total_value, cash, pending_deposits).

Determine whether today's cash flow is clean: pending_deposits reads `$0.00 on this fresh pull, AND today's cash change (prior day's cash, from that prior report's own Combined summary, vs. today's fresh cash) is fully explained by today's own logged buy/sell dollar amounts across both sleeves (no unexplained jump). If clean: compute the account's day return as the actual total_value change -- (today's total_value minus that prior day's total_value) divided by that prior day's total_value -- this is the honest, directly-comparable figure, NOT the realized+unrealized snapshot sum, same preference reports/weekly/*.md's own benchmark section states explicitly. If NOT clean (a deposit/withdrawal settled today): fall back to the deposit-adjusted approximation -- today's combined realized P&L (from Section 4 below) plus (today's combined unrealized P&L total (also Section 4 below) minus that prior day's combined unrealized P&L total) -- expressed as a percentage of that prior day's total_value, clearly labeled as an approximation with the same caveat language weekly/monthly deposit-adjusted reports use (new capital only exposed to part of the day's price action).

For SPY/QQQ's own day return, do NOT use quote.adjusted_previous_close -- validated unreliable for a late-day run (it can already have rolled forward to reflect today's own close rather than the prior session's). Instead pull get_equity_historicals (day interval) for SPY and QQQ spanning from the prior trading day through today, and read each symbol's own settled daily close values directly for both days.

After the table, add the same hypothetical-dollar framing, kept brief: 'If <prior date>'s `$X had instead been parked in SPY: it would be worth `$Y today -- `$Z more/less than the account's actual `$W.' Same for QQQ. One line stating plainly whether the account out- or under-performed each benchmark today, by how many percentage points -- no additional restating-the-numbers context paragraph beyond that (the driver sentence above already covers the 'why'). If no prior reports/daily file exists yet, skip the comparison and clearly say why rather than guessing.

## Section 2: Momentum sleeve
Read every logs/jsonl/momentum/trade_log.jsonl line dated today, and config/strategies/momentum_trade_rules.json fresh. Cover: how many Momentum Scan/Momentum Execution cycles ran today (and any that failed or were skipped, with why); every buy/sell order actually attempted today (symbol, action, dollar amount or quantity, mode dry_run/live, placed true/false, fill price if filled, and reason for any stop_loss/take_profit/conviction_trim/rotation/exit_existing sell); today's realized P&L in dollars (get_realized_pnl span=day for this account, asset_classes=[equity]); current open positions -- using the ownership check above, momentum-owned symbols only -- with entry price (average_buy_price), the regular-session current price per the sourcing rule above, and unrealized P&L in dollars and percent.

## Section 3: Swing sleeve
Read every logs/jsonl/swing/trade_log_swing.jsonl line dated today, and config/strategies/swing_trade_rules.json fresh -- state explicitly which execution.mode (dry_run or live) was actually in effect today, since this sleeve may be transitioning between the two. Cover: how many swing cycles ran today (and any that failed or were skipped, with why); every long/short signal detected (symbol, side, source -- watchlist or supplementary market scan); conviction_filter results split into traded vs. sat-idle with reasons; every buy/sell order actually attempted today (symbol, action, dollar amount, mode, placed true/false, and reason for any stop_loss/time_exit/take_profit/rotation exit); today's realized P&L in dollars from any exits; current open positions -- using the ownership check above, swing-owned symbols only -- (from operations/tests/dry_run_positions.json if execution.mode is still dry_run, or get_equity_positions if live) with entry price, the regular-session current price per the sourcing rule above, and unrealized P&L in dollars and percent; any rotation activity (rotated-out/rotated-in symbols and why) and any wash-sale-guard blocks today.

## Section 4: Combined summary
Total realized P&L today across momentum + swing (both real money), in dollars -- this must equal get_realized_pnl's own account-wide total for the day. Total unrealized P&L across momentum + swing's currently open real positions, in dollars (sum of Section 2's and Section 3's own tables, so a symbol is never double-counted or dropped) -- directly comparable to get_portfolio's real numbers below. This account's overall state (get_portfolio total_value and cash) for context. NOTE: Section 1 above needs this section's realized/unrealized totals and fresh get_portfolio figures for its own benchmark math -- compute them (mentally or via the same tool calls) before writing Section 1's text, even though Section 1 is written first in the final document.

## Appendix (only when something needs the operator's attention -- omit entirely on a quiet day)
Per the DOCUMENT STRUCTURE note above: any ownership-check surprise, data-integrity finding, unattributed position, or other anomaly worth flagging goes here, after Section 4, as terse bullets -- not as prose before Section 1.

Quote the actual logged numbers precisely -- don't estimate or round anything the log already states exactly. Get a real timestamp (TZ='$DeployTz' date +'%Y-%m-%d %H:%M:%S') for the report's own closing timestamp line. reports/ is gitignored -- this repo is meant to be shared across more than one person's own account/deployment, so per-account reports stay local-only -- do NOT commit or push this file; write and save it locally and stop. If a needed tool is unavailable, still write and save whatever you can, and clearly report exactly what failed rather than silently giving up or fabricating results.
"@

$LogFile = Join-Path $LogDir "daily-report-$Stamp.log"

& $ClaudeBin -p $ReportPrompt --dangerously-skip-permissions --max-budget-usd 8 --output-format text *>> $LogFile
Add-Content -Path $LogFile -Value "exit_code=$LASTEXITCODE"

# Email the report file directly off disk -- deterministic, independent of
# the claude -p step above (which no longer commits/pushes this file --
# reports/ is gitignored per-account state, see the prompt above). Reads
# SMTP creds from config/local/email.env (gitignored; copy from
# email.env.example and fill in real values to enable this).

function Send-ReportEmail {
    param(
        [Parameter(Mandatory)] [string] $ReportFile,
        [Parameter(Mandatory)] [string] $LogFile,
        [string] $ReportLabel
    )
    $EmailEnv = Join-Path $RepoRoot 'config\local\email.env'
    if ((Test-Path $ReportFile) -and (Test-Path $EmailEnv)) {
        Get-Content $EmailEnv | ForEach-Object {
            $line = $_.Trim()
            if ($line -eq '' -or $line.StartsWith('#')) { return }
            $idx = $line.IndexOf('=')
            if ($idx -lt 1) { return }
            $name = $line.Substring(0, $idx).Trim()
            $value = $line.Substring($idx + 1).Trim()
            [System.Environment]::SetEnvironmentVariable($name, $value, 'Process')
        }
        $sendScript = Join-Path $RepoRoot 'scripts\python\send_report_email.py'
        if ($ReportLabel) {
            & python $sendScript $ReportFile $ReportLabel *>> $LogFile
        } else {
            & python $sendScript $ReportFile *>> $LogFile
        }
    } else {
        $reportExists = Test-Path $ReportFile
        $envExists = Test-Path $EmailEnv
        Add-Content -Path $LogFile -Value "email skipped: report_file_exists=$reportExists email_env_exists=$envExists"
    }
}

$ReportFile = Join-Path $RepoRoot "reports\daily\$Today.md"

# Windows-deployment addition (2026-12-02): deterministic paper-P&L section (daily + WTD +
# since start) from operations/dry_run/, inserted as "Section 5" before the email goes out.
# Pure Python, no broker calls, no extra claude budget. Harmless once live (shows $0 / history).
if (Test-Path $ReportFile) {
    & python (Join-Path $RepoRoot 'scripts\python\dry_run_performance.py') --repo $RepoRoot --date $Today --insert-into $ReportFile *>> $LogFile
}

# Promo footer (operator request): appended once per file, after the dry-run section so a
# re-run of the same day's file never duplicates it. No "---" of its own, so it can't be
# mistaken by dry_run_performance.py's own "insert before the trailing ---" logic above.
if ((Test-Path $ReportFile) -and -not (Select-String -Path $ReportFile -SimpleMatch 'Enjoy the trading so far?' -Quiet)) {
    Add-Content -Path $ReportFile -Encoding utf8 -Value "`n**Enjoy the trading so far?** Sharing it — an installation guide, your own results, even a livestream of it trading — on social media or anywhere else is genuinely welcome and appreciated. The only ask: mention **Renway AI Lab** and link back to this project: [github.com/RenwayAILab/automated-ai-trading-bot](https://github.com/RenwayAILab/automated-ai-trading-bot)"
}

Send-ReportEmail -ReportFile $ReportFile -LogFile $LogFile
