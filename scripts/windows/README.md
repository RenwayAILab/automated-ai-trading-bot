# Windows deployment

PowerShell equivalents of `scripts/shell/*.sh` + Windows Task Scheduler
in place of macOS `launchd`. Same task specs (`tasks/*.md`), same
config files (`config/strategies/*.json`), same `claude -p ...` invocations
with the same prompts and budgets — only the launcher mechanics differ.

Every `.ps1` file here mirrors one `.sh` file in `scripts/shell/` 1:1
(prompt text, budget cap, log-file naming). If a `tasks/*.md` spec or a
`config/strategies/*.json` rule ever changes, re-check the matching `.ps1`
here stayed in sync — there's no shared code between the two, so a fix
made only on one side silently drifts from the other.

**Important scope note:** this only ports the *launcher* layer — the
PowerShell script that fires `claude -p "..."` on a schedule. The task
specs it hands to Claude (`tasks/*.md`) and some of the prompt text
inside these `.ps1` files themselves still contain Unix-style commands
written for the macOS deployment — e.g. `TZ='America/Los_Angeles' date +'%Y-%m-%d'`
and `python3 scripts/python/...`. Those run through Claude Code's own
Bash tool *during* a cycle, not through this launcher, so porting the
launcher alone doesn't make them Windows-native. For these to work:
- Claude Code needs a bash-compatible shell available for its Bash
  tool — on Windows this is normally **Git for Windows** (installs
  `bash.exe`/Git Bash), which Claude Code can detect and use. Install
  it if you don't already have it.
- Git Bash ships GNU coreutils, so GNU-style `date` syntax (`date +'%Y-%m-%d'`,
  `TZ=... date ...`) works the same as it does on Linux — unlike the
  one BSD-only exception already handled for you (`date -v-4d`, macOS'
  own dialect), which `weekly_report_run.ps1` avoids entirely by using
  PowerShell's own `(Get-Date).AddDays(-4)` instead.
- `python3` vs `python`: the task files/prompts say `python3` (the mac
  convention); Windows' usual convention is `python`. If Claude's Bash
  tool on this machine only resolves `python`, not `python3`, either
  install the
  [Microsoft Store Python build](https://apps.microsoft.com/detail/9nq7512cxl7t?hl=en-US&gl=US)
  (provides both `python` and `python3` on `PATH`), or add a `python3`
  shim yourself (e.g. a small `python3.cmd` on `PATH` that calls
  `python %*`) so the task files don't need editing.
This hasn't been exercised end-to-end on a real Windows box yet — budget
time to watch the first few real cycles' logs for exactly this class of
command-not-found/wrong-syntax failure before trusting it unattended.

## Before you run anything

**1. Set up your own account, not this deployment's.** This repo's
`config/strategies/momentum_trade_rules.json` / `swing_trade_rules.json` are
checked into git and currently set `execution.mode: "live"` for the
account that's actually been running — cloning this repo gives you
those same files. **Before installing any scheduled task:**
- Copy `config/local/setup.json.example` → `config/local/setup.json`
  and fill in your own `account_number`, `starting_capital_usd`
  (net deposits, not live value), and watchlist. This file is
  gitignored — it never gets committed, by design, since it's
  per-deployment.
  - Its `TZ` field (default `America/Los_Angeles`) controls what
    timezone the daily/weekly reports, VIX watcher, and freestyle
    digest stamp their dates/timestamps with — change it if you want
    those on something other than Pacific time. This is separate from
    step 3 below (this machine's actual clock/timezone, which the
    Task Scheduler trigger times fire by) — changing `TZ` here does
    **not** retime any scheduled task.
- In both `config/strategies/momentum_trade_rules.json` and
  `config/strategies/swing_trade_rules.json`, set `execution.mode` to
  `"dry_run"` until you've watched it screen and reason for a while.
  Only flip to `"live"` yourself, by hand, once you trust the output —
  see the root `README.md`'s "What this does and doesn't solve"
  section before pointing this at real money.
- `execution.dry_run_min_cycles_before_live` gates how many dry-run
  cycles must log before a live order becomes possible even after you
  flip the switch — don't lower it to rush past this.

**2. Install prerequisites:**
- **Node.js** (for `npm`), then `npm install -g @anthropic-ai/claude-code`
  so the `claude` CLI resolves on `PATH`. Confirm with `claude --version`
  in a fresh terminal.
- **Python 3** — the
  [Microsoft Store Python build](https://apps.microsoft.com/detail/9nq7512cxl7t?hl=en-US&gl=US)
  is the one to use here, not the plain python.org installer or
  `winget install Python.Python.3`: this repo needs **both** names to
  resolve — `python` for the handful of `.ps1` scripts that call it
  directly (`archive_cron_run.ps1`, `daily_report_run.ps1`,
  `weekly_report_run.ps1`), and `python3` for Claude's Bash tool
  during a cycle, which calls `scripts/python/*.py` as `python3` (the
  mac convention baked into the task files/prompts — see the
  `python3` vs `python` note above). The Microsoft Store build
  registers both on `PATH`; python.org/`winget` only give you
  `python`, leaving the `python3` calls failing until you add a
  `python3` shim yourself. Confirm both resolve: `python --version`
  and `python3 --version`.
- PowerShell's execution policy needs to allow running local scripts.
  `install_tasks.ps1` launches each job via `powershell.exe -ExecutionPolicy Bypass`,
  so Task Scheduler itself doesn't need a policy change — but if you
  want to run any `.ps1` file here directly from a terminal to test it,
  you'll either need `-ExecutionPolicy Bypass` on that invocation too,
  or `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` once.
- (Optional, for the emailed daily/weekly report) copy
  `config/local/email.env.example` → `config/local/email.env` and fill
  in real SMTP values. Leave it missing and both report scripts just
  skip the email step (logged as `email skipped: ...`), same as the
  mac side.

**3. Check this machine's timezone.** Every schedule below is written
in Pacific Time (`America/Los_Angeles`), matching the macOS
deployment's actual `config/plist/lab.renwayai.*.plist` fire times
exactly (pulled straight from each plist's `StartCalendarInterval`, not
from a prose comment — comments can drift, the plists are the source
of truth). Windows Task Scheduler fires by this machine's **local**
clock. The simplest fix is just setting this machine's Windows
timezone to Pacific. If you'd rather keep the machine on its own local
timezone and have the schedule itself run at the equivalent local
times, don't hand-edit the time strings yourself — `install_tasks.ps1`'s
fire times, the `TZ='America/Los_Angeles' date ...` calls baked into
several `.ps1` prompts' own Bash-tool instructions, and the
market-hours-relative reasoning in a few task specs all need to move
together, and a strict hour offset isn't even correct across a
DST transition the two zones don't share at the same time. Hand this
whole task to your own local Claude Code client instead — point it at
this repo and ask it to retime every schedule from `America/Los_Angeles`
to your actual timezone, consistently across `config/plist/`,
`scripts/windows/install_tasks.ps1`, and any `TZ=...`/market-hours
logic in `scripts/shell/`, `scripts/windows/*.ps1`, and `tasks/*.md` —
the same way this repo's own schedule changes have always been made,
reviewed as a diff before being applied.

## Installing the scheduled tasks

```powershell
cd scripts\windows
.\install_tasks.ps1
```

Registers 13 tasks under Task Scheduler folder `\RenwayAiLab\`. Safe to
re-run — it unregisters and replaces any existing `RenwayAiLab` task by
name first, rather than erroring on a duplicate.

By default each task is registered to run **only while you're logged
on** (no stored password needed) — fine for a home PC that's normally
logged in during market hours. To have tasks fire even while logged
out/locked, re-run with `-RunWhenLoggedOff`, which prompts for your
Windows credentials once per task (stored by Task Scheduler itself, not
by this script).

Verify: `Get-ScheduledTask -TaskPath '\RenwayAiLab\'` — all 13 should
show `Ready`. Run one on demand to test it before waiting for its real
fire time: `Start-ScheduledTask -TaskName 'Monitor' -TaskPath '\RenwayAiLab\'`,
then check `logs\runtime\monitor-cron-*.log` for the result.

To remove everything: `.\uninstall_tasks.ps1`.

## Schedule (Pacific Time, weekdays unless noted)

| Task | Script | Fires |
|---|---|---|
| MarketWarmup | `market_warmup_cron_run.ps1` | 5:30am |
| FreestyleDigest | `freestyle_digest_run.ps1` | 12:00am |
| MomentumScan | `momentum_scan_cron_run.ps1` | 1:00am |
| MomentumExecution | `momentum_execution_cron_run.ps1` | 6:50am, 12:15pm |
| Monitor | `monitor_cron_run.ps1` | 6:40am, 12:40pm |
| Swing | `swing_cron_run.ps1` | 7:20am, 11:50am |
| SwingWatchlist | `swing_watchlist_run.ps1` | 5:00pm |
| VixWatch | `vix_watch_run.ps1` | every 30min, 6:30am–1:00pm |
| MomentumPaperExits | `momentum_paper_exits_run.ps1` | 7:45am, 12:45pm (dry_run only; paper stop-loss/take-profit for momentum) |
| DryRunLedger | `dry_run_ledger_run.ps1` | 1:05pm |
| DailyReport | `daily_report_run.ps1` | 1:15pm |
| WeeklyReport | `weekly_report_run.ps1` | Friday 1:30pm |
| Archive | `archive_cron_run.ps1` | Sunday 3:00am |

## What's different from the macOS side

- **Repo location isn't hardcoded on either side.** These `.ps1`
  scripts resolve the repo root from their own location
  (`$PSScriptRoot`); the mac `.sh` scripts do the same via
  `${BASH_SOURCE[0]}`. Neither side needs a path hand-edited wherever
  you clone the repo.
- **One-step reinstall on both sides.** Re-running `install_tasks.ps1`
  after editing a schedule time safely replaces any already-registered
  task; `scripts/shell/install_tasks.sh` does the same on the mac side
  (bootout-then-bootstrap each LaunchAgent internally) — one script
  invocation either way, no separate unload/reload dance.
- **Logged-on-only by default**, as noted above — the mac side's
  LaunchAgents run regardless of whether a GUI session is active (a
  macOS user-level `launchd` job behaves that way without needing
  special configuration); Windows Task Scheduler needs the
  `-RunWhenLoggedOff` flag and stored credentials for the equivalent.
- **Not yet run on a real Windows machine.** These were ported and
  checked for correct PowerShell syntax/structure and for faithful,
  byte-verified prompt text against the macOS originals, but haven't
  had a live test cycle against the actual Claude Code CLI + Task
  Scheduler on Windows yet. Run a few jobs on demand (`Start-ScheduledTask`)
  and check their logs before trusting the full schedule unattended,
  the same caution the mac side's own dry-run period asks for.
