#!/usr/bin/env bash
# Publishes a stable release: tags the current (pushed) commit v0.1.<commit count> and pushes the tag.
# GitHub Actions (.github/workflows/build.yml) then tests, builds the universal app and creates the
# release with AutoAnalyst-macos-universal.zip and its .sha256, marked latest, so install.sh and the
# in-app updater pick it up.
#
#   scripts/release.sh                 # tag v0.1.<commit count>
#   scripts/release.sh v0.2.0          # or a tag of your choice
#   scripts/release.sh --no-screenshots [tag]   # skip refreshing the README screenshots
#
# Pushes to main already publish the rolling "nightly" pre-release; this is only for stable builds.
set -euo pipefail

cd "$(dirname "$0")/.."
[[ -z "$(git status --porcelain)" ]] || { echo "Commit or stash your changes first." >&2; exit 1; }
git fetch -q origin
[[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || { echo "Release from main: push it and check out origin/main's commit first." >&2; exit 1; }

# README screenshots are rendered here, on a Mac: GitHub's virtual machines can't draw the translucent
# sidebar and toolbar. They're committed (and pushed) first when they changed, then that commit is tagged.
if [[ "${1:-}" != "--no-screenshots" && "${2:-}" != "--no-screenshots" ]]; then
  echo "▸ Rendering README screenshots"
  scripts/snapshots.sh >/dev/null
  scripts/readme-screenshots.sh >/dev/null
  if [[ -n "$(git status --porcelain docs/screenshots)" ]]; then
    git add docs/screenshots
    git commit -q -m "Update README screenshots"
    git push -q origin HEAD:main
    echo "▸ README screenshots updated"
  fi
fi
if [[ "${1:-}" == "--no-screenshots" ]]; then shift; fi

TAG="${1:-v0.1.$(git rev-list --count HEAD)}"
[[ "$TAG" == v* ]] || { echo "Tags start with v, e.g. v0.2.0" >&2; exit 1; }
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && { echo "$TAG already exists." >&2; exit 1; }

git tag -a "$TAG" -m "AutoAnalyst ${TAG#v}"
git push origin "refs/tags/$TAG"
echo "Pushed $TAG. GitHub Actions is building the release:"
echo "  https://github.com/$(gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null || echo autool1/autoanalyst)/actions"
