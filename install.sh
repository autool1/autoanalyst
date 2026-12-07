#!/bin/bash
# Installs or updates AutoAnalyst from GitHub Releases:
#
#   curl -fsSL https://raw.githubusercontent.com/autool1/autoanalyst/main/install.sh | bash
#
# Or the rolling nightly build of main:
#
#   curl -fsSL https://raw.githubusercontent.com/autool1/autoanalyst/main/install.sh | bash -s -- --nightly
#
# Downloads the latest release (one universal build for Apple silicon and Intel), checks it against
# the SHA-256 published next to it, quits AutoAnalyst if it's running, replaces it in /Applications,
# clears the quarantine flag (the build is signed ad hoc, not notarized) and opens it.
# Your data (~/Library/Application Support/AutoAnalyst) and API keys (Keychain) are kept. After that
# the app updates itself, following the channel it was installed from (stable or nightly).
#
# Options:
#   --nightly                    install the rolling nightly build of main
#   --version <tag>              install a specific release, e.g. v0.1.62
#   -h, --help                   show this help
#   AUTOANALYST_DIR=<folder>     install somewhere else (default /Applications)
#   AUTOANALYST_NO_LAUNCH=1      don't open the app afterwards
#
# Everything runs inside main(), so a download cut off halfway never runs half a script.

set -euo pipefail

main() {
  local repo="autool1/autoanalyst"
  local asset="AutoAnalyst-macos-universal.zip"
  local dir="${AUTOANALYST_DIR:-/Applications}"
  local app="$dir/AutoAnalyst.app"
  local bundle_id="app.autoanalyst.AutoAnalyst"
  local version=""

  step() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
  fail() { printf '\033[1;31mError:\033[0m %s\n' "$*" >&2; exit 1; }

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --nightly) version="nightly"; shift ;;
      --version) [ "$#" -ge 2 ] || fail "--version needs a release tag, e.g. v0.1.62"; version="$2"; shift 2 ;;
      --version=*) version="${1#--version=}"; shift ;;
      -h|--help)
        cat <<'USAGE'
Usage: install.sh [--nightly | --version <tag>]

  --nightly                    Install the rolling nightly build of main
  --version <tag>              Install a specific release, e.g. v0.1.62 (default: the latest)
  -h, --help                   Show this help

  AUTOANALYST_DIR=<folder>     Install somewhere else (default /Applications)
  AUTOANALYST_NO_LAUNCH=1      Don't open the app afterwards
USAGE
        exit 0 ;;
      *) fail "Unknown option: $1 (try --help)" ;;
    esac
  done

  [ "$(uname -s)" = Darwin ] || fail "AutoAnalyst is a macOS app."
  local major
  major="$(sw_vers -productVersion | cut -d. -f1)"
  [ "$major" -ge 14 ] || fail "AutoAnalyst needs macOS 14 or later (this Mac has $(sw_vers -productVersion))."

  local base label
  if [ -n "$version" ]; then
    base="https://github.com/$repo/releases/download/$version"; label="$version"
  else
    base="https://github.com/$repo/releases/latest/download"; label="latest release"
  fi

  local tmp
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/autoanalyst.XXXXXX")"
  # shellcheck disable=SC2064  # expand now: $tmp is local
  trap "rm -rf '$tmp'" EXIT

  step "Downloading AutoAnalyst ($label)"
  curl -fL --progress-bar -o "$tmp/$asset" "$base/$asset" || fail "Download failed: $base/$asset"
  curl -fsSL -o "$tmp/$asset.sha256" "$base/$asset.sha256" || fail "Couldn't download the checksum: $base/$asset.sha256"

  step "Checking the download"
  local expected actual
  expected="$(awk '{print $1}' "$tmp/$asset.sha256")"
  actual="$(shasum -a 256 "$tmp/$asset" | awk '{print $1}')"
  [ -n "$expected" ] && [ "$expected" = "$actual" ] || fail "Checksum mismatch (expected $expected, got $actual). Try again."

  ditto -x -k "$tmp/$asset" "$tmp/unpacked" || fail "The download isn't a valid zip."
  [ -d "$tmp/unpacked/AutoAnalyst.app" ] || fail "The download doesn't contain AutoAnalyst.app."
  codesign --verify "$tmp/unpacked/AutoAnalyst.app" 2>/dev/null || fail "The app's signature doesn't verify."

  # Quit the copy being replaced (only this user's, only that exact binary).
  local binary="$app/Contents/MacOS/AutoAnalyst" uid i
  uid="$(id -u)"
  if pgrep -u "$uid" -qf "^$binary"; then
    step "Quitting the running AutoAnalyst"
    osascript -e "tell application id \"$bundle_id\" to quit" >/dev/null 2>&1 || true
    for i in $(seq 1 20); do pgrep -u "$uid" -qf "^$binary" || break; sleep 0.25; done
    if pgrep -u "$uid" -qf "^$binary"; then
      pkill -u "$uid" -TERM -f "^$binary" 2>/dev/null || true
      for i in $(seq 1 12); do pgrep -u "$uid" -qf "^$binary" || break; sleep 0.25; done
    fi
    pgrep -u "$uid" -qf "^$binary" && fail "AutoAnalyst didn't quit. Quit it and run this again."
  fi

  local sudo=""
  mkdir -p "$dir" 2>/dev/null || true
  if [ ! -w "$dir" ] || { [ -e "$app" ] && [ ! -w "$app" ]; }; then
    step "$dir needs an administrator password"
    sudo="sudo"
  fi

  step "Installing to $app"
  $sudo rm -rf "$app"
  $sudo ditto "$tmp/unpacked/AutoAnalyst.app" "$app"
  # Signed ad hoc and not notarized: without this, Gatekeeper refuses a downloaded copy.
  $sudo xattr -dr com.apple.quarantine "$app" 2>/dev/null || true
  # If sudo was needed only to write into $dir, hand the app to you so it isn't root-owned.
  [ -n "$sudo" ] && $sudo chown -R "$uid" "$app" 2>/dev/null || true

  local installed
  installed="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist" 2>/dev/null || echo "?")"
  if [ "${AUTOANALYST_NO_LAUNCH:-}" = 1 ]; then
    step "Installed AutoAnalyst $installed"
  else
    step "Installed AutoAnalyst $installed, opening it"
    open "$app"
  fi
}

main "$@"
