#!/usr/bin/env bash
# Measures Gauge's own CPU use per view. Usage: scripts/profile.sh [seconds]
set -euo pipefail
SECONDS_TO_RUN="${1:-20}"
APP="$(cd "$(dirname "$0")/.." && pwd)/build/Gauge.app/Contents/MacOS/Gauge"
for mode in none menubar hud dashboard app; do
  "$APP" --profile "$SECONDS_TO_RUN" "$mode" 2>/dev/null | grep PROFILE
done
