# Part of RenwayAiLab -- Windows PowerShell equivalent of
# scripts/shell/monitor_cron_run.sh. One-shot launcher invoked by the
# monitor-only scheduled task twice each weekday (6:40am and 12:40pm
# PT). NOT part of the trading logic itself -- see tasks/MONITOR_TASK.md
# for that. This script only exists to give Task Scheduler a single,
# quotation-safe command to call. Deliberately mirrors
# swing_cron_run.ps1's structure, but points at the lightweight
# sell-only spec and uses a smaller budget since a monitor tick never
# scans a watchlist, never searches news, and never sizes a new entry.
#
# Assumes the `claude` CLI (Claude Code) is installed and resolves on
# PATH -- see scripts/windows/README.md for setup. Schedule times are
# PT -- make sure this machine's Windows clock/timezone matches, or
# adjust install_tasks.ps1's trigger times to the equivalent local time.
#
# The budget cap (--max-budget-usd below) needs enough headroom to
# cover a heavy cycle all the way through Step 4's log-write -- see
# scripts/shell/monitor_cron_run.sh's own copy of this note for why
# (a cycle that exhausts its budget mid-run can have already placed a
# live order with no record of it in the log).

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

$LogFile = Join-Path $LogDir "monitor-cron-$Stamp.log"

$BasePrompt = @'
Run tasks/MONITOR_TASK.md for this cycle now, in full, per its own spec -- it is fully self-contained; do NOT open tasks/MOMENTUM_EXECUTION_TASK.md or tasks/SWING_TASK.md this cycle, tasks/MONITOR_TASK.md's own text is the complete and authoritative spec for every check this cycle runs. Read config/strategies/momentum_trade_rules.json and config/strategies/swing_trade_rules.json fresh -- never cached, never assume unchanged from a prior cycle. This cycle is SELL-SIDE ONLY across both sleeves: never open a new position, never top up, never scan for signals, never run rotation or conviction-trim -- only stop-loss, take-profit, and (swing) time-exit checks on positions already open. Follow each sleeve's own live-order gate exactly, using whatever that sleeve's own risk-rules file says execution.mode actually is this cycle -- only place a real order if every one of that gate's conditions genuinely holds; never place one otherwise, and never change execution.mode, starting_capital_usd_confirmed_by_deposit, dry_run_trial_end_date, or any other value in config/strategies/momentum_trade_rules.json/config/strategies/swing_trade_rules.json yourself. Follow tasks/MONITOR_TASK.md Step 4's logging policy exactly: write logs/jsonl/momentum/trade_log.jsonl/logs/jsonl/swing/trade_log_swing.jsonl, and both logs/md/momentum/trade_log_recent.md/logs/md/swing/trade_log_swing_recent.md every cycle regardless, even on a quiet tick where every check came back hold_monitor across both sleeves. logs/ and operations/ are gitignored -- this repo is meant to be shared across more than one person's own account/deployment, so per-account trade logs and state stay local-only -- do NOT commit or push them; writing the files locally is the complete end of this step.

Token-efficiency requirements for this cycle (a quiet tick was measured burning 5-8 million tokens, almost entirely avoidable overhead, not the actual position checks): (1) logs/jsonl/momentum/trade_log.jsonl and logs/jsonl/swing/trade_log_swing.jsonl are large and grow daily -- when a step needs a symbol's recent history (ownership split, most-recent take-profit-tier/52wk-exit-fired lookup, sell-reentry-lock, wash-sale window), use a targeted shell search (e.g. grep '"symbol": "<SYM>"' logs/jsonl/momentum/trade_log.jsonl | tail -N, or grep -c/grep -B/-A as needed) via Bash instead of the Read tool on the whole file -- never Read either file in full this cycle. (2) Pull get_equity_quotes ONCE for every symbol you need this cycle (one call, all symbols) and get_equity_positions ONCE, and reuse those results for every sleeve's checks rather than re-fetching per symbol or per sleeve. (3) Write each output file (logs/jsonl/momentum/trade_log.jsonl append, logs/jsonl/swing/trade_log_swing.jsonl append, logs/md/momentum/trade_log_recent.md, logs/md/swing/trade_log_swing_recent.md) with ONE Write/Edit call per file covering everything this cycle has to say, not one call per log line or per section -- EXCEPT order lines and operations/pending/sells_today.json, which tasks/MONITOR_TASK.md Step 4 requires writing immediately when placed/filled, not batched into that one call, since a crashed cycle could otherwise place a live order and lose it from the log entirely if that write is deferred (see that step's own note). (4) Open tasks/MONITOR_TASK.md exactly once this cycle and never tasks/MOMENTUM_EXECUTION_TASK.md/SWING_TASK.md at all -- tasks/MONITOR_TASK.md's own text is self-contained and authoritative for this cycle -- and do not re-read config/strategies/momentum_trade_rules.json/config/strategies/swing_trade_rules.json a second time once you've read them fresh at the start. (5) Use scripts/python/stop_loss.py and scripts/python/take_profit.py's --batch mode (reads a JSON array of positions from stdin, one Bash call for every position that needs a check this cycle) instead of one Bash call per symbol per script -- this was still measured costing 5-8M tokens/cycle after the other fixes here, because turn count drives cost roughly quadratically (every extra turn resends the accumulated conversation). See tasks/MONITOR_TASK.md's own token-efficiency note or either script's docstring for the exact JSON shape -- verified byte-identical to the single-position CLI mode. None of this changes what gets checked, triggered, or logged -- it only changes how many tool calls and how much file content it takes to get there.
'@

& $ClaudeBin -p $BasePrompt --dangerously-skip-permissions --max-budget-usd 8 --output-format text *>> $LogFile
Add-Content -Path $LogFile -Value "exit_code=$LASTEXITCODE"
