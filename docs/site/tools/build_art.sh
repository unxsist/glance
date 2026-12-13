#!/usr/bin/env bash
# The site's pictures, from the marketing kit and the UI mock-ups.
#
#   docs/site/tools/build_art.sh MARKETING_KIT UI_MOCKUPS
#
# Everything is resized, recompressed and written without metadata into
# docs/site/img/. The gallery renders carry a line of small print in their
# bottom edge; C() crops that strip off and keeps the picture 4:3.
# Needs ImageMagick 7 with WebP.
set -euo pipefail
kit="$1"; ui="$2"
here="$(cd "$(dirname "$0")" && pwd)"; out="$here/../img"
mkdir -p "$out/lineup" "$out/cases" "$out/stage" "$out/app" "$out/icons" "$out/bg"
W() { magick "$1" -auto-orient -strip -resize "$2" -define webp:method=6 -quality "$3" "$4"; }
C() { magick "$1" -auto-orient -strip -gravity north -crop 94%x94%+0+0 +repage -resize "$2" -define webp:method=6 -quality "$3" "$4"; }

# Night Shift and Afterglow. Keep the Pod crop in sync with fitScreen in home.js.
magick "$here/../../../art/src/scenes/city.jpg" -strip -quality 83 "$out/bg/night-shift.webp"
magick "$here/../art/emblem.png" -strip -resize 96x96 -define webp:lossless=true "$out/mark.webp"
magick "$kit/art/backdrops/family_skyline.png" -strip -quality 91 "$out/bg/skyline.webp"
for spec in pod:895x655+160+327 terminal:784x787+231+258 console:922x506+143+387 link:876x337+155+462 radio:903x764+128+255; do
  c="${spec%:*}"
  magick "$kit/masters/$c/lineup.png" -crop "${spec#*:}" +repage -strip -quality 93 "$out/lineup/$c.webp"
done

# the Pod on the painted desk
C "$kit/printables/pod/02-hero.jpg" 1680x 80 "$out/hero-pod.webp"
C "$kit/printables/pod/02-hero.jpg" 900x 78 "$out/hero-pod-900.webp"
# the five together
W "$kit/masters/family/family-wide.png" 1920x 80 "$out/family.webp"
W "$kit/masters/family/family-wide.png" 960x 78 "$out/family-960.webp"
# one picture per case
for c in pod link terminal console radio; do
  C "$kit/printables/$c/02-hero.jpg" 960x 80 "$out/cases/$c.webp"
done
# painted rooms behind the three live cases (softened: they sit far behind the desk)
for pair in terminal:terminal_archive console:console_deck radio:radio_room; do
  c="${pair%%:*}"; src="${pair##*:}"
  magick "$kit/art/backdrops/$src.png" -strip -resize 1280x -blur 0x2.2 -define webp:method=6 -quality 72 "$out/stage/$c-room.webp"
done
# (the desktop app's pictures are its own screenshots now: README.md, "The app")
# the look's own parts
magick "$ui/assets/img/city-blur.jpg" -strip -quality 80 "$out/bg/city-blur.jpg"
magick "$kit/art/backdrops/family_skyline.png" -strip -resize 900x -blur 0x6 -define webp:method=6 -quality 60 "$out/bg/skyline-blur.webp"
magick "$ui/assets/img/grain.png" -strip -resize 160x160 -colorspace Gray -depth 4 "$out/bg/grain.png"
magick "$ui/assets/img/app-icon.png" -strip -resize 96x96 -define webp:lossless=true "$out/emblem.webp"
magick "$ui/assets/img/app-icon.png" -strip -resize 64x64 "$out/favicon.png"
magick "$ui/assets/img/app-icon.png" -strip -resize 180x180 "$out/touch-icon.png"
for i in agent allow deny needs-you done running usb bolt sparkle lamp home music monitor keyboard clock cost code git link lock shell web play pause back next previous settings deploy timer fan temperature launch bell think; do
  magick "$ui/assets/img/icons/$i.png" -strip -resize 64x64 -define png:compression-level=9 "$out/icons/$i.png"
done
for k in key-dim key-lit-accent; do magick "$ui/assets/img/art/b/$k.png" -strip "$out/$k.png"; done
# the poster of the "make a page" film: one of its own frames (needs ffmpeg)
tmp="$(mktemp -d)"; ffmpeg -v error -y -ss 9 -i "$here/../media/make.mp4" -frames:v 1 "$tmp/p.png"
W "$tmp/p.png" 1280x 80 "$out/make-poster.webp"; rm -r "$tmp"
# the wall film's first picture (the film itself is made by scripts/make-demo-media.sh)
W "$here/../media/hero-wall.jpg" 1920x 76 "$out/wall-poster.webp"
