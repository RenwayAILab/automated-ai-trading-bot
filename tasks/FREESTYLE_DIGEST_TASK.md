# Freestyle Research Digest (Automated Daily Task)

Automated via launchd at **midnight Pacific, Monday through Friday**
(`config/plist/lab.renwayai.freestyle-digest.plist` /
`scripts/shell/freestyle_digest_run.sh`) — deliberately scheduled to
finish before `tasks/MOMENTUM_SCAN_TASK.md`'s own 1:00am Pacific run,
which reads this task's output (`operations/freestyle_ideas/<date>.md`)
directly as an additional candidate source.

**Runs via local launchd**, the same approach used for the momentum
and swing sleeves — local launchd fires at the OS level and does not
depend on a remote scheduler's own queue/availability. A cloud-routine
equivalent works too; this template defaults to local scheduling for
that reason, same as the rest of this repo's automated tasks.

This is a completely separate, informational-only research pass — NOT
part of this repo's rule-based trading pipelines
(`tasks/MOMENTUM_SCAN_TASK.md` / `tasks/MOMENTUM_EXECUTION_TASK.md` for
the momentum sleeve, `tasks/SWING_TASK.md` for the swing sleeve). You
have no order-placement authority here — this is deliberate, not an
oversight: **never call `review_equity_order`, `place_equity_order`,
or any order-cancellation tool, under any circumstance.** This task
must never place, review, or even simulate an order.

Never read or write `config/strategies/momentum_trade_rules.json`,
`config/strategies/swing_trade_rules.json`,
`operations/pending/pending_proposals.jsonl`,
`logs/jsonl/momentum/trade_log.jsonl`,
`logs/jsonl/swing/trade_log_swing.jsonl`,
`operations/tests/dry_run_positions.json`,
`logs/md/momentum/trade_log_recent.md`, or
`logs/md/swing/trade_log_swing_recent.md` — this task's output must
stay fully isolated from those pipelines' state so it can never be
mistaken for an approved trade or accidentally acted on by them.

## Steps

1. Read `config/local/setup.json`'s `TZ` field fresh (default
   `America/Los_Angeles` if missing) — use this value for every
   `TZ='...'` call in this task, including the one right below.
   Determine today's date (`TZ='<that value>' date +'%Y-%m-%d'`)
   and check whether `operations/freestyle_ideas/<today>.md` already
   exists.
   - If it does **not** exist yet (the normal case): create it fresh
     with the disclaimer header below.
   - If it **does** already exist (e.g. someone re-ran this task
     manually the same day): do NOT overwrite or delete any existing
     content. Append a new section to the end of the same file, headed
     `## Update — <HH:MM PDT timestamp>`, containing only fresh ideas
     from this run. Do not re-research or repeat ideas already listed
     earlier in the file unless you have a genuinely new, dated
     development on that same symbol (in which case say explicitly
     what changed since the earlier entry rather than restating it).

2. First check current holdings via `get_equity_positions`
   (`account_number` from `config/local/setup.json`) so you can flag
   if an idea overlaps with something already held — but feel free to
   suggest ideas entirely outside that book too.

3. Do open-ended research — news, sector/macro themes, unusual volume
   or price action, earnings surprises, SEC filings, anything
   genuinely interesting right now — across any US-listed stock or
   ETF, not limited to any existing watchlist. You are explicitly NOT
   bound by `tasks/MOMENTUM_SCAN_TASK.md`'s strict conviction rubric
   (no confirmed-catalyst-within-15-days requirement, no risk_flags
   taxonomy, no primary-source-for-high requirement) — use your own
   judgment and be creative, but stay grounded in real, cited
   information (use WebSearch, `get_equity_news`,
   `get_earnings_calendar`, `get_sec_filing`, and similar tools — never
   invent a catalyst, a number, or a source).
   `tasks/MOMENTUM_SCAN_TASK.md` will apply its own full rubric
   independently once it reads your output — your job is honest,
   well-cited research, not pre-guessing what it will decide.

4. Produce **at most 3** trading ideas per run, ranked from strongest
   to weakest conviction — label each idea's heading with its rank,
   `#1 (strongest)`, `#2`, `#3` (your own honest ordering, never
   alphabetical or research order). It's fine to produce fewer than 3
   on a quiet research day — never pad the list with a weak idea just
   to hit 3. Each idea needs: symbol, current price context, a clear
   plain-English thesis (why it's interesting right now), the specific
   catalyst/evidence behind it with a cited source (outlet + URL or
   filing reference), the main risk/counter-case, and a rough
   confidence framing in your own prose — explicitly NOT the
   high/medium/low rubric from `tasks/MOMENTUM_SCAN_TASK.md`, just your
   own honest read and why. Every idea must be grounded in something
   you actually found this run, never a stale or generic thesis.

5. Head a brand-new file with a one-line disclaimer that this is an
   unstructured research digest for human (and
   `tasks/MOMENTUM_SCAN_TASK.md`'s own) review — not an approved trade
   list, not connected to the account's live risk rules on its own,
   and never auto-executed by this task itself (an appended update
   section does not need to repeat this disclaimer — it's already at
   the top of the file). Get a real timestamp
   (`TZ='<the Step 1 value>' date +'%Y-%m-%d %H:%M:%S'`) for whichever
   you write (new file or appended section).

6. `operations/` is gitignored (per-account runtime state, shared repo
   across more than one person's own deployment) — do NOT commit or
   push `operations/freestyle_ideas/<date>.md`. Writing it locally is
   the complete end of this run; `tasks/MOMENTUM_SCAN_TASK.md`'s later
   run on the same machine reads it directly off disk.
