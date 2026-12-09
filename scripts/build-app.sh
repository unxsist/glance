#!/usr/bin/env bash
# Builds dist/Glance.app and dist/Glance.app.tar.gz.
#
# On macOS it uses the local toolchain (CI does this on a GitHub macOS
# runner). On Linux it cross-compiles with a Darwin Swift SDK (the one xtool
# installs works) and signs with rcodesign.
#
# The bundle holds the app, the glancectl and glanced command-line tools
# (Contents/MacOS), the runtime assets, the studio's fonts and bezel, the
# board firmware and the example widgets (Contents/Resources).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
BUILD="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)"
COMMIT="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)"
DIST="$ROOT/dist"
APP="$DIST/Glance.app"
PRODUCTS=(Glance glancectl glanced)

cd "$ROOT/app"
if [[ "$(uname -s)" == "Darwin" ]]; then
    swift build -c release --arch arm64
    BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"
else
    # The Swift Build backend cannot target macOS from Linux yet, so use the
    # classic SwiftPM build system. lld warns that macOS linking is unsupported.
    swift build -c release --build-system native --swift-sdk arm64-apple-macosx 2>&1 \
        | grep -v -e 'does not support linking for platform macOS' -e "'--build-system native' has been deprecated" || true
    BIN_DIR="$ROOT/app/.build/arm64-apple-macosx/release"
fi
for p in "${PRODUCTS[@]}"; do
    [[ -x "$BIN_DIR/$p" ]] || { echo "build failed: $BIN_DIR/$p missing" >&2; exit 1; }
done

rm -rf "$APP" "$DIST/Glance.app.tar.gz"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
for p in "${PRODUCTS[@]}"; do cp "$BIN_DIR/$p" "$APP/Contents/MacOS/$p"; done
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" -e "s/__COMMIT__/$COMMIT/" \
    "$ROOT/app/Support/Info.plist" > "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

RES="$APP/Contents/Resources"
# Fonts and images for the boards: Assets.swift looks for Resources/Assets.
cp -R "$ROOT/app/Assets" "$RES/Assets"
cp "$ROOT/app/Support/Glance.icns" "$RES/Glance.icns"
# The studio: the painted board bezel and the HUD typefaces (with their licences).
cp "$ROOT/app/Support/bezel.png" "$ROOT/app/Support/bezel.json" "$RES/"
mkdir -p "$RES/Fonts"
cp "$ROOT"/art/fonts-src/*.ttf "$ROOT"/art/fonts-src/*-OFL.txt "$RES/Fonts/"
# Firmware for the Flash tab, laid out as docs/flash/ (FirmwareImages.swift):
# per channel the ESP32-2432S024 image and manifest, and the ESP32-2432S028's
# in a 2432s028/ folder. And the example widgets with their helper.
mkdir -p "$RES/Firmware" "$RES/Widgets/examples"
cp "$ROOT/docs/flash/glance-esp32-2432s024.bin" "$ROOT/docs/flash/manifest.json" "$RES/Firmware/"
# The preview channel (newest build, may not have run on hardware yet).
if [ -f "$ROOT/docs/flash/preview/manifest.json" ]; then
    mkdir -p "$RES/Firmware/preview"
    cp "$ROOT/docs/flash/preview/glance-esp32-2432s024.bin" "$ROOT/docs/flash/preview/manifest.json" "$RES/Firmware/preview/"
fi
for channel in "" preview/; do
    if [ -f "$ROOT/docs/flash/${channel}2432s028/manifest.json" ]; then
        mkdir -p "$RES/Firmware/${channel}2432s028"
        cp "$ROOT/docs/flash/${channel}2432s028/glance-esp32-2432s028.bin" "$ROOT/docs/flash/${channel}2432s028/manifest.json" \
            "$RES/Firmware/${channel}2432s028/"
    fi
done
find "$ROOT/widgets/examples" -maxdepth 1 -type f -exec cp {} "$RES/Widgets/examples/" \;
cp "$ROOT/widgets/glance.ts" "$RES/Widgets/glance.ts"
# The photo `--demo` drops on a board.
mkdir -p "$RES/Demo"
cp "$ROOT/docs/img/screens/sample-media/01-hero.png" "$RES/Demo/photo.png"

# Ad-hoc signature: Apple Silicon refuses to run unsigned code. The tools in
# Contents/MacOS are signed first, then the bundle seals them.
if command -v codesign >/dev/null 2>&1; then
    for p in glancectl glanced; do codesign --force --sign - "$APP/Contents/MacOS/$p"; done
    codesign --force --sign - "$APP"
elif command -v rcodesign >/dev/null 2>&1; then
    for p in glancectl glanced; do rcodesign sign "$APP/Contents/MacOS/$p" >/dev/null 2>&1; done
    rcodesign sign "$APP" >/dev/null 2>&1
else
    echo "warning: no codesign or rcodesign found; install.sh signs on the Mac instead" >&2
fi

tar -czf "$DIST/Glance.app.tar.gz" -C "$DIST" Glance.app
echo "built $APP ($VERSION build $BUILD, $COMMIT)"
