#!/usr/bin/env bash
# Installs the latest Glance release on this Mac and starts it.
#
#   curl -fsSL https://raw.githubusercontent.com/unxsist/glance/main/install.sh | bash
#
# Set GLANCE_DEST to install somewhere other than ~/Applications.
set -euo pipefail

REPO="unxsist/glance"
DEST="${GLANCE_DEST:-$HOME/Applications}"
APP="$DEST/Glance.app"

[[ "$(uname -s)" == "Darwin" ]] || { echo "Glance is a macOS app; run this on your Mac." >&2; exit 1; }
[[ "$(uname -m)" == "arm64" ]] || { echo "Glance needs an Apple Silicon Mac." >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "Downloading the latest Glance..."
curl -fsSL "https://github.com/$REPO/releases/latest/download/Glance.app.tar.gz" -o "$TMP/Glance.app.tar.gz"
tar -xzf "$TMP/Glance.app.tar.gz" -C "$TMP"
[[ -x "$TMP/Glance.app/Contents/MacOS/Glance" ]] || { echo "Download did not contain Glance.app." >&2; exit 1; }

pkill -x Glance 2>/dev/null || true
mkdir -p "$DEST"
if [[ -d "$APP" ]]; then rm -rf "$APP"; fi
mv "$TMP/Glance.app" "$APP"

# The release is ad-hoc signed where it was built. Re-sign with Apple's own
# tool so the signature is one this Mac produced (the command-line tools in
# Contents/MacOS too), and drop any quarantine flag.
xattr -cr "$APP" 2>/dev/null || true
codesign --force --deep --sign - "$APP"

echo
echo "Self-test (paste this into an issue if something is wrong):"
echo
"$APP/Contents/MacOS/Glance" --doctor || echo "(the self-test found problems; please report the output above)"
echo
open "$APP"
echo "Glance is running: look for its icon in the menu bar. Installed at $APP"
echo "Run the self-test again any time: $APP/Contents/MacOS/Glance --doctor"
