#!/usr/bin/env python3
"""Convert this repo's daily/weekly report markdown to an email-friendly HTML
fragment. Not a general markdown engine -- handles exactly the fixed subset
these reports actually use (h1/h2, **bold**, *italic*, `code`, pipe tables,
bullet lists, --- rules, plain paragraphs), with inline CSS since many email
clients strip <style> blocks. Kept dependency-free (stdlib only) since the
`markdown` package isn't installed and this subset is small and stable."""
import html
import re

_DOLLAR_RE = re.compile(r"[+\-−]\$[\d,]+\.?\d*|\$[\d,]+\.?\d*%?|[+\-−]\d+\.?\d*%")

_BODY_FONT = (
    "font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,"
    "Helvetica,Arial,sans-serif;"
)


def _color_numbers(text: str) -> str:
    """Wrap +/- dollar and percent figures in green/red spans."""

    def repl(m):
        tok = m.group(0)
        if tok.startswith("+"):
            color = "#1a7f37"
        elif tok.startswith("-") or tok.startswith("−"):
            color = "#cf222e"
        else:
            return tok
        return f'<span style="color:{color};font-weight:600;">{tok}</span>'

    return _DOLLAR_RE.sub(repl, text)


def _inline(text: str) -> str:
    text = html.escape(text, quote=False)
    text = re.sub(r"`([^`]+)`", lambda m: (
        f'<code style="background:#f1f3f5;padding:1px 5px;border-radius:3px;'
        f'font-size:0.92em;">{m.group(1)}</code>'
    ), text)
    text = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", text)
    text = re.sub(r"(?<!\*)\*([^*\n]+)\*(?!\*)", r"<em>\1</em>", text)
    # [label](url) -> anchor. Applied after emphasis so bold/italic inside the
    # label still renders; & is already entity-escaped above, which is what an
    # href wants anyway. Only http(s) links, so a stray [x](y) can't emit
    # javascript:/data: into an email.
    text = re.sub(
        r"\[([^\]]+)\]\((https?://[^)\s]+)\)",
        lambda m: (
            f'<a href="{m.group(2)}" style="color:#0969da;">{m.group(1)}</a>'
        ),
        text,
    )
    return _color_numbers(text)


def _render_table(lines: list[str]) -> str:
    def cells(line):
        return [c.strip() for c in line.strip().strip("|").split("|")]

    header = cells(lines[0])
    rows = [cells(l) for l in lines[2:]]  # lines[1] is the --- separator
    out = [
        '<table style="border-collapse:collapse;width:100%;margin:10px 0 18px;'
        'font-size:14px;">'
    ]
    out.append("<thead><tr>")
    for h in header:
        out.append(
            '<th style="text-align:left;padding:6px 10px;background:#f1f3f5;'
            f'border-bottom:2px solid #d0d7de;">{_inline(h)}</th>'
        )
    out.append("</tr></thead><tbody>")
    for i, row in enumerate(rows):
        bg = "#ffffff" if i % 2 == 0 else "#fafbfc"
        out.append(f'<tr style="background:{bg};">')
        for c in row:
            out.append(
                f'<td style="padding:6px 10px;border-bottom:1px solid #eaeef2;">'
                f"{_inline(c)}</td>"
            )
        out.append("</tr>")
    out.append("</tbody></table>")
    return "".join(out)


def convert(md_text: str) -> str:
    lines = md_text.splitlines()
    out = []
    i = 0
    list_buf: list[str] = []

    def flush_list():
        if list_buf:
            out.append('<ul style="margin:8px 0 16px;padding-left:22px;">')
            for item in list_buf:
                out.append(f'<li style="margin:4px 0;">{_inline(item)}</li>')
            out.append("</ul>")
            list_buf.clear()

    while i < len(lines):
        line = lines[i]
        stripped = line.strip()

        if stripped.startswith("|"):
            flush_list()
            table_lines = []
            while i < len(lines) and lines[i].strip().startswith("|"):
                table_lines.append(lines[i])
                i += 1
            out.append(_render_table(table_lines))
            continue

        if stripped.startswith("- "):
            list_buf.append(stripped[2:])
            i += 1
            continue
        else:
            flush_list()

        if stripped == "---":
            out.append('<hr style="border:none;border-top:1px solid #d0d7de;margin:22px 0;">')
        elif stripped.startswith("## "):
            out.append(
                f'<h2 style="{_BODY_FONT}font-size:19px;margin:24px 0 10px;'
                f'color:#1a1a1a;">{_inline(stripped[3:])}</h2>'
            )
        elif stripped.startswith("# "):
            out.append(
                f'<h1 style="{_BODY_FONT}font-size:24px;margin:0 0 14px;'
                f'color:#1a1a1a;">{_inline(stripped[2:])}</h1>'
            )
        elif stripped:
            out.append(f'<p style="margin:10px 0;line-height:1.5;">{_inline(stripped)}</p>')

        i += 1

    flush_list()
    return "\n".join(out)


def wrap_document(body_html: str, title: str) -> str:
    return f"""<!doctype html>
<html>
<head><meta charset="utf-8"><title>{html.escape(title)}</title></head>
<body style="margin:0;padding:0;background:#f6f8fa;">
<div style="{_BODY_FONT}max-width:700px;margin:0 auto;padding:24px 20px;
color:#24292f;background:#ffffff;">
{body_html}
</div>
</body>
</html>"""
