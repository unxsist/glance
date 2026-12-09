#!/usr/bin/env bash
# Installs the latest Glance on this Mac and opens it.
#
#   curl -fsSL https://raw.githubusercontent.com/unxsist/glance/main/install.sh | bash
#
# That is the desktop app, the same app as on Linux and Windows. For the menu
# bar app instead:
#
#   curl -fsSL https://raw.githubusercontent.com/unxsist/glance/main/install.sh | GLANCE_APP=menu-bar bash
#
# Both are called Glance.app, so one replaces the other; settings, deck and
# pairings stay, because both run the same engine on the same files.
# Set GLANCE_DEST to install somewhere other than ~/Applications.
# GLANCE_ARCHIVE installs from a downloaded .tar.gz instead of the latest
# release, and GLANCE_NO_OPEN=1 leaves the app closed (CI uses both).
set -euo pipefail

REPO="unxsist/glance"
KIND="${GLANCE_APP:-desktop}"

case "$KIND" in
  desktop)
    ASSET="Glance-desktop-macos.tar.gz"
    BUNDLE_ID="io.github.unxsist.glance.desktop"
    CHECK="Contents/MacOS/glanced"
    NAME="the Glance desktop app"
    ;;
  menu-bar)
    ASSET="Glance.app.tar.gz"
    BUNDLE_ID="io.github.unxsist.glance"
    CHECK="Contents/MacOS/Glance"
    NAME="the Glance menu bar app"
    ;;
  *) echo "GLANCE_APP is '$KIND'; use desktop (the default) or menu-bar." >&2; exit 1 ;;
esac

[[ "$(uname -s)" == "Darwin" ]] || { echo "This installs Glance on a Mac. On Linux and Windows, download the app from https://github.com/$REPO/releases/latest" >&2; exit 1; }
[[ "$(uname -m)" == "arm64" ]] || { echo "Glance needs an Apple Silicon Mac." >&2; exit 1; }
MACOS="$(sw_vers -productVersion)"
(( ${MACOS%%.*} >= 26 )) || { echo "Glance needs macOS 26 or later; this Mac has $MACOS." >&2; exit 1; }

bundle_id() { /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null || true; }

# Update the copy that is already there: one moved to /Applications by hand
# is updated in place instead of getting a second one in ~/Applications.
if [[ -n "${GLANCE_DEST:-}" ]]; then
  DEST="$GLANCE_DEST"
elif [[ -d /Applications/Glance.app && -w /Applications && ! -d "$HOME/Applications/Glance.app" ]]; then
  DEST="/Applications"
else
  DEST="$HOME/Applications"
fi
APP="$DEST/Glance.app"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

if [[ -n "${GLANCE_ARCHIVE:-}" ]]; then
  cp "$GLANCE_ARCHIVE" "$TMP/glance.tar.gz"
else
  echo "Downloading $NAME..."
  curl -fsSL "https://github.com/$REPO/releases/latest/download/$ASSET" -o "$TMP/glance.tar.gz"
fi
tar -xzf "$TMP/glance.tar.gz" -C "$TMP"
[[ -x "$TMP/Glance.app/$CHECK" ]] || { echo "The download did not contain Glance.app." >&2; exit 1; }

if [[ -d "$APP" ]]; then
  OLD="$(bundle_id "$APP")"
  if [[ "$OLD" == "io.github.unxsist.glance" && "$KIND" == "desktop" ]]; then
    echo "The desktop app replaces the menu bar app at $APP."
  elif [[ "$OLD" == "io.github.unxsist.glance.desktop" && "$KIND" == "menu-bar" ]]; then
    echo "The menu bar app replaces the desktop app at $APP."
  fi
fi

# Quit whichever Glance runs; the desktop app's engine stops with it.
pkill -x Glance 2>/dev/null || true
pkill -x glance-desktop 2>/dev/null || true
for _ in 1 2 3 4 5 6 7 8 9 10; do
  pgrep -f "$APP/Contents/MacOS/" > /dev/null 2>&1 || break
  sleep 0.5
done

mkdir -p "$DEST"
rm -rf "$APP"
mv "$TMP/Glance.app" "$APP"

# The release is ad-hoc signed where it was built. Re-sign with Apple's own
# tool so the signature is one this Mac produced (the engine and command-line
# tools in Contents/MacOS too), and drop any quarantine flag.
xattr -cr "$APP" 2>/dev/null || true
codesign --force --deep --sign - "$APP"
[[ "$(bundle_id "$APP")" == "$BUNDLE_ID" ]] || echo "Note: $APP reports bundle id '$(bundle_id "$APP")'."

echo
if [[ "$KIND" == "desktop" ]]; then
  "$APP/Contents/MacOS/glanced" pages > /dev/null || { echo "The engine in $APP did not start; please report this." >&2; exit 1; }
  [[ -n "${GLANCE_NO_OPEN:-}" ]] || open "$APP"
  echo "Glance is open. Plug in a board, or pick Open a virtual one. Installed at $APP"
  echo "The self-test is in Settings > Self-test."
else
  echo "Self-test (paste this into an issue if something is wrong):"
  echo
  "$APP/Contents/MacOS/Glance" --doctor || echo "(the self-test found problems; please report the output above)"
  echo
  [[ -n "${GLANCE_NO_OPEN:-}" ]] || open "$APP"
  echo "Glance is running: look for its icon in the menu bar. Installed at $APP"
  echo "Run the self-test again any time: $APP/Contents/MacOS/Glance --doctor"
fi
