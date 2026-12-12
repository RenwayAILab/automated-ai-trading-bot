#!/bin/bash
# Part of RenwayAiLab -- resolves the Claude Code CLI's absolute path and
# prints it on stdout. Every scripts/shell/*_run.sh launcher calls this
# instead of hardcoding a path.
#
# Why this exists: these launchers previously invoked
# /usr/local/bin/claude directly. That is correct for a Homebrew-on-Intel
# install and wrong everywhere else -- Apple Silicon Homebrew uses
# /opt/homebrew/bin, Claude Code's own installer commonly lands in
# ~/.local/bin, and the migrate-installer flow uses ~/.claude/local. A
# wrong path fails silently under launchd: there is no terminal to show
# "No such file or directory", just an empty runtime log and a cycle
# that never ran.
#
# An absolute path still has to be resolved here rather than relying on
# the launcher's own PATH, because launchd starts jobs with a minimal
# PATH (typically /usr/bin:/bin:/usr/sbin:/sbin) that will not contain
# any of the locations above.
#
# Override with CLAUDE_BIN if your install is somewhere else:
#   CLAUDE_BIN=/path/to/claude scripts/shell/swing_cron_run.sh
set -uo pipefail

# 1. Explicit override always wins.
if [ -n "${CLAUDE_BIN:-}" ]; then
  if [ -x "$CLAUDE_BIN" ]; then
    printf '%s\n' "$CLAUDE_BIN"
    exit 0
  fi
  echo "find_claude.sh: CLAUDE_BIN is set to '$CLAUDE_BIN' but that is not executable." >&2
  exit 1
fi

# 2. PATH, for an interactive run where the shell already resolves it.
if resolved="$(command -v claude 2>/dev/null)" && [ -n "$resolved" ]; then
  printf '%s\n' "$resolved"
  exit 0
fi

# 3. Known install locations, for the launchd/cron case where PATH is bare.
for candidate in \
  /usr/local/bin/claude \
  /opt/homebrew/bin/claude \
  "$HOME/.local/bin/claude" \
  "$HOME/.claude/local/claude"
do
  if [ -x "$candidate" ]; then
    printf '%s\n' "$candidate"
    exit 0
  fi
done

cat >&2 <<'ERR'
find_claude.sh: could not find the Claude Code CLI.

Looked on PATH and in:
  /usr/local/bin/claude
  /opt/homebrew/bin/claude
  ~/.local/bin/claude
  ~/.claude/local/claude

Find yours with `command -v claude`, then either put it on PATH or set
CLAUDE_BIN to its absolute path in the launcher's environment. See
README.md's "Running it" section.
ERR
exit 1
