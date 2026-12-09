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

# CI passes the release version; local builds number themselves by commit count.
VERSION="${AUTOANALYST_VERSION:-0.1.$(git rev-list --count HEAD 2>/dev/null || echo 0)}"
# Builds published by CI say which release channel they follow (stable / nightly), which turns on
# the in-app updater. Local builds have no channel and never update themselves.
UPDATE_CHANNEL="${AUTOANALYST_UPDATE_CHANNEL:-}"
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
if [[ -n "$UPDATE_CHANNEL" ]]; then
  /usr/libexec/PlistBuddy -c "Add :AAUpdateChannel string $UPDATE_CHANNEL" \
    -c "Add :AAUpdateRepository string ${AUTOANALYST_REPOSITORY:-autool1/autoanalyst}" "$APP/Contents/Info.plist"
fi
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Shortcuts actions (App Intents) need a metadata bundle that Xcode normally generates. Build it here
# with Xcode's tools when they're installed; without them the app works, just without Shortcuts actions.
# Sources/AutoAnalyst/App/Intents.swift must only depend on AutoAnalystCore: it's compiled on its own.
build_intents_metadata() {
  local dev sdk xcv work bindir triple
  dev="$(xcode-select -p 2>/dev/null)" || return 1
  xcrun --find appintentsmetadataprocessor >/dev/null 2>&1 || return 1
  sdk="$dev/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
  [[ -d "$sdk" ]] || sdk="$(xcrun --sdk macosx --show-sdk-path)"
  xcv="$(/usr/libexec/PlistBuddy -c 'Print ProductBuildVersion' "$dev/../version.plist" 2>/dev/null)" || return 1
  bindir="$(dirname "$BIN")"
  triple="$(uname -m)-apple-macos14.0"
  work="$(mktemp -d)"
  echo '["AppIntent","EntityQuery","AppEntity","TransientEntity","AppEnum","AppShortcutProviding","AppShortcutsProvider","AnyResolverProviding","AppIntentsPackage","DynamicOptionsProvider"]' > "$work/protocols.json"
  xcrun swiftc -c -Onone -wmo -parse-as-library -module-name AutoAnalyst -target "$triple" -sdk "$sdk" \
    -I "$bindir" -I "$bindir/Modules" "$ROOT/Sources/AutoAnalyst/App/Intents.swift" -o "$work/intents.o" \
    -Xfrontend -const-gather-protocols-file -Xfrontend "$work/protocols.json" \
    -Xfrontend -emit-const-values-path -Xfrontend "$work/intents.swiftconstvalues" || { rm -rf "$work"; return 1; }
  echo "$ROOT/Sources/AutoAnalyst/App/Intents.swift" > "$work/sources.txt"
  echo "$work/intents.swiftconstvalues" > "$work/constvalues.txt"
  xcrun appintentsmetadataprocessor --output "$APP/Contents/Resources" --toolchain-dir "$dev/Toolchains/XcodeDefault.xctoolchain" \
    --module-name AutoAnalyst --sdk-root "$sdk" --xcode-version "$xcv" --platform-family macOS --deployment-target 14.0 \
    --target-triple "$triple" --source-file-list "$work/sources.txt" --swift-const-vals-list "$work/constvalues.txt" \
    --force --quiet-warnings >/dev/null 2>&1 || { rm -rf "$work"; return 1; }
  rm -rf "$work"
  [[ -d "$APP/Contents/Resources/Metadata.appintents" ]]
}
if build_intents_metadata; then
  echo "▸ Shortcuts actions: metadata added"
else
  echo "  (Shortcuts actions skipped: needs Xcode's App Intents tools; links and Spotlight still work)"
fi

if command -v iconutil >/dev/null; then
  iconutil -c icns "$ROOT/Packaging/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
else
  echo "  (iconutil not found; the app will use the generic icon)"
fi

# With the AutoAnalyst certificate (CI: base64 .p12 + password from repository secrets) every build has
# the same signing identity, so macOS keeps "Always Allow" for the app's Keychain items across updates.
# Without it the app is signed ad hoc, which works but changes identity with every build.
if [[ -n "${AUTOANALYST_SIGN_P12_BASE64:-}" && -n "${AUTOANALYST_SIGN_P12_PASSWORD:-}" ]]; then
  SIGN_DIR="$(mktemp -d)"
  KC="$SIGN_DIR/signing.keychain-db"
  KC_PW="$(openssl rand -hex 16)"
  printf '%s' "$AUTOANALYST_SIGN_P12_BASE64" | base64 --decode > "$SIGN_DIR/cert.p12"
  security create-keychain -p "$KC_PW" "$KC"
  security set-keychain-settings -lut 3600 "$KC"
  security unlock-keychain -p "$KC_PW" "$KC"
  security import "$SIGN_DIR/cert.p12" -k "$KC" -P "$AUTOANALYST_SIGN_P12_PASSWORD" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KC_PW" "$KC" >/dev/null
  # On CI, older macOS versions only find identities in keychains on the search list: add it there
  # for the signing (and put the list back after). Locally the user's keychain list is left alone.
  OLD_KEYCHAINS=()
  if [[ "${CI:-}" == "true" ]]; then
    while IFS= read -r k; do OLD_KEYCHAINS+=("$(echo "$k" | sed 's/^ *"//; s/"$//')"); done < <(security list-keychains -d user)
    security list-keychains -d user -s "$KC" ${OLD_KEYCHAINS[@]+"${OLD_KEYCHAINS[@]}"}
  fi
  # Sign by SHA-1 fingerprint: lookup by name skips the untrusted (self-signed) identity on some macOS versions.
  IDENTITY="$(security find-identity -p codesigning "$KC" | awk -v name="\"${AUTOANALYST_SIGN_IDENTITY:-AutoAnalyst Self-Signed}\"" 'index($0, name) {print $2; exit}')"
  if [[ -z "$IDENTITY" ]]; then
    security find-identity -p codesigning "$KC" >&2 || true
    echo "No signing identity in the certificate." >&2
    exit 1
  fi
  echo "▸ Signing with the AutoAnalyst certificate ($IDENTITY)"
  codesign --force --deep --sign "$IDENTITY" --keychain "$KC" "$APP"
  if [[ "${CI:-}" == "true" ]]; then security list-keychains -d user -s ${OLD_KEYCHAINS[@]+"${OLD_KEYCHAINS[@]}"}; fi
  security delete-keychain "$KC"
  rm -rf "$SIGN_DIR"
  codesign -d -r- "$APP" 2>&1 | grep -q "certificate root" || { echo "Signed, but not with the certificate." >&2; exit 1; }
else
  echo "▸ Signing (ad hoc)"
  codesign --force --deep --sign - "$APP" >/dev/null
fi

if [[ $INSTALL == 1 ]]; then
  echo "▸ Installing to /Applications"
  rm -rf "/Applications/AutoAnalyst.app"
  cp -R "$APP" /Applications/
  echo "Done: /Applications/AutoAnalyst.app"
else
  echo "Done: $APP"
  echo "Open it with:  open \"$APP\""
fi
