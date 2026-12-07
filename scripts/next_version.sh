#!/usr/bin/env bash
# Prints the next release tag, based on the newest vX.Y.Z tag in the repository.
# Usage: scripts/next_version.sh ["commit message"]
#   default: bump patch (v0.1.3 -> v0.1.4)
#   [minor] in the message: v0.1.3 -> v0.2.0
#   [major] in the message: v0.1.3 -> v1.0.0
#   no tags yet: v0.1.0
set -euo pipefail

MESSAGE="${1:-}"
# Only plain release tags count (pre-releases like v1.0.0-beta are ignored).
LATEST="$(git tag --list 'v*' --sort=-v:refname | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | head -n 1 || true)"

if [[ -z "$LATEST" ]]; then
  echo "v0.1.0"
  exit 0
fi

IFS=. read -r MAJOR MINOR PATCH <<< "${LATEST#v}"

if [[ "$MESSAGE" == *"[major]"* ]]; then
  echo "v$((MAJOR + 1)).0.0"
elif [[ "$MESSAGE" == *"[minor]"* ]]; then
  echo "v${MAJOR}.$((MINOR + 1)).0"
else
  echo "v${MAJOR}.${MINOR}.$((PATCH + 1))"
fi
