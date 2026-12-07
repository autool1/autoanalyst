#!/usr/bin/env bash
# Builds AutoAnalyst.app from the Swift package (no Xcode project needed).
#
#   scripts/build-app.sh              # release build for this Mac's architecture → build/AutoAnalyst.app
#   scripts/build-app.sh --universal  # Apple silicon + Intel
#   scripts/build-app.sh --install    # also copy to /Applications
#
# Requires Xcode (or the Command Line Tools) with Swift 5.9+ on macOS 14+.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
UNIVERSAL=0
INSTALL=0
for arg in "$@"; do
  case "$arg" in
    --universal) UNIVERSAL=1 ;;
    --install) INSTALL=1 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

VERSION="0.1.$(git rev-list --count HEAD 2>/dev/null || echo 0)"
APP="$ROOT/build/AutoAnalyst.app"

echo "▸ Building (release)…"
if [[ $UNIVERSAL == 1 ]]; then
  swift build -c release --product AutoAnalyst --arch arm64 --arch x86_64
  BIN="$(swift build -c release --product AutoAnalyst --arch arm64 --arch x86_64 --show-bin-path)/AutoAnalyst"
else
  swift build -c release --product AutoAnalyst
  BIN="$(swift build -c release --product AutoAnalyst --show-bin-path)/AutoAnalyst"
fi

echo "▸ Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/AutoAnalyst"
sed "s/__VERSION__/$VERSION/g" "$ROOT/Packaging/Info.plist" > "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

if command -v iconutil >/dev/null; then
  iconutil -c icns "$ROOT/Packaging/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
else
  echo "  (iconutil not found; the app will use the generic icon)"
fi

echo "▸ Signing (ad hoc)"
codesign --force --deep --sign - "$APP" >/dev/null

if [[ $INSTALL == 1 ]]; then
  echo "▸ Installing to /Applications"
  rm -rf "/Applications/AutoAnalyst.app"
  cp -R "$APP" /Applications/
  echo "Done: /Applications/AutoAnalyst.app"
else
  echo "Done: $APP"
  echo "Open it with:  open \"$APP\""
fi
