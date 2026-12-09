#!/usr/bin/env bash
# Builds the firmware with PlatformIO and refreshes the web flasher in
# docs/flash/ (served by GitHub Pages at https://unxsist.github.io/glance/flash/):
# per board a single merged image to write at offset 0, and its ESP Web Tools
# manifest.
#
#   ESP32-2432S024 (2.4")  glance-esp32-2432s024.bin, manifest.json
#   ESP32-2432S028 (2.8")  2432s028/glance-esp32-2432s028.bin, 2432s028/manifest.json
#
# `docs/flash/` is the stable firmware, the one the site and the apps offer.
# A preview, a newer build published next to it for a while, goes to
# `docs/flash/preview/` with the same layout; the flasher page then needs its
# preview box back, while the apps offer the choice by themselves once the
# folder is there.
#
#   scripts/build-firmware.sh             stable, to docs/flash/ (also --stable)
#   scripts/build-firmware.sh --preview   a preview, to docs/flash/preview/
#   options:
#     --board 2432s024|2432s028   one board only (default: both)
#     --out DIR                   write there instead of the channel's folder
#   (needs `pio`: uv tool install platformio)
set -euo pipefail

usage() { echo "usage: scripts/build-firmware.sh [--stable | --preview] [--board 2432s024|2432s028] [--out DIR]" >&2; exit 2; }

channel="--stable"
case "${1:-}" in
    --preview|--stable) channel="$1"; shift ;;
esac
boards="2432s024 2432s028"
out_override=""
while [ $# -gt 0 ]; do
    case "$1" in
        --board) [ $# -ge 2 ] || usage; boards="$2"; shift 2 ;;
        --out) [ $# -ge 2 ] || usage; out_override="$2"; shift 2 ;;
        *) usage ;;
    esac
done
for board in $boards; do
    case "$board" in 2432s024|2432s028) ;; *) echo "unknown board $board" >&2; usage ;; esac
done

root="$(cd "$(dirname "$0")/.." && pwd)"
fw="$root/firmware"
out="$root/docs/flash"
[ "$channel" = "--preview" ] && out="$out/preview"
if [ -n "$out_override" ]; then
    mkdir -p "$out_override"
    out="$(cd "$out_override" && pwd)"
fi

command -v pio >/dev/null || { echo "pio not found; install it with: uv tool install platformio" >&2; exit 1; }

cd "$fw"
# Code that asserts carries its own path (__FILE__) into the image, and the
# framework is compiled from the builder's home folder. The image is
# published: keep that folder's name out of it.
export PLATFORMIO_BUILD_FLAGS="${PLATFORMIO_BUILD_FLAGS:-} -ffile-prefix-map=$HOME=."

version="$(sed -nE 's/.*-DGLANCE_FW_(MAJOR|MINOR|PATCH)=([0-9]+).*/\2/p' platformio.ini | paste -sd.)"
[ -n "$version" ] || { echo "cannot read the firmware version from platformio.ini" >&2; exit 1; }

for board in $boards; do
    env="esp32-$board"
    image="glance-$env.bin"
    model="ESP32-$(echo "$board" | tr '[:lower:]' '[:upper:]')"  # bash 3 (macOS) has no ${x^^}
    if [ "$board" = "2432s024" ]; then
        dir="$out"
        name="Glance"
    else
        dir="$out/$board"
        name="Glance for $model"
    fi

    pio run -e "$env"

    # Bootloader, partition table and boot_app0 come from the build metadata so
    # the offsets always match what `pio run -t upload` would write.
    parts="$(pio project metadata --json-output -e "$env" | python3 -c '
import json, sys
d = json.load(sys.stdin)[sys.argv[1]]
for image in d["extra"]["flash_images"]:
    print(image["offset"], image["path"])
print(d["extra"].get("application_offset", "0x10000"), d["prog_path"].replace(".elf", ".bin"))
' "$env")"

    mkdir -p "$dir"
    # shellcheck disable=SC2086
    pio pkg exec --package tool-esptoolpy -- esptool.py --chip esp32 merge_bin \
        --flash_mode dio --flash_freq 40m --flash_size 4MB \
        -o "$dir/$image" $parts

    cat > "$dir/manifest.json" <<EOF
{
  "name": "$name",
  "version": "$version",
  "new_install_prompt_erase": true,
  "builds": [
    {
      "chipFamily": "ESP32",
      "parts": [{ "path": "$image", "offset": 0 }]
    }
  ]
}
EOF

    size="$(stat -c %s "$dir/$image" 2>/dev/null || stat -f %z "$dir/$image")"
    echo "firmware $version for $model: $dir/$image ($size bytes), manifest $dir/manifest.json"
done
