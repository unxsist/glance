#!/usr/bin/env bash
# The README hero and the six feature pictures, filmed from the real engine.
# Called by scripts/make-demo-media.sh; can run on its own:
#
#   scripts/media/showcase.sh            (expects release builds of glanced,
#                                         glancectl, glance-sim and a debug glance-proto;
#                                         make-demo-media.sh builds them)
#
# Every picture is what the engine sent its virtual boards (paced like a
# 921600 baud cable), filmed through the control API, then put into the
# painted bezel on the painted desk. Agents are sample sessions reported
# through the same API the Claude Code and Codex hooks use (agents.py), with
# invented projects. "Make a page" is filmed with a stand-in for the claude
# CLI that replays the run that made widgets/examples/made-cube-clock.ts
# (replay-claude): no model is called; Glance's job, sandbox, check, board
# pages and install are real. Clocks run in an invented time zone.
#
# Writes docs/img/readme/{hero.gif,feature-*.png|gif,social.jpg} and
# docs/site/media/{hero-wall.*,wall-video.mp4,video.mp4,make.mp4}.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
media="$root/scripts/media"
readme="$root/docs/img/readme"
site="$root/docs/site/media"
rel="${GLANCE_RELEASE_BIN:-$root/app/.build/release}"
dbg="${GLANCE_DEBUG_BIN:-$root/app/.build/debug}"
glanced="$rel/glanced"; ctl="$rel/glancectl"; sim="$rel/glance-sim"; proto="$dbg/glance-proto"
font="$root/art/fonts-src/ShareTechMono-Regular.ttf"
desk="$site/desk-wide.jpg"
port0="${SHOWCASE_PORT:-47630}"
export TZ="${SHOWCASE_TZ:-America/Los_Angeles}"   # not this machine's zone
w="${SHOWCASE_WORK:-$(mktemp -d)}"
mkdir -p "$w" "$readme" "$site"
py() { uv run -q --with pillow python -I "$@"; }

pids=()
cleanup() { for p in "${pids[@]}"; do kill "$p" 2>/dev/null || true; done; [ -n "${SHOWCASE_WORK:-}" ] || rm -rf "$w"; }
trap cleanup EXIT

# engine NAME PORT ARGS...: a fresh engine with its own config, token and
# widget folder in $w/NAME; never the defaults under ~/.config/glance.
engine() {
  local name=$1 port=$2; shift 2
  mkdir -p "$w/$name/widgets"
  (cd "$w/$name" && GLANCE_VIRTUAL_BAUD=921600 GLANCE_MAKE_DIR="$w/$name/make" \
    exec "$glanced" run --port "$port" --config "$w/$name/config.json" \
      --control-config "$w/$name/control.json" --widgets "$w/$name/widgets" --cockpit none "$@" \
      >"$w/$name.log" 2>&1) &
  pids+=($!)
  until [ -f "$w/$name/control.json" ]; do sleep 0.5; done
  sleep 2
  export GLANCE_CONTROL_CONFIG="$w/$name/control.json"
}
first_board() { "$ctl" boards | head -1 | cut -f1; }

# --- Bezels and clips ----------------------------------------------------------
# app/Support/bezel.png with its screen at (171,44) at 2x; the same clean-up
# and one-pixel pad as make-demo-media.sh, so the screen sits at (172,44).
magick "$root/app/Support/bezel.png" -region 650x490+166+39 -modulate 60,0 +region \
  -background none -gravity east -extent 958x570 "$w/bezel.png"
magick "$w/bezel.png" -filter Lanczos -resize 479x285 "$w/bezel-half.png"   # 1x screen at (86,22)
B2=(--bezel "$w/bezel.png" --screen 172,44 --scale 2)
B1=(--bezel "$w/bezel-half.png" --screen 86,22)

# A camera pan over a painted night street (art/src/scenes/city.jpg, made
# with GPT image), 4:3 for one board and a wide band for the wall.
city="$root/art/src/scenes/city.jpg"
ffmpeg -v error -y -loop 1 -i "$city" -vf "scale=3072:2048,zoompan=z='1.55-0.25*on/240':x='(iw-iw/zoom)*(0.05+0.9*on/240)':y='(ih-ih/zoom)*0.55':d=240:s=960x720:fps=30,format=yuv420p" \
  -frames:v 240 -c:v libx264 -crf 18 "$w/city.mp4"
ffmpeg -v error -y -loop 1 -i "$city" -vf "crop=1536:300:0:330,scale=4608:900,zoompan=z='1.5-0.4*on/240':x='(iw-iw/zoom)*(0.1+0.8*on/240)':y='(ih-ih/zoom)*0.5':d=240:s=1600x300:fps=30,format=yuv420p" \
  -frames:v 240 -c:v libx264 -crf 18 "$w/city-wide.mp4"

gif() {  # frames-dir out.gif
  ffmpeg -v error -y -framerate 10 -i "$1/%05d.png" -vf \
    "split[a][b];[a]palettegen=max_colors=256:stats_mode=full[p];[b][p]paletteuse=dither=bayer:bayer_scale=5:diff_mode=rectangle" \
    -loop 0 "$2"
}
mp4() {  # frames-dir out.mp4 width
  ffmpeg -v error -y -framerate 10 -i "$1/%05d.png" -vf "scale=$3:-2:flags=lanczos" \
    -c:v libx264 -pix_fmt yuv420p -crf 23 -preset slow -movflags +faststart "$2"
}

# --- Hero: three boards as one wall ---------------------------------------------
echo "hero (wall)"
engine wall $port0 --virtual 3 --no-serial
"$ctl" wall set $("$ctl" boards | cut -f1) >/dev/null
python3 "$media/agents.py" setup
python3 "$media/agents.py" feed 200 & pids+=($!)
mkdir -p "$w/proj/gateway"
cat > "$w/hero.json" <<EOF
{"url": "/v1/wall/screenshot?scale=1&bezels=0", "fps": 10, "seconds": 18, "glancectl": "$ctl",
 "actions": [
  {"at": 4.2, "run": ["wall", "page", "wall-pulse"]},
  {"at": 9.0, "run": ["wall", "page", "wall-clock"]},
  {"at": 10.6, "run": ["agent", "permission", "--agent", "claude", "--session", "c1", "--action", "bash",
                      "--detail", "git push origin main", "--timeout", "30"], "background": true, "cwd": "$w/proj/gateway"},
  {"at": 14.2, "tap": [118, 216], "board": "@prompt"}
 ]}
EOF
# The pulse trace and the rain take a while to fill the wall: let them run first.
"$ctl" wall page wall-pulse >/dev/null; sleep 30
"$ctl" wall page wall-matrix >/dev/null; sleep 14
python3 "$media/film.py" "$w/hero.json" "$w/hero"
grep -q allow "$w"/hero/bg-*.log || { echo "the hero's permission was not allowed by the tap" >&2; exit 1; }
py "$media/compose.py" "$w/hero" "$w/hero-2x" "${B2[@]}" --wall "$w/hero/wall.json" --backdrop "$desk" --size 3200,840
gif "$w/hero-2x" "$readme/hero.gif"
mp4 "$w/hero-2x" "$site/hero-wall.mp4" 1920
ffmpeg -v error -y -framerate 10 -i "$w/hero-2x/%05d.png" -vf scale=1920:-2:flags=lanczos -c:v libvpx-vp9 -crf 32 -b:v 0 "$site/hero-wall.webm"
magick "$w/hero-2x/00100.png" -resize 1920x -quality 86 "$site/hero-wall.jpg"
# Social preview (GitHub: Settings, Social preview; 1280x640).
magick "$w/hero-2x/00100.png" -resize 1280x -gravity center -background '#06080c' -extent 1280x640 -quality 88 "$readme/social.jpg"

# --- The wall plays a video ------------------------------------------------------
echo "wall video"
cat > "$w/wallvid.json" <<EOF
{"url": "/v1/wall/screenshot?scale=1&bezels=0", "fps": 10, "seconds": 9, "glancectl": "$ctl",
 "actions": [{"at": 0.0, "run": ["--board", "wall", "play", "$w/city-wide.mp4", "--fill", "--keep"], "background": true}]}
EOF
python3 "$media/film.py" "$w/wallvid.json" "$w/wallvid"
py "$media/compose.py" "$w/wallvid" "$w/wallvid-1x" "${B1[@]}" --wall "$w/wallvid/wall.json" --backdrop "$desk" --size 1600,420 --from 50 --to 50
cp "$w/wallvid-1x/00000.png" "$readme/feature-wall.png"
py "$media/compose.py" "$w/wallvid" "$w/wallvid-2x" "${B2[@]}" --wall "$w/wallvid/wall.json" --backdrop "$desk" --size 3200,840
mp4 "$w/wallvid-2x" "$site/wall-video.mp4" 1920

# --- Video on one board, next to its source ---------------------------------------
echo "video"
engine video $((port0 + 1)) --virtual 1 --no-serial
"$ctl" play "$w/city.mp4" --capture "$w/cap" --every 0.1 | tail -2
py "$media/side_by_side.py" "$w/cap" "$w/vid" --bezel "$w/bezel.png" --screen 172,44 --backdrop "$desk" --font "$font" \
  --label-left "THE FILE: CITY.MP4, 960x720" --label-right "THE BOARD: WHAT THE JPEG LINK DELIVERED"
mp4 "$w/vid" "$site/video.mp4" 1320
magick "$w/vid/00040.png" -resize 1320x "$readme/feature-video.png"

# --- Agents: three kinds in one cockpit, a Codex permission by touch ----------------
echo "agents"
engine agents $((port0 + 2)) --virtual 1 --no-serial
python3 "$media/agents.py" setup
timeout 6 python3 "$media/agents.py" feed 6 || true
mkdir -p "$w/proj/web"
(cd "$w/proj/web" && exec "$ctl" agent permission --agent codex --session x1 --action bash \
   --detail "npm test -- --runInBand checkout" --timeout 60 >/dev/null 2>&1) & pids+=($!)
sleep 1
python3 - <<'EOF'
import json, os, urllib.request
c = json.load(open(os.environ["GLANCE_CONTROL_CONFIG"]))
body = {"agent": "opencode", "session": "o1", "directory": "/srv/work/ml-pipeline", "machine": "buildbox",
        "event": "question", "wait": True, "timeout": 120,
        "question": {"questions": [{"question": "Cache the parsed features on disk?", "header": "Cache",
                                    "options": [{"label": "Yes, in .cache"}, {"label": "No"}], "multiSelect": False}]}}
req = urllib.request.Request(c["url"].rstrip("/") + "/v1/agents/report", method="POST", data=json.dumps(body).encode(),
                             headers={"Authorization": "Bearer " + c["token"], "Content-Type": "application/json"})
urllib.request.urlopen(req).read()
EOF
sleep 1; "$ctl" page cockpit >/dev/null; sleep 1.5
"$ctl" screenshot --scale 1 --out "$w/agents-list.png" >/dev/null
"$ctl" tap 300 10 >/dev/null; sleep 1.5          # the marker opens the oldest request: Codex's
"$ctl" screenshot --scale 1 --out "$w/agents-prompt.png" >/dev/null

# Two boards side by side, through the same compositing as the wall.
pair() {  # left.png right.png out.png
  mkdir -p "$w/pair"; rm -f "$w/pair"/*.png
  magick -size 840x240 xc:black "$1" -geometry +0+0 -composite "$2" -geometry +520+0 -composite "$w/pair/00000.png"
  echo '{"wall":{"boards":[{"rect":{"x":0,"y":0}},{"rect":{"x":520,"y":0}}]}}' > "$w/pair.json"
  py "$media/compose.py" "$w/pair" "$w/pair-out" "${B2[@]}" --margin 0 --wall "$w/pair.json" --backdrop "$desk" --size 2160,720 >/dev/null
  magick "$w/pair-out/00000.png" -resize 1440x "$3"
}
pair "$w/agents-list.png" "$w/agents-prompt.png" "$readme/feature-agents.png"

# --- Deck and now playing (the simulator's sample data) -----------------------------
echo "deck"
"$sim" render deck-custom --scale 1 --out "$w/sim" >/dev/null
"$sim" render playing-color --scale 1 --out "$w/sim" >/dev/null
pair "$w/sim/deck-custom.png" "$w/sim/playing-color.png" "$readme/feature-deck.png"

# --- Make a page -----------------------------------------------------------------------
echo "make a page (replayed agent)"
mkdir -p "$w/fakebin" "$w/claude-config"
ln -sf "$media/replay-claude" "$w/fakebin/claude"
PATH="$w/fakebin:$PATH" CLAUDE_CONFIG_DIR="$w/claude-config" engine make $((port0 + 3)) --virtual 1 --no-serial
"$ctl" make agents | head -1
cat > "$w/make.json" <<EOF
{"url": "/v1/boards/$(first_board)/screenshot?scale=1", "fps": 10, "seconds": 46, "glancectl": "$ctl",
 "actions": [{"at": 1.0, "run": ["make", "a slowly rotating wireframe cube with the time underneath", "--no-wait"]},
             {"at": 34.0, "tap": [100, 210]},
             {"at": 36.5, "tap": [230, 200]}]}
EOF
"$ctl" page clock >/dev/null; sleep 1
python3 "$media/film.py" "$w/make.json" "$w/make"
"$ctl" make list | grep -q cube || { echo "the made page was not installed" >&2; exit 1; }
echo '{"wall":{"boards":[{"rect":{"x":0,"y":0}}]}}' > "$w/one.json"
# The agent's minute of work plays three times faster; the finished page runs in real time.
py "$media/compose.py" "$w/make" "$w/make-2x" "${B2[@]}" --margin 0 --wall "$w/one.json" --backdrop "$desk" --size 1400,740 \
  --caption 'glancectl make "a slowly rotating wireframe cube with the time underneath"' --font "$font" --every 3 --fast-until 335
gif "$w/make-2x" "$readme/feature-make.gif"
mp4 "$w/make-2x" "$site/make.mp4" 1400

# --- Wireless: a stand-in board paired over its "cable", then on Wi-Fi -------------------
echo "wireless"
mkdir -p "$w/wifi"
(cd "$w/wifi" && exec "$proto" wifi-board --uid 240ac4123456 --pty "$w/wifi/tty" --state "$w/wifi/board.json" \
   --discover 127.255.255.255 --address 192.0.2.20 --network ExampleNet --stats 60 >"$w/wifi-board.log" 2>&1) &
board_pid=$!; pids+=($board_pid)
sleep 2
engine wifi $((port0 + 4)) --board "$w/wifi/tty"   # serial scanning stays on: --no-serial would drop --board too
until "$ctl" boards 2>/dev/null | grep -q connected; do sleep 1; done
python3 "$media/agents.py" setup
{
  echo '$ glancectl wifi setup --ssid ExampleNet'
  GLANCE_WIFI_PASSWORD=example-pass "$ctl" wifi setup --ssid ExampleNet --hint 127.0.0.1 | head -1
  sleep 3
  kill -USR2 $board_pid           # pull the cable
  until "$ctl" wifi | grep -q "link wifi, ONLINE"; do sleep 1; done
  echo '$ glancectl wifi'
  "$ctl" wifi
} > "$w/wifi.txt"
timeout 5 python3 "$media/agents.py" feed 5 || true
"$ctl" page cockpit >/dev/null; sleep 1.5
"$ctl" screenshot --scale 1 --out "$w/wifi-board.png" >/dev/null
py "$media/terminal.py" "$w/wifi-board.png" "$w/wifi.txt" "$w/feature-wireless.png" --bezel "$w/bezel.png" \
  --screen-at 172,44 --backdrop "$desk" --font "$font"
magick "$w/feature-wireless.png" -resize 1440x "$readme/feature-wireless.png"

for f in "$readme"/feature-*.png; do magick "$f" -define png:compression-level=9 "$f"; done
du -h "$readme"/hero.gif "$readme"/feature-* "$site"/hero-wall.* "$site"/wall-video.mp4 "$site"/video.mp4 "$site"/make.mp4
