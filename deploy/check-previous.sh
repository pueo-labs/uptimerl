#!/bin/bash
# Holds every release to the promise: it upgrades the last published release
# with players connected, or its notes say that it needs a restart.
set -euo pipefail
cd "$(dirname "$0")/.."
NOW=$(sed -n 's/.*{vsn, "\(.*\)"}.*/\1/p' apps/uptimerl/src/uptimerl.app.src)
PREV=$(git tag --list 'v*' | sed 's/^v//' | grep -vxF "$NOW" | { cat; echo "$NOW"; } | sort -V | grep -xF -B1 "$NOW" | head -1)
[ "$PREV" != "$NOW" ] || { echo "FAILED: no earlier release found. Were tags fetched?"; exit 1; }
if grep -qF "Needs a restart from $PREV" "docs/releases/$NOW.md"; then
    echo "The notes for $NOW say it needs a restart from $PREV."
    if [ -n "${GITHUB_OUTPUT:-}" ]; then
        echo 'restart=true' >> "$GITHUB_OUTPUT"
    fi
    exit 0
fi
OLD=$(mktemp -d)
git archive "v$PREV" | tar -x -C "$OLD"
bash deploy/check-upgrade.sh "$OLD" .
rm -rf "$OLD"
