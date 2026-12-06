#!/usr/bin/env python3
"""Email a report file to the operator via SMTP. Credentials come from
env vars (sourced by the caller from config/local/email.env, which is
gitignored -- never pass a password on the command line or commit one)."""
import os
import smtplib
import sys
from email.message import EmailMessage
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from report_markdown_to_html import convert, wrap_document  # noqa: E402


def main():
    if len(sys.argv) not in (2, 3):
        print(
            "usage: send_report_email.py <path-to-report.md> [report-label]",
            file=sys.stderr,
        )
        return 2

    report_path = Path(sys.argv[1])
    report_label = sys.argv[2] if len(sys.argv) == 3 else "Daily Report"
    if not report_path.is_file():
        print(f"report file not found: {report_path}", file=sys.stderr)
        return 1

    smtp_user = os.environ.get("SMTP_USER")
    smtp_password = os.environ.get("SMTP_APP_PASSWORD")
    to_addr = os.environ.get("REPORT_TO_EMAIL")
    if not smtp_user or not smtp_password or not to_addr:
        print(
            "missing SMTP_USER / SMTP_APP_PASSWORD / REPORT_TO_EMAIL -- "
            "see config/local/email.env.example. Skipping email send.",
            file=sys.stderr,
        )
        return 1

    smtp_host = os.environ.get("SMTP_HOST", "smtp.gmail.com")
    smtp_port = int(os.environ.get("SMTP_PORT", "465"))

    body = report_path.read_text(encoding="utf-8")  # reports are UTF-8; Windows default is cp1252
    subject = f"Renway AI Lab Claude Trader {report_label} - {report_path.stem}"
    msg = EmailMessage()
    msg["Subject"] = subject
    msg["From"] = smtp_user
    msg["To"] = to_addr
    msg.set_content(body)  # plain-text fallback for clients that want it
    msg.add_alternative(wrap_document(convert(body), subject), subtype="html")

    with smtplib.SMTP_SSL(smtp_host, smtp_port) as server:
        server.login(smtp_user, smtp_password)
        server.send_message(msg)

    print(f"sent {report_path} to {to_addr}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
