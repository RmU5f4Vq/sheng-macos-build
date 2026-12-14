#!/usr/bin/env bash
# Apply the OOBE bypass to a device repository checkout and push it to a fork.
#
#   scripts/push-oobe-skip.sh <device-checkout> [REMOTE] [BRANCH]
#
# Defaults: REMOTE origin, BRANCH sheng-macos-oobe. The commit only touches
# board.toml, and only the two keys apply-oobe-skip.py edits.
set -euo pipefail

DEVICE=${1:-}
REMOTE=${2:-origin}
BRANCH=${3:-sheng-macos-oobe}
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

[ -n "$DEVICE" ] && [ -f "$DEVICE/board.toml" ] || {
  echo "usage: push-oobe-skip.sh <device-checkout> [REMOTE] [BRANCH]" >&2; exit 2; }

cd "$DEVICE"
git rev-parse --git-dir >/dev/null 2>&1 || { echo "not a git checkout: $DEVICE" >&2; exit 1; }

if [ -n "$(git status --porcelain -- board.toml)" ]; then
  echo "board.toml has uncommitted changes; commit or stash them first" >&2
  git status --short -- board.toml >&2
  exit 1
fi

python3 "$HERE/apply-oobe-skip.py" "$DEVICE"

if git diff --quiet -- board.toml; then
  echo "board.toml already skips OOBE; nothing to commit"
  exit 0
fi

git diff -- board.toml
git add board.toml
git commit -q -m "sheng: skip macOS OOBE so the payload boots to the desktop

Set [os_overrides.\"macos-27.3-26C5035r\".payload.runtime] skip_setup = true and
drop payload.skip_setup_tool from the override's remove list. Together with
--auto-login, which prepare-macos-install.py passes using UNIXNU_LAB_PASSWORD,
make-macos-data-seed.py --skip-setup writes /private/var/db/.AppleSetupDone, a
managed SkipSetupItems and a .skipbuddy home, so loginwindow shows the login
window and the desktop instead of Language Chooser and Setup Assistant."
echo "committed on $(git rev-parse --abbrev-ref HEAD)"

git push -u "$REMOTE" "HEAD:refs/heads/$BRANCH"
echo "pushed to $REMOTE $BRANCH"
