#!/usr/bin/env bash
# Conformance test for the wire protocol: the Swift encoder writes byte
# streams for real rendered screens (plus corrupted, truncated and malformed
# ones); the firmware's C decoder, built here with the host compiler, replays
# them; its framebuffer and counters must equal the Swift VirtualBoard's, and
# the source pictures, byte for byte.
#
#   scripts/test-protocol.sh            (needs swift and gcc or cc)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
[ -f "$HOME/.local/share/swiftly/env.sh" ] && source "$HOME/.local/share/swiftly/env.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cc="${CC:-$(command -v gcc || command -v cc)}"

echo "== C decoder: build and self-test"
san=()
if echo 'int main(void){return 0;}' | "$cc" -x c -fsanitize=address,undefined -o "$work/san" - 2>/dev/null; then
    san=(-fsanitize=address,undefined -fno-omit-frame-pointer)
fi
"$cc" -std=c99 -Wall -Wextra -Werror -pedantic -O1 -g "${san[@]}" \
    -o "$work/replay" "$root/firmware/host/replay.c" "$root/firmware/lib/glance_proto/src/glance_proto.c"
"$work/replay" --selftest

echo "== Swift: build glance-proto and write streams"
cd "$root/app"
swift build --scratch-path .build-proto --product glance-proto 2>&1 | grep -Ev '^(\[|Building|Compiling|Write|Emitting|Linking|Planning)' || true
proto="$(swift build --scratch-path .build-proto --show-bin-path)/glance-proto"
"$proto" conformance --out "$work/cases" > "$work/swift.log"

echo "== Replay every stream through the C decoder"
fail=0
count=0
while read -r name; do
    [ -n "$name" ] || continue
    count=$((count + 1))
    c_stats="$("$work/replay" "$work/cases/$name.stream" "$work/$name.c.fb")"
    problems=()
    cmp -s "$work/$name.c.fb" "$work/cases/$name.virtual.fb" || problems+=("framebuffer differs from VirtualBoard")
    [ "$c_stats" = "$(cat "$work/cases/$name.virtual.stats")" ] || problems+=("counters differ: C [$c_stats] Swift [$(cat "$work/cases/$name.virtual.stats")]")
    if [ -f "$work/cases/$name.expected.fb" ]; then
        cmp -s "$work/$name.c.fb" "$work/cases/$name.expected.fb" || problems+=("framebuffer differs from the source picture")
    fi
    if [ ${#problems[@]} -eq 0 ]; then
        printf '  ok    %-26s %s\n' "$name" "$c_stats"
    else
        fail=1
        printf '  FAIL  %-26s %s\n' "$name" "${problems[*]}"
    fi
done < "$work/cases/cases.txt"

if [ "$fail" -ne 0 ]; then
    echo "protocol conformance FAILED"
    exit 1
fi
echo "protocol conformance ok ($count streams)"
