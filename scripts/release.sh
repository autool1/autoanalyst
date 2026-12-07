#!/usr/bin/env bash
# Builds a universal AutoAnalyst.app and publishes it as a GitHub release that install.sh can find:
#
#   scripts/release.sh            # tag v0.1.<commit count> on the current commit (must be pushed)
#   scripts/release.sh --draft    # create the release as a draft
#
# Assets: AutoAnalyst-macos-universal.zip and AutoAnalyst-macos-universal.zip.sha256 (fixed names,
# so https://github.com/<repo>/releases/latest/download/<asset> always points at the newest build).
# Needs the GitHub CLI (gh), logged in.
set -euo pipefail

cd "$(dirname "$0")/.."
DRAFT=""
for arg in "$@"; do
  case "$arg" in
    --draft) DRAFT="--draft" ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

[[ -z "$(git status --porcelain)" ]] || { echo "Commit or stash your changes first." >&2; exit 1; }
git fetch -q origin
[[ "$(git rev-parse HEAD)" == "$(git rev-parse '@{u}' 2>/dev/null)" ]] || { echo "Push this commit first." >&2; exit 1; }

TAG="v0.1.$(git rev-list --count HEAD)"
ASSET="AutoAnalyst-macos-universal.zip"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

scripts/build-app.sh --universal
ditto -c -k --sequesterRsrc --keepParent build/AutoAnalyst.app "$OUT/$ASSET"
(cd "$OUT" && shasum -a 256 "$ASSET" > "$ASSET.sha256")
echo "▸ $(cat "$OUT/$ASSET.sha256")"

gh release create "$TAG" "$OUT/$ASSET" "$OUT/$ASSET.sha256" --target "$(git rev-parse HEAD)" \
  --title "AutoAnalyst ${TAG#v}" --generate-notes --latest $DRAFT
echo "Released $TAG"
