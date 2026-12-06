"""Dry-run (paper) performance -- daily and week-to-date, as a Markdown report section.

Part of RenwayAiLab. Pure stdlib, no broker calls. Reads only what's already on disk:
  operations/dry_run/ledger.jsonl                 paper buys (ask) / sells (bid), from dry_run_ledger.py
  operations/dry_run/momentum_paper_exits.jsonl   momentum "mark" lines (bid), ~7:45am + ~12:45pm PT
  logs/jsonl/swing/trade_log_swing.jsonl          swing "stop_loss" lines (current_price), each swing cycle

Mark-to-market accounting, per sleeve, for a period [start_date, end_date]:
  P&L = value_at_end - value_before_start - paper_buys_in_period + paper_sells_in_period
where value = paper quantity held x the latest known price (latest mark OR paper trade price,
whichever is more recent) at or before that day's end. "Daily" is end_date only; "WTD" starts
on the Monday of end_date's week. Percentages are of config/local/setup.json starting_capital_usd.

Usage (from repo root):
  python scripts/python/dry_run_performance.py --date 2026-12-02                 # print section
  python scripts/python/dry_run_performance.py --date 2026-12-02 --insert-into reports/daily/2026-12-02.md

Weekly (--week): one row per trading day Monday..--date with each sleeve's paper P&L, every open
paper position marked at that day's official close, next to SPY and QQQ close-to-close returns,
plus a "$capital in SPY/QQQ instead" comparison. Closes come from Yahoo's public chart API
(symbols only; nothing account-specific is sent); a failed fetch skips the comparison cleanly.
  python scripts/python/dry_run_performance.py --week --date 2026-12-04 --insert-into reports/weekly/2026-11-30_to_2026-12-04.md

--insert-into places the section before '## Appendix' if present, else before the trailing
'---' footer, else at the end; re-running replaces the section rather than duplicating it.
The ledger is refreshed first (runs dry_run_ledger.py) so late paper trades/marks are included.

Gated on execution.mode: if both config/strategies/momentum_trade_rules.json and
swing_trade_rules.json read execution.mode == "live", there's nothing to report, so the
section is skipped (and removed from --insert-into if one was left over from a dry_run day).
"""

import argparse
import json
import os
import re
import subprocess
import sys
import urllib.request
from datetime import date, datetime, timedelta, timezone

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from dry_run_ledger import PAPER_EXITS, ct_timestamp, num, read_jsonl  # noqa: E402

SECTION_TITLE = "## Section 5: Dry-run (paper) performance"
WEEKLY_TITLE = "## Section 5: Dry-run (paper) performance vs. SPY and QQQ"
BENCHMARKS = ("SPY", "QQQ")
SWING_LOG = "logs/jsonl/swing/trade_log_swing.jsonl"


def load_marks(root):
    """[(sleeve, symbol, date, ts, price, basis)] from both sleeves' own logs."""
    marks = []
    for e in read_jsonl(os.path.join(root, PAPER_EXITS)):
        if e.get("stage") == "mark" and e.get("symbol") and num(e.get("quote_bid")):
            marks.append(("momentum", e["symbol"], e.get("date", ""), ct_timestamp(PAPER_EXITS, e) or "",
                          num(e["quote_bid"]), "bid"))
    for e in read_jsonl(os.path.join(root, SWING_LOG)):
        if e.get("stage") == "stop_loss" and e.get("symbol") and num(e.get("current_price")):
            marks.append(("swing", e["symbol"], e.get("date", ""), e.get("timestamp", "") or "",
                          num(e["current_price"]), "last"))
    return marks


def replay(ledger, through):
    """Paper quantity per (sleeve, symbol) after applying every ledger row dated <= through."""
    qty, cost = {}, {}
    for r in sorted(ledger, key=lambda r: (r["date"] or "", r["timestamp"] or "")):
        if (r["date"] or "") > through or r["quantity"] is None or r["price"] is None:
            continue
        k = (r["sleeve"], r["symbol"])
        q, c = qty.get(k, 0.0), cost.get(k, 0.0)
        if r["action"] == "buy":
            qty[k], cost[k] = q + r["quantity"], c + r["quantity"] * r["price"]
        else:
            sold = min(r["quantity"], q)
            if q > 0:
                cost[k] = c * (1 - sold / q)
            qty[k] = q - sold
    return {k: (q, cost[k]) for k, q in qty.items() if q > 1e-6}


def latest_price(k, through, ledger, marks):
    """Most recent (date, ts, price, basis) at or before end of `through`: a mark or a paper trade."""
    best = None
    for s, sym, d, ts, px, basis in marks:
        if (s, sym) == k and d <= through and (best is None or (d, ts) > best[:2]):
            best = (d, ts, px, basis)
    for r in ledger:
        if (r["sleeve"], r["symbol"]) == k and (r["date"] or "") <= through and r["price"] is not None:
            cand = (r["date"], r["timestamp"] or "", r["price"], r["price_basis"] + " (trade)")
            if best is None or cand[:2] > best[:2]:
                best = cand
    return best


def value_at(sleeve, through, ledger, marks):
    held = replay(ledger, through)
    total, rows = 0.0, {}
    for k, (q, c) in held.items():
        if k[0] != sleeve:
            continue
        p = latest_price(k, through, ledger, marks)
        v = q * p[2] if p else c
        rows[k[1]] = {"qty": q, "cost": c, "price": p, "value": v}
        total += v
    return total, rows


def flows(ledger, sleeve, start, end, symbol=None):
    b = s = 0.0
    for r in ledger:
        if r["sleeve"] != sleeve or not (start <= (r["date"] or "") <= end) or r["amount_usd"] is None:
            continue
        if symbol and r["symbol"] != symbol:
            continue
        if r["action"] == "buy":
            b += r["quantity"] * r["price"]
        else:
            s += r["quantity"] * r["price"]
    return b, s


def day_before(d):
    return (date.fromisoformat(d) - timedelta(days=1)).isoformat()


def money(x):
    return ("+" if x > 0.004 else "-" if x < -0.004 else "") + f"${abs(x):,.2f}"


def pct(x):
    return f"{x * 100:+.2f}%"


def period_pnl(ledger, marks, sleeve, start, end):
    v0, r0 = value_at(sleeve, day_before(start), ledger, marks)
    v1, r1 = value_at(sleeve, end, ledger, marks)
    b, s = flows(ledger, sleeve, start, end)
    per = {}
    for sym in set(r0) | set(r1) | {r["symbol"] for r in ledger if r["sleeve"] == sleeve and start <= (r["date"] or "") <= end}:
        sb, ss = flows(ledger, sleeve, start, end, sym)
        per[sym] = r1.get(sym, {}).get("value", 0) - r0.get(sym, {}).get("value", 0) - sb + ss
    return v1 - v0 - b + s, b, s, per, r1


def build_section(root, d):
    ledger = read_jsonl(os.path.join(root, "operations", "dry_run", "ledger.jsonl"))
    marks = load_marks(root)
    try:
        cap = float(json.load(open(os.path.join(root, "config", "local", "setup.json")))["starting_capital_usd"])
    except Exception:
        cap = None
    monday = (date.fromisoformat(d) - timedelta(days=date.fromisoformat(d).weekday())).isoformat()
    first = min((r["date"] for r in ledger if r["date"]), default=None)
    lines = [SECTION_TITLE, ""]
    if not ledger:
        lines += ["No paper trades in operations/dry_run/ledger.jsonl yet.", ""]
        return "\n".join(lines)

    def p_of(x):
        return pct(x / cap) if cap else "n/a"

    lines += [f"Paper trades only, no real money. Buys are booked at the ask and sells at the bid. Open positions are "
              f"valued at the latest mark that day: the momentum bid at about 12:45pm PT, or the swing last price from "
              f"its own cycles. Percentages are of the ${cap:,.0f} starting capital." if cap else "", "",
              f"| Sleeve | Today ({d}) | % | WTD (since {max(monday, first)}) | % | Since start ({first}) | % |",
              "|---|---|---|---|---|---|---|"]
    tot = [0.0, 0.0, 0.0]
    details = {}
    for sleeve in ("momentum", "swing"):
        dp, db, ds, dper, end_rows = period_pnl(ledger, marks, sleeve, d, d)
        wp, *_ = period_pnl(ledger, marks, sleeve, monday, d)
        ip, *_ = period_pnl(ledger, marks, sleeve, first, d)
        tot = [tot[0] + dp, tot[1] + wp, tot[2] + ip]
        details[sleeve] = (dp, db, ds, dper, end_rows)
        lines.append(f"| {sleeve.capitalize()} | {money(dp)} | {p_of(dp)} | {money(wp)} | {p_of(wp)} | {money(ip)} | {p_of(ip)} |")
    lines.append(f"| **Total** | **{money(tot[0])}** | {p_of(tot[0])} | **{money(tot[1])}** | {p_of(tot[1])} | "
                 f"**{money(tot[2])}** | {p_of(tot[2])} |")
    lines.append("")

    for sleeve, (dp, db, ds, dper, end_rows) in details.items():
        today_rows = [r for r in ledger if r["sleeve"] == sleeve and r["date"] == d]
        if not end_rows and not today_rows:
            lines += [f"**{sleeve.capitalize()}:** no paper positions and no paper trades today.", ""]
            continue
        lines.append(f"**{sleeve.capitalize()}:** today's paper buys were ${db:,.2f} and paper sells ${ds:,.2f}.")
        for r in today_rows:
            lines.append(f"- {r['timestamp']} CT: {r['action']} {r['symbol']}, {r['quantity']} @ ${r['price']:,.2f} "
                         f"({r['price_basis']}), ${r['amount_usd']:,.2f}" + (f", {r['reason']}" if r.get("reason") and not str(r["reason"]).startswith("dry_run") else ""))
        if end_rows:
            lines += ["", "| Symbol | Qty | Avg cost | Cost basis | Mark | Value | Unrealized | Today |",
                      "|---|---|---|---|---|---|---|---|"]
            for sym in sorted(end_rows):
                x = end_rows[sym]
                p = x["price"]
                mark = f"${p[2]:,.2f} {p[3]} {p[0]} {p[1][:5]}" if p else "unmarked"
                unr = x["value"] - x["cost"]
                lines.append(f"| {sym} | {x['qty']:.6f} | ${x['cost'] / x['qty']:,.2f} | ${x['cost']:,.2f} | {mark} | "
                             f"${x['value']:,.2f} | {money(unr)} ({pct(unr / x['cost'])}) | {money(dper.get(sym, 0))} |")
            stale = [s for s, x in end_rows.items() if not x["price"] or x["price"][0] < d]
            if stale:
                lines.append(f"\n_Not marked today, so the value carries the last known price: {', '.join(sorted(stale))}._")
        closed = [s for s, v in dper.items() if s not in end_rows]
        if closed:
            lines.append("\nClosed on paper today: " + ", ".join(f"{s} {money(dper[s])}" for s in sorted(closed)))
        lines.append("")

    lines.append("_Caveats: paper exits apply only stop-loss and take-profit (no SPY-rally, gap or conviction "
                 "trims). Momentum paper buys from 2026-12-01 to 2026-12-02 are restated "
                 "(operations/dry_run/ledger_overrides.json) to what live sizing would have allowed. Execution "
                 "re-bought repeat proposals as new positions until its dry-run paper-book overlay was added._")
    return "\n".join(lines) + "\n"

def fetch_closes(symbols, start, end):
    """{symbol: {date: official daily close}} from Yahoo's public chart API (no account data sent).
    Symbols that fail are left out; callers fall back to on-disk marks."""
    p1 = int(datetime.fromisoformat(start).replace(tzinfo=timezone.utc).timestamp())
    p2 = int((datetime.fromisoformat(end) + timedelta(days=1)).replace(tzinfo=timezone.utc).timestamp())
    out = {}
    for sym in symbols:
        url = (f"https://query1.finance.yahoo.com/v8/finance/chart/{sym.replace('.', '-')}"
               f"?period1={p1}&period2={p2}&interval=1d")
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
            res = json.load(urllib.request.urlopen(req, timeout=20))["chart"]["result"][0]
            closes = res["indicators"]["quote"][0]["close"]
            out[sym] = {datetime.fromtimestamp(t, timezone.utc).date().isoformat(): c
                        for t, c in zip(res["timestamp"], closes) if c is not None}
        except Exception as ex:  # noqa: BLE001 -- network/format problems just mean "no close"
            print(f"warning: no Yahoo closes for {sym}: {ex}", file=sys.stderr)
    return out


def close_value(sleeve, day, ledger, marks, closes):
    """Paper book value at `day`'s official close (fallback: latest on-disk mark/trade price)."""
    total, fallback = 0.0, []
    for (s, sym), (q, c) in replay(ledger, day).items():
        if s != sleeve:
            continue
        px = closes.get(sym, {}).get(day)
        if px is None:
            p = latest_price((s, sym), day, ledger, marks)
            px = p[2] if p else c / q
            fallback.append(sym)
        total += q * px
    return total, fallback


def build_weekly_section(root, d):
    ledger = read_jsonl(os.path.join(root, "operations", "dry_run", "ledger.jsonl"))
    marks = load_marks(root)
    try:
        cap = float(json.load(open(os.path.join(root, "config", "local", "setup.json")))["starting_capital_usd"])
    except Exception:
        cap = None
    end = date.fromisoformat(d)
    monday = (end - timedelta(days=end.weekday())).isoformat()
    lines = [WEEKLY_TITLE, ""]
    syms = sorted({r["symbol"] for r in ledger if r["symbol"]})
    closes = fetch_closes(list(BENCHMARKS) + syms, (end - timedelta(days=14)).isoformat(), d)
    spy = closes.get("SPY", {})
    days = sorted(x for x in spy if monday <= x <= d)
    prior = sorted(x for x in spy if x < monday)
    if not days or not prior or any(b not in closes for b in BENCHMARKS):
        lines += ["Benchmark closes couldn't be fetched (Yahoo chart API), so this comparison was skipped. "
                  "Re-run `python scripts/python/dry_run_performance.py --week --date "
                  f"{d} --insert-into <weekly report>` to fill it in.", ""]
        return "\n".join(lines)
    base = prior[-1]

    rows, prev = [], base
    tot = {"momentum": 0.0, "swing": 0.0}
    fallback_syms = set()
    for day in days:
        r = {"day": day}
        exposure = 0.0
        for sleeve in tot:
            v0, f0 = close_value(sleeve, prev, ledger, marks, closes)
            v1, f1 = close_value(sleeve, day, ledger, marks, closes)
            b, sl = flows(ledger, sleeve, day, day)
            # first period: trades between the base close and Monday are none (weekend)
            r[sleeve] = v1 - v0 - b + sl
            tot[sleeve] += r[sleeve]
            exposure += v1
            fallback_syms |= set(f1)
        r["exposure"] = exposure
        r["bench"] = {bm: closes[bm][day] / closes[bm][prev] - 1 for bm in BENCHMARKS
                      if day in closes[bm] and prev in closes[bm]}
        rows.append(r)
        prev = day

    def p_of(x):
        return pct(x / cap) if cap else "n/a"

    week_total = tot["momentum"] + tot["swing"]
    bench_week = {bm: closes[bm][days[-1]] / closes[bm][base] - 1 for bm in BENCHMARKS}
    lines += [f"Paper book only, no real money, {days[0]} to {days[-1]}. Each day's paper P&L marks every open "
              f"paper position at that day's **official close**, the same basis as SPY and QQQ, so the "
              f"columns compare like for like. Buys are booked at the ask and sells at the bid. Percentages "
              f"are of the ${cap:,.0f} starting capital. Benchmark returns are close to close from "
              f"{base}." if cap else "", "",
              "| Day | Momentum | Swing | Paper total | Paper % | SPY % | QQQ % | Paper exposure at close |",
              "|---|---|---|---|---|---|---|---|"]
    for r in rows:
        dn = date.fromisoformat(r["day"]).strftime("%a %m-%d")
        tp = r["momentum"] + r["swing"]
        lines.append(f"| {dn} | {money(r['momentum'])} | {money(r['swing'])} | {money(tp)} | {p_of(tp)} | "
                     + " | ".join(pct(r["bench"][bm]) if bm in r["bench"] else "n/a" for bm in BENCHMARKS)
                     + f" | ${r['exposure']:,.2f}" + (f" ({r['exposure'] / cap:.0%})" if cap else "") + " |")
    lines.append(f"| **Week** | **{money(tot['momentum'])}** | **{money(tot['swing'])}** | **{money(week_total)}** | "
                 f"**{p_of(week_total)}** | " + " | ".join(f"**{pct(bench_week[bm])}**" for bm in BENCHMARKS)
                 + " | |")
    lines.append("")
    if cap:
        paper_ret = week_total / cap
        lines.append(f"**Comparison:** the ${cap:,.0f} paper account ended the week at "
                     f"**${cap + week_total:,.2f}** ({pct(paper_ret)}).")
        for bm in BENCHMARKS:
            alt = cap * (1 + bench_week[bm])
            gap = (paper_ret - bench_week[bm]) * 100
            lines.append(f"- The same ${cap:,.0f} in **{bm}** from the {base} close would be worth **${alt:,.2f}**, "
                         f"so the paper book {'beat' if gap > 0 else 'trailed' if gap < 0 else 'matched'} {bm} by "
                         f"**{abs(gap):.2f} percentage points** (${abs(cap + week_total - alt):,.2f}).")
        avg_exp = sum(r["exposure"] for r in rows) / len(rows)
        lines.append(f"- Average paper exposure at the close was ${avg_exp:,.2f} ({avg_exp / cap:.0%} of capital); "
                     f"the rest sat in cash, which caps both gains and losses against a fully invested benchmark.")
        if avg_exp > 0:
            lines.append(f"- On deployed capital alone (week P&L / average exposure), the paper book returned "
                         f"about **{pct(week_total / avg_exp)}**. This is an approximation, not a time-weighted return.")
        lines.append("")
    notes = ["paper exits apply only stop-loss and take-profit (no SPY-rally, gap or conviction trims)",
             "momentum paper buys from 2026-12-01 to 2026-12-02 are restated (operations/dry_run/ledger_overrides.json) "
             "to what live sizing would have allowed"]
    if fallback_syms:
        notes.append(f"no official close was available for {', '.join(sorted(fallback_syms))} on at least one day, "
                     f"so the latest on-disk mark or trade price was used there")
    notes.append("this section uses closes, so it can differ slightly from the daily reports' Section 5, which marks "
                 "at the ~12:45pm PT momentum bid and the swing last price")
    lines.append("_Caveats: " + "; ".join(notes) + "._")
    return "\n".join(lines) + "\n"


def strip_section(path, title):
    """Remove an existing section (if present), without inserting a replacement."""
    if not os.path.exists(path):
        return
    text = open(path, encoding="utf-8").read()
    stripped = re.sub(re.escape(title) + r".*?(?=\n## |\n---\s*\n|\Z)", "", text, flags=re.S)
    if stripped != text:
        open(path, "w", encoding="utf-8", newline="\n").write(stripped.rstrip() + "\n")


def insert(path, section, title=SECTION_TITLE):
    text = open(path, encoding="utf-8").read() if os.path.exists(path) else ""
    text = re.sub(re.escape(title) + r".*?(?=\n## |\n---\s*\n|\Z)", "", text, flags=re.S).rstrip() + "\n"
    for pat in (r"\n## Appendix", r"\n---\s*\n(?!.*\n---\s*\n)"):
        m = re.search(pat, text, flags=re.S)
        if m:
            text = text[:m.start()] + "\n\n" + section + text[m.start():]
            break
    else:
        text += "\n" + section
    open(path, "w", encoding="utf-8", newline="\n").write(text)


def is_dry_run(root):
    """True if either sleeve's execution.mode is "dry_run" (the section has nothing to show
    once both are live). Unreadable/missing config defaults to True -- don't hide a diagnostic
    section just because a config read failed; that's a louder problem than a stray section."""
    for rel in ("config/strategies/momentum_trade_rules.json", "config/strategies/swing_trade_rules.json"):
        try:
            mode = json.load(open(os.path.join(root, rel), encoding="utf-8"))["execution"]["mode"]
        except Exception:
            return True
        if mode == "dry_run":
            return True
    return False


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--date", required=True, help="report date YYYY-MM-DD")
    ap.add_argument("--repo", default=".")
    ap.add_argument("--insert-into", help="Markdown report to insert/replace the section in")
    ap.add_argument("--no-refresh", action="store_true", help="skip re-running dry_run_ledger.py first")
    ap.add_argument("--week", action="store_true",
                    help="weekly section: day-by-day paper P&L at official closes vs SPY/QQQ, Monday..--date")
    a = ap.parse_args()
    root = os.path.abspath(a.repo)
    title = WEEKLY_TITLE if a.week else SECTION_TITLE

    if not is_dry_run(root):
        if a.insert_into:
            strip_section(a.insert_into, title)
            print(f"both sleeves are live -- dry-run performance section skipped/removed from {a.insert_into}")
        else:
            print("both sleeves are live -- dry-run performance section skipped")
        return

    if not a.no_refresh:
        subprocess.run([sys.executable, os.path.join(root, "scripts", "python", "dry_run_ledger.py"), "--repo", root],
                       check=False, stdout=subprocess.DEVNULL)
    section = build_weekly_section(root, a.date) if a.week else build_section(root, a.date)
    if a.insert_into:
        insert(a.insert_into, section, title)
        print(f"dry-run performance section written into {a.insert_into}")
    else:
        print(section)


if __name__ == "__main__":
    main()
