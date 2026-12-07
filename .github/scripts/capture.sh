#!/usr/bin/env bash
# Launches Glance in its demo mode on a CI Mac and photographs it.
#
#   .github/scripts/capture.sh dist/Glance.app out/screens
#
# The app (`--demo --capture DIR`) opens the studio, walks through its tabs and
# opens the menu bar panel. At each step it writes its own rendering of the
# window (DIR/<step>.png, drawn by AppKit, needs no permission) and then a
# marker DIR/<step>.ready. This script answers each marker with a real
# screen capture (DIR/screen-<step>.png) and DIR/<step>.ack, so both kinds
# of picture show the same moment.
set -uo pipefail

APP="${1:?usage: capture.sh Glance.app OUTDIR}"
OUT="${2:?usage: capture.sh Glance.app OUTDIR}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"

# A clean desktop: hide other windows' clutter is not possible, but the dock
# and wallpaper are fine as they are.
"$APP/Contents/MacOS/Glance" --demo --capture "$OUT" > "$OUT/app.log" 2>&1 &
PID=$!

deadline=$((SECONDS + 240))
last_progress=$SECONDS
while kill -0 "$PID" 2>/dev/null; do
    shopt -s nullglob
    for marker in "$OUT"/*.ready; do
        step="$(basename "$marker" .ready)"
        [[ -e "$OUT/$step.ack" ]] && continue
        screencapture -x -t png "$OUT/screen-$step.png" 2> "$OUT/screen-$step.err" || true
        [[ -s "$OUT/screen-$step.err" ]] || rm -f "$OUT/screen-$step.err"
        touch "$OUT/$step.ack"
        echo "captured $step"
        last_progress=$SECONDS
    done
    shopt -u nullglob
    if (( SECONDS > deadline )) || (( SECONDS - last_progress > 90 )); then
        echo "the app made no progress; stopping it" >&2
        screencapture -x -t png "$OUT/screen-timeout.png" || true
        kill "$PID" 2>/dev/null
        break
    fi
    sleep 0.3
done
wait "$PID"
status=$?
echo "app exited with $status"
echo "---- app log (tail)"
tail -60 "$OUT/app.log"
rm -f "$OUT"/*.ready "$OUT"/*.ack
ls -la "$OUT"
# Fail when the app produced no pictures at all.
compgen -G "$OUT/*.png" > /dev/null || { echo "no screenshots" >&2; exit 1; }
exit "$status"
