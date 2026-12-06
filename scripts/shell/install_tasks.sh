#!/bin/bash
# Part of RenwayAiLab -- installs every config/plist/lab.renwayai.*.plist
# as a macOS launchd LaunchAgent, the mac equivalent of Windows'
# scripts/windows/install_tasks.ps1. Run this ONCE after cloning the
# repo and finishing config/local/setup.json (copy
# config/local/setup.json.example -> config/local/setup.json and fill
# in your own account_number/starting_capital_usd/watchlist first).
#
# The committed plist templates use the placeholder __REPO_ROOT__ in
# place of an absolute path (ProgramArguments' script path,
# StandardOutPath, StandardErrorPath) -- this script resolves this
# clone's own real location and substitutes it in, writing the result
# to ~/Library/LaunchAgents/. The committed templates under
# config/plist/ are never themselves edited or loaded directly.
#
# Idempotent: re-running this safely bootouts and replaces any
# already-loaded RenwayAiLab LaunchAgent by label first, rather than
# erroring on an already-loaded job.
#
# Schedule times are fixed inside each plist's own StartCalendarInterval
# entries (Pacific Time) -- this script does not change them. If this
# machine isn't set to Pacific time, see README.md's "Running it"
# section before relying on these fire times.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PLIST_SRC_DIR="$REPO_ROOT/config/plist"
PLIST_DST_DIR="$HOME/Library/LaunchAgents"
UID_NUM="$(id -u)"

mkdir -p "$PLIST_DST_DIR"

bash "$REPO_ROOT/scripts/shell/ensure_state_dirs.sh"

echo "Repo root: $REPO_ROOT"
echo "Installing LaunchAgents into: $PLIST_DST_DIR"
echo ""

shopt -s nullglob
plists=("$PLIST_SRC_DIR"/lab.renwayai.*.plist)
if [ ${#plists[@]} -eq 0 ]; then
  echo "No config/plist/lab.renwayai.*.plist files found under $PLIST_SRC_DIR -- nothing to do."
  exit 1
fi

for src in "${plists[@]}"; do
  name="$(basename "$src")"
  label="${name%.plist}"
  dst="$PLIST_DST_DIR/$name"

  # Bootout any already-loaded copy first (ignore errors -- fine if it
  # was never loaded), same reload pattern as a manual bootout+bootstrap.
  launchctl bootout "gui/$UID_NUM/$label" 2>/dev/null

  sed "s|__REPO_ROOT__|$REPO_ROOT|g" "$src" > "$dst"

  if launchctl bootstrap "gui/$UID_NUM" "$dst" 2>/tmp/renwayailab_install_err.$$; then
    echo "Installed  $label"
  else
    echo "FAILED to load $label:"
    cat /tmp/renwayailab_install_err.$$
  fi
  rm -f /tmp/renwayailab_install_err.$$
done

echo ""
echo "Done. Verify with: launchctl print gui/$UID_NUM/lab.renwayai.monitor"
echo "Run one on demand with: launchctl kickstart -k gui/$UID_NUM/lab.renwayai.monitor"
echo "To remove everything: scripts/shell/uninstall_tasks.sh"
