#!/bin/bash
# Part of RenwayAiLab -- removes every RenwayAiLab LaunchAgent
# installed by install_tasks.sh (the mac equivalent of Windows'
# scripts/windows/uninstall_tasks.ps1). Bootouts each loaded job and
# deletes its generated plist from ~/Library/LaunchAgents/ -- does not
# touch any file inside this repo, including config/plist/ itself.
set -uo pipefail

PLIST_DST_DIR="$HOME/Library/LaunchAgents"
UID_NUM="$(id -u)"

shopt -s nullglob
plists=("$PLIST_DST_DIR"/lab.renwayai.*.plist)
if [ ${#plists[@]} -eq 0 ]; then
  echo "No lab.renwayai.*.plist files found under $PLIST_DST_DIR -- nothing to do."
  exit 0
fi

for dst in "${plists[@]}"; do
  name="$(basename "$dst")"
  label="${name%.plist}"
  echo "Removing $label"
  launchctl bootout "gui/$UID_NUM/$label" 2>/dev/null
  rm -f "$dst"
done

echo ""
echo "Done."
