#!/usr/bin/env bash
# Renders every screen with demo data to PNGs (no clicking, no real data touched):
#
#   scripts/snapshots.sh                 # debug build → build/snapshots/
#   scripts/snapshots.sh <out> <binary>  # e.g. CI: an already built app's executable
#
# The app runs with a throwaway data folder and in-memory keys, in an invisible window, and quits.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${1:-build/snapshots}"
BIN="${2:-}"
if [[ -z "$BIN" ]]; then
  swift build --product AutoAnalyst >/dev/null
  BIN="$(swift build --product AutoAnalyst --show-bin-path)/AutoAnalyst"
fi
DATA="$(mktemp -d "${TMPDIR:-/tmp}/autoanalyst-snapshots.XXXXXX")"
trap 'rm -rf "$DATA"' EXIT
rm -rf "$OUT" && mkdir -p "$OUT"
OUT_ABS="$(cd "$OUT" && pwd)"
# English (US) formatting whatever this Mac's region, so dates and numbers read the same everywhere.
AUTOANALYST_DATA_DIR="$DATA" "$BIN" --snapshots "$OUT_ABS" -AppleLanguages "(en-US)" -AppleLocale en_US &
PID=$!
for _ in $(seq 1 180); do kill -0 "$PID" 2>/dev/null || break; sleep 1; done
if kill -0 "$PID" 2>/dev/null; then kill "$PID"; echo "snapshots: timed out" >&2; exit 1; fi
wait "$PID" || true
COUNT=$(ls "$OUT_ABS"/*.png 2>/dev/null | wc -l | tr -d ' ')
echo "Wrote $COUNT screenshots to $OUT"
[[ "$COUNT" -gt 0 ]]
