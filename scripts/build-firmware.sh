#!/usr/bin/env bash
# Builds the firmware with PlatformIO and refreshes the web flasher in
# docs/flash/ (served by GitHub Pages at https://unxsist.github.io/glance/flash/):
# a single merged image to write at offset 0, and the ESP Web Tools manifest.
#
#   scripts/build-firmware.sh          (needs `pio`: uv tool install platformio)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
fw="$root/firmware"
out="$root/docs/flash"
env="esp32-2432s024"
image="glance-$env.bin"

command -v pio >/dev/null || { echo "pio not found; install it with: uv tool install platformio" >&2; exit 1; }

cd "$fw"
pio run -e "$env"

version="$(sed -nE 's/.*-DGLANCE_FW_(MAJOR|MINOR|PATCH)=([0-9]+).*/\2/p' platformio.ini | paste -sd.)"
[ -n "$version" ] || { echo "cannot read the firmware version from platformio.ini" >&2; exit 1; }

# Bootloader, partition table and boot_app0 come from the build metadata so
# the offsets always match what `pio run -t upload` would write.
parts="$(pio project metadata --json-output -e "$env" | python3 -c '
import json, sys
d = json.load(sys.stdin)[sys.argv[1]]
for image in d["extra"]["flash_images"]:
    print(image["offset"], image["path"])
print(d["extra"].get("application_offset", "0x10000"), d["prog_path"].replace(".elf", ".bin"))
' "$env")"

mkdir -p "$out"
# shellcheck disable=SC2086
pio pkg exec --package tool-esptoolpy -- esptool.py --chip esp32 merge_bin \
    --flash_mode dio --flash_freq 40m --flash_size 4MB \
    -o "$out/$image" $parts

cat > "$out/manifest.json" <<EOF
{
  "name": "Glance",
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

size="$(stat -c %s "$out/$image" 2>/dev/null || stat -f %z "$out/$image")"
echo "firmware $version: $out/$image ($size bytes), manifest $out/manifest.json"
