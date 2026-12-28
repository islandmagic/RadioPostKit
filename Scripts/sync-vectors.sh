#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# Copy RadioPost test vectors and forms into this package's fixtures.
# The checkout is each person's own: pass it, or set RADIOPOST_ROOT.
# Usage: Scripts/sync-vectors.sh /path/to/RadioPost
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${1:-${RADIOPOST_ROOT:-}}"
DEST="$ROOT/Tests/RadioPostVectors/Fixtures"
UPSTREAM="https://github.com/KK4ODA/RadioPost"

if [[ -z "$SRC" ]]; then
  echo "Pass the RadioPost checkout: Scripts/sync-vectors.sh /path/to/RadioPost" >&2
  echo "Or set RADIOPOST_ROOT. Nothing in this repo records that path." >&2
  exit 1
fi

if [[ ! -d "$SRC/vectors" || ! -d "$SRC/forms" ]]; then
  echo "RadioPost tree not found (need vectors/ and forms/)." >&2
  exit 1
fi

mkdir -p "$DEST/vectors" "$DEST/forms"
rsync -a --delete --include='*.json' --include='README.md' --exclude='*' "$SRC/vectors/" "$DEST/vectors/"
rsync -a --delete --include='*.json' --include='README.md' --exclude='*' "$SRC/forms/" "$DEST/forms/"

COMMIT="$(git -C "$SRC" rev-parse HEAD 2>/dev/null || echo unknown)"
ONELINE="$(git -C "$SRC" log -1 --oneline 2>/dev/null || echo unknown)"
DATE="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

cat > "$DEST/UPSTREAM.md" <<EOF
# Upstream snapshot

| | |
|---|---|
| Source | $UPSTREAM |
| Commit | \`$COMMIT\` |
| Tip | $ONELINE |
| Synced | $DATE |

The files under \`vectors/\` and \`forms/\` are unmodified copies from the RadioPost project,
by KK4ODA and RadioPost contributors, under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

Do not edit files under \`vectors/\` or \`forms/\` by hand.
Re-run \`Scripts/sync-vectors.sh\` after pulling RadioPost.
EOF

echo "Synced vectors and forms from $COMMIT"
