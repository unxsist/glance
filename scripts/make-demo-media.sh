#!/usr/bin/env bash
# Renders the README and website media from the real screens: every picture is
# what the renderer draws (glance-sim and glanced), composited into the painted
# board bezel (app/Support/bezel.png) so it looks like the device.
#
#   scripts/make-demo-media.sh            build, then render everything
#   SKIP_BUILD=1 scripts/make-demo-media.sh
#   KEEP_WORK=1  scripts/make-demo-media.sh   keep the intermediate frames
#
# Needs: swift (Linux or macOS), ImageMagick 7 (`magick`), ffmpeg with libwebp,
# python3 (for the example widget). Writes:
#   docs/img/readme/   hero.gif, wall.png, the feature stills, social.png
#   docs/site/media/   bezel, 1x screens and animated 1x loops for the website
#
# Pixel art is only ever scaled by whole factors with nearest neighbour: the
# screen is 320x240 and sits in the bezel at exactly 2x (bezel.json), or at 1x
# in the half-size bezel used for grids.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
scratch="${GLANCE_SCRATCH:-.build-docs}"
readme="$root/docs/img/readme"
site="$root/docs/site/media"
work="${WORK:-$(mktemp -d)}"
[ -n "${KEEP_WORK:-}" ] || trap 'rm -rf "$work"' EXIT
mkdir -p "$readme" "$site" "$work"/{s,f,b,w}

for tool in magick ffmpeg python3; do
  command -v $tool >/dev/null || { echo "$tool not found" >&2; exit 1; }
done

if [ -z "${SKIP_BUILD:-}" ]; then
  [ -f ~/.local/share/swiftly/env.sh ] && source ~/.local/share/swiftly/env.sh
  (cd "$root/app" && swift build --scratch-path "$scratch" --product glance-sim && swift build --scratch-path "$scratch" --product glanced)
fi
bin="$root/app/$scratch/debug"
sim="$bin/glance-sim"
glanced="$bin/glanced"

# "Needs you" count on every page, as with the sample cockpit's two requests.
attention=2
fps=20           # base rate of the animations; each page still changes only at its own rate

# --- Bezel -------------------------------------------------------------------
# bezel.png has its screen at (171,44), 640x480. The painted art has a faint
# green line left over from its chroma key around the opening: take the colour
# out of the few pixels around it. A one-pixel pad on the left makes every
# offset even, so the half-size bezel puts a 1x screen at whole pixels.
bezel="$work/bezel.png"
magick "$root/app/Support/bezel.png" -region 650x490+166+39 -modulate 60,0 +region \
  -background none -gravity east -extent 958x570 "$bezel"
sx=172; sy=44                                  # 2x screen origin in $bezel
half="$work/bezel-half.png"
magick "$bezel" -filter Lanczos -resize 479x285 "$half"   # screen at (86,22), 320x240

# A board: screen (320x240 PNG) at 2x in the full bezel, transparent outside.
board() {  # in out
  magick -size 958x570 xc:none \( "$1" -filter point -resize 200% \) -geometry +$sx+$sy -composite \
    "$bezel" -composite "$2"
}
# A small board: screen at 1x in the half-size bezel.
small_board() {  # in out
  magick -size 479x285 xc:none "$1" -geometry +86+22 -composite "$half" -composite "$2"
}
# Soft shadow under a transparent board, so it sits on light and dark pages.
shadow() {  # in out [blur] [offset]
  magick "$1" \( +clone -background black -shadow "60x${3:-14}+0+${4:-12}" \) +swap \
    -background none -layers merge +repage "$2"
}
# Boards in a row or grid with shadows, transparent background.
grid() {  # out cols gap file...
  local out=$1 cols=$2 gap=$3; shift 3
  local i=0 rows=()
  local row=()
  for f in "$@"; do
    row+=("$f"); i=$((i + 1))
    if [ $((i % cols)) -eq 0 ]; then
      magick -background none "${row[@]}" -splice ${gap}x0 +append -chop ${gap}x0 "$work/row$i.png"
      rows+=("$work/row$i.png"); row=()
    fi
  done
  [ ${#row[@]} -gt 0 ] && { magick -background none "${row[@]}" -splice ${gap}x0 +append -chop ${gap}x0 "$work/rowlast.png"; rows+=("$work/rowlast.png"); }
  magick -background none "${rows[@]}" -splice 0x${gap} -append -chop 0x${gap} "$out"
}
optimise() {  # png: lossless recompress
  magick "$1" -define png:compression-level=9 -define png:compression-filter=5 "$1"
}

# --- Screens -------------------------------------------------------------------
shot() {  # id theme time -> $work/s/<id>-<theme>.png
  local out="$work/s/$1-$2.png"
  "$sim" render "$1" --scale 1 --theme "$2" --time "${3:-1.0}" --attention $attention --out "$work/s/tmp" >/dev/null
  mv "$work/s/tmp/$1.png" "$out"
}
echo "screens"
for id in cockpit cockpit-permission cockpit-detail cockpit-question-multi cockpit-replies launch launch-confirm \
  clock clock-orbital clock-binary burn vitals radar pulse focus-running media-holo \
  agent-feed agent-feed-progress agent-feed-question agent-feed-metric agent-canvas agent-canvas-pixels kit-brand; do
  shot $id neon
done
shot life neon 20
shot matrix neon 6
shot pulse neon 4
for t in amber matrix; do
  for id in cockpit radar burn clock pulse vitals agent-canvas; do shot $id $t; done
done

# Widgets come from the real widget runner (glanced), not the simulator. The
# first is the example in the README, kept here so the picture matches it.
mkdir -p "$work/widgets"
cat > "$work/widgets/load.py" <<'EOF'
# glance: interval=5 title="Load"
import json, os

load1, load5, load15 = os.getloadavg()
cores = os.cpu_count()
busy = min(load1 / cores, 1.0)
tone = "danger" if busy > 0.9 else "warn" if busy > 0.6 else "ok"

print(json.dumps([
    {"op": "background"},
    {"op": "header", "title": "LOAD", "trailing": f"{cores} CORES"},
    {"op": "gauge", "center": [86, 130], "r": 62, "value": busy, "tone": tone, "label": f"{busy:.0%}"},
    {"op": "stat", "x": 184, "y": 44, "label": "1 MIN", "value": f"{load1:.2f}", "tone": tone},
    {"op": "stat", "x": 184, "y": 104, "label": "5 MIN", "value": f"{load5:.2f}"},
    {"op": "stat", "x": 184, "y": 164, "label": "15 MIN", "value": f"{load15:.2f}"},
]))
EOF
cp "$root"/widgets/examples/*.ts "$root"/widgets/examples/*.py "$work/widgets/" 2>/dev/null || true
cp "$root/widgets/glance.ts" "$work/glance.ts"
echo "widgets"
if GLANCE_GIT_REPO="$root" "$glanced" shot --standalone --widgets "$work/widgets" --pages widget:load,widget:git-status,widget:load-radar \
     --cockpit sample --scale 1 --wait 4 --out "$work/w" >/dev/null 2>"$work/widgets.log"; then
  for w in load git-status load-radar; do cp "$work/w/widget-$w.png" "$work/s/widget-$w-neon.png"; done
else
  echo "widget shots failed (see below); using the simulator's agent canvas instead" >&2
  tail -5 "$work/widgets.log" >&2
  for w in load git-status load-radar; do cp "$work/s/agent-canvas-neon.png" "$work/s/widget-$w-neon.png"; done
fi

# --- Stills --------------------------------------------------------------------
echo "stills"
B="$work/b"
big() { board "$work/s/$1-${2:-neon}.png" "$B/$1-${2:-neon}.png"; shadow "$B/$1-${2:-neon}.png" "$B/$1-${2:-neon}-s.png"; echo "$B/$1-${2:-neon}-s.png"; }
lil() { small_board "$work/s/$1-${2:-neon}.png" "$B/$1-${2:-neon}-h.png"; shadow "$B/$1-${2:-neon}-h.png" "$B/$1-${2:-neon}-hs.png" 9 7; echo "$B/$1-${2:-neon}-hs.png"; }

grid "$readme/cockpit.png" 2 0 "$(big cockpit)" "$(big cockpit-permission)"
grid "$readme/agents.png" 2 0 "$(big agent-feed-question)" "$(big agent-canvas)"
grid "$readme/widgets.png" 2 0 "$(big widget-load)" "$(big widget-git-status)"
grid "$readme/desk.png" 3 0 "$(lil clock)" "$(lil clock-orbital)" "$(lil radar)" "$(lil pulse)" "$(lil burn)" "$(lil vitals)"
grid "$readme/themes.png" 3 0 "$(lil cockpit neon)" "$(lil cockpit amber)" "$(lil cockpit matrix)"
grid "$readme/wall.png" 4 0 \
  "$(lil cockpit)" "$(lil radar)" "$(lil pulse amber)" "$(lil clock)" \
  "$(lil burn)" "$(lil agent-canvas)" "$(lil matrix)" "$(lil vitals matrix)" \
  "$(lil launch)" "$(lil agent-feed-progress)" "$(lil focus-running)" "$(lil clock-orbital)"

# --- Backdrop ------------------------------------------------------------------
# The painted desk scene without a device (docs/site/media/desk.jpg, made with
# GPT image), cropped around its middle, for the hero and the social card.
desk="$site/desk.jpg"
backdrop() {  # w h out
  if [ -f "$desk" ]; then
    magick "$desk" -resize "$1x$2^" -gravity center -extent "$1x$2" "$3"
  else
    magick -size "$1x$2" radial-gradient:'#16202a'-'#06080b' "$3"
  fi
}

# --- Hero animation ------------------------------------------------------------
# id:fps:seconds:warmup. fps is the page's own frame rate (framesPerSecond),
# so motion is shown at the speed the board would show it.
sequence=(
  cockpit:8:3.2:0
  cockpit-permission:6:2.4:0
  radar:8:3.4:0
  pulse:12:3.2:3
  agent-feed-question:4:2.4:0
  matrix:10:2.4:5
  clock-orbital:4:2.2:0
  life:6:3.0:12
  agent-canvas-pixels:2:2.2:0
)
echo "hero frames"
F="$work/f"; n=0
frame_out() { printf "%s/%05d.png" "$F" "$n"; }
prev=""
for item in "${sequence[@]}"; do
  IFS=: read -r id pfps secs warm <<<"$item"
  dir="$work/seq/$id"
  total=$(python3 -c "print($secs + $warm + 1)")
  "$sim" frames "$id" --fps "$pfps" --seconds "$total" --scale 1 --attention $attention --out "$dir" >/dev/null
  count=$(python3 -c "print(round($secs * $fps))")
  first="$dir/$(python3 -c "import math; print('%04d' % math.floor($warm * $pfps))").png"
  # Page change: the deck's ease-out slide (Deck.transitionTime 0.22 s).
  if [ -n "$prev" ]; then
    for k in 1 2 3 4; do
      shift=$(python3 -c "p=$k/4.4; print(int(320*(1-(1-p)*(1-p))))")
      magick -size 320x240 xc:black "$prev" -geometry -$shift+0 -composite "$first" -geometry +$((320 - shift))+0 -composite "$(frame_out)"
      n=$((n + 1))
    done
  fi
  for ((k = 0; k < count; k++)); do
    idx=$(python3 -c "import math; print('%04d' % math.floor(($warm + $k / $fps) * $pfps + 1e-6))")
    cp "$dir/$idx.png" "$(frame_out)"
    prev="$dir/$idx.png"
    n=$((n + 1))
  done
done
echo "  $n frames"

# 1x loop for the website (it draws the bezel itself and scales the screen
# with image-rendering: pixelated).
ffmpeg -v error -y -framerate $fps -i "$F/%05d.png" -c:v libwebp_anim -lossless 1 -loop 0 "$site/hero-loop.webp"

# README hero: the board on the painted desk, every frame. The backdrop and
# bezel do not move, so the GIF stores them once and then only the screen.
hw=1360; hh=760
bx=$(( (hw - 958) / 2 )); by=$(( (hh - 570) / 2 ))
backdrop $hw $hh "$work/hero-bg.png"
magick "$bezel" -background black -shadow 70x22+0+0 +repage "$work/hero-shadow.png"
pad=$(( ($(magick identify -format %w "$work/hero-shadow.png") - 958) / 2 ))
magick "$work/hero-bg.png" "$work/hero-shadow.png" -geometry +$((bx - pad))+$((by - pad + 22)) -composite "$work/hero-under.png"
hx=$((bx + sx)); hy=$((by + sy))
mkdir -p "$work/h"
export work hx hy bx by bezel
hero_frame() {
  magick "$work/hero-under.png" \( "$1" -filter point -resize 200% \) -geometry +$hx+$hy -composite \
    "$bezel" -geometry +$bx+$by -composite "$work/h/$(basename "$1")"
}
export -f hero_frame
ls "$F"/*.png | xargs -P "$(nproc)" -I{} bash -c 'hero_frame {}'
ffmpeg -v error -y -framerate $fps -i "$work/h/%05d.png" -vf \
  "split[a][b];[a]palettegen=max_colors=256:stats_mode=full[p];[b][p]paletteuse=dither=bayer:bayer_scale=5:diff_mode=rectangle" \
  -loop 0 "$readme/hero.gif"

# Social preview (GitHub: Settings, Social preview; 1280x640).
backdrop 1280 640 "$work/social-bg.png"
magick "$work/social-bg.png" \( "$B/cockpit-neon-s.png" -resize 50% \) -gravity center -geometry +0+0 -composite \
  -quality 88 "$readme/social.jpg"

# --- Website -------------------------------------------------------------------
echo "site"
magick "$bezel" -quality 90 -define webp:alpha-quality=100 "$site/bezel.webp"
mkdir -p "$site/screens"
for f in "$work"/s/*.png; do cp "$f" "$site/screens/$(basename "$f" .png | sed 's/-neon$//').png"; done
# Animated 1x loops of the pages that move.
for item in cockpit:8:4:0 radar:8:4:0 pulse:12:4:3 matrix:10:4:5 life:6:5:12 clock-orbital:4:4:0; do
  IFS=: read -r id pfps secs warm <<<"$item"
  dir="$work/loop/$id"
  "$sim" frames "$id" --fps "$pfps" --seconds "$(python3 -c "print($secs + $warm)")" --scale 1 --attention $attention --out "$dir" >/dev/null
  skip=$(python3 -c "print(int($warm * $pfps))")
  ffmpeg -v error -y -framerate "$pfps" -start_number "$skip" -i "$dir/%04d.png" -c:v libwebp_anim -lossless 1 -loop 0 "$site/screens/$id.webp"
done

# Painted chrome for the page: the greyscale UI art re-coloured through a
# luminance ramp, as the app does per theme (dark -> neon -> hot core).
art="$root/docs/site/art"
mkdir -p "$art"
cat > "$work/tint.py" <<'EOF'
import sys
from PIL import Image
src, out, dark, mid, light, scale, gamma = sys.argv[1:8]
hx = lambda h: tuple(int(h[i:i + 2], 16) for i in (1, 3, 5))
d, m, l = hx(dark), hx(mid), hx(light)
im = Image.open(src).convert("LA")
s = float(scale)
if s != 1:
    im = im.resize((round(im.width * s), round(im.height * s)), Image.LANCZOS)
lut = []
for c in range(3):
    for v in range(256):
        t = (v / 255) ** float(gamma)
        lut.append(int(d[c] + (m[c] - d[c]) * t / .5) if t < .5 else int(m[c] + (l[c] - m[c]) * (t - .5) / .5))
lum, alpha = im.split()
rgb = Image.merge("RGB", (lum, lum, lum)).point(lut)
rgb.putalpha(alpha)
rgb.save(out, optimize=True)
EOF
tint() {  # src out tone scale [gamma: >1 keeps dark surfaces dark]
  case $3 in
    cyan) ramp=('#010305' '#00d8f0' '#f0ffff') ;;
    magenta) ramp=('#040106' '#ff2bd6' '#fff0fc') ;;
    amber) ramp=('#050301' '#ffb020' '#fff6e0') ;;
  esac
  uv run -q --with pillow python -I "$work/tint.py" "$root/art/src/$1" "$art/$2" "${ramp[@]}" "$4" "${5:-1}"
}
tint brand/wordmark.png wordmark.png cyan 0.75
tint brand/emblem.png emblem.png cyan 0.25
tint frames/panel_hi.png panel.png cyan 0.5 1.7
tint frames/panel_alert.png panel-warn.png amber 0.5 1.7
tint frames/header.png header.png cyan 0.5 1.3
tint frames/button.png button.png cyan 0.35
tint frames/button.png button-hot.png magenta 0.35
fonts="$root/docs/site/fonts"
mkdir -p "$fonts"
cp "$root"/art/fonts-src/{Orbitron.ttf,Orbitron-OFL.txt,ChakraPetch-Medium.ttf,ChakraPetch-Bold.ttf,ChakraPetch-OFL.txt,ShareTechMono-Regular.ttf,ShareTechMono-OFL.txt} "$fonts/"

for f in "$readme"/*.png; do optimise "$f"; done
for f in "$site"/screens/*.png; do optimise "$f"; done
echo
du -h "$readme"/* "$site"/*.webp "$site"/*.jpg 2>/dev/null | sort -k2
du -sh "$site/screens"
