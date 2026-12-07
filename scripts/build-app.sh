#!/usr/bin/env bash
# Builds dist/Glance.app and dist/Glance.app.tar.gz.
#
# On macOS it uses the local toolchain. On Linux it cross-compiles with a
# Darwin Swift SDK (the one xtool installs works) and signs with rcodesign.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
BUILD="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)"
DIST="$ROOT/dist"
APP="$DIST/Glance.app"

cd "$ROOT/app"
if [[ "$(uname -s)" == "Darwin" ]]; then
    swift build -c release --arch arm64
    BIN="$(swift build -c release --arch arm64 --show-bin-path)/Glance"
else
    # The Swift Build backend cannot target macOS from Linux yet, so use the
    # classic SwiftPM build system. lld warns that macOS linking is unsupported.
    swift build -c release --build-system native --swift-sdk arm64-apple-macosx 2>&1 \
        | grep -v -e 'does not support linking for platform macOS' -e "'--build-system native' has been deprecated" || true
    BIN="$ROOT/app/.build/arm64-apple-macosx/release/Glance"
fi
[[ -x "$BIN" ]] || { echo "build failed: $BIN missing" >&2; exit 1; }

rm -rf "$APP" "$DIST/Glance.app.tar.gz"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Glance"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" "$ROOT/app/Support/Info.plist" > "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
# Fonts and images: Assets.swift looks for Resources/Assets inside the bundle.
cp -R "$ROOT/app/Assets" "$APP/Contents/Resources/Assets"
if [[ -f "$ROOT/app/Support/Glance.icns" ]]; then cp "$ROOT/app/Support/Glance.icns" "$APP/Contents/Resources/Glance.icns"; fi

# Ad-hoc signature: Apple Silicon refuses to run unsigned code.
if command -v codesign >/dev/null 2>&1; then
    codesign --force --sign - "$APP"
elif command -v rcodesign >/dev/null 2>&1; then
    rcodesign sign "$APP" >/dev/null 2>&1
else
    echo "warning: no codesign or rcodesign found; install.sh signs on the Mac instead" >&2
fi

tar -czf "$DIST/Glance.app.tar.gz" -C "$DIST" Glance.app
echo "built $APP ($VERSION build $BUILD)"
