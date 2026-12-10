#!/usr/bin/env bash
# Picks the README screenshots from a snapshot run (scripts/snapshots.sh) and saves them as compact JPEGs:
#
#   scripts/readme-screenshots.sh [snapshots folder] [output folder]   # defaults: build/snapshots docs/screenshots
#
# Images are matched by screen name, so new sidebar items (which renumber the snapshots) don't break it.
set -euo pipefail
cd "$(dirname "$0")/.."
IN="${1:-build/snapshots}"
OUT="${2:-docs/screenshots}"
mkdir -p "$OUT"

# output name : snapshot name (without its number prefix)
SHOTS=(
  "screener:thesis-profiles"
  "company:company-asts0"
  "guidance:company-guidance"
  "proxy:company-proxy"
  "research-report:research-report"
  "market-overview:market-overview"
  "special-situations:special-situations"
  "portfolio:paper-portfolio"
  "research-hub:research-hub"
  "macro:macro"
)
count=0
for pair in "${SHOTS[@]}"; do
  name="${pair%%:*}" slug="${pair#*:}"
  src="$(ls "$IN"/*-"$slug".png 2>/dev/null | head -1 || true)"
  if [[ -z "$src" ]]; then echo "  (no snapshot for $slug)" >&2; continue; fi
  width="$(sips -g pixelWidth "$src" | awk '/pixelWidth/ {print $2}')"
  args=(-s format jpeg -s formatOptions 82)
  if [[ "$width" -gt 1440 ]]; then args+=(--resampleWidth 1440); fi
  sips "${args[@]}" "$src" --out "$OUT/$name.jpg" >/dev/null
  count=$((count + 1))
done
echo "Saved $count README screenshots to $OUT"
[[ "$count" -gt 0 ]]
