#!/usr/bin/env bash
# Conformance test for the wire protocol: the Swift encoder writes byte
# streams for real rendered screens (plus corrupted, truncated and malformed
# ones); the firmware's C decoder, built here with the host compiler, replays
# them; its framebuffer and counters must equal the Swift VirtualBoard's, and
# the source pictures, byte for byte. Streams with JPEG regions are compared
# with the VirtualBoard (JPEG is lossy, but both decoders must produce the
# same pixels); JFIF files from the Swift encoder are decoded by both; the C
# JPEG decoder is fuzzed from the JPEG DRAWs of the streams under the
# sanitizers (FUZZ_ROUNDS, FUZZ_SEED).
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
lib="$root/firmware/lib/glance_proto/src"
"$cc" -std=c99 -Wall -Wextra -Werror -pedantic -O1 -g "${san[@]}" \
    -o "$work/replay" "$root/firmware/host/replay.c" "$lib/glance_proto.c" "$lib/glance_jpeg.c"
"$cc" -std=c99 -Wall -Wextra -Werror -pedantic -O1 -g "${san[@]}" \
    -o "$work/jpegtest" "$root/firmware/host/jpegtest.c" "$lib/glance_jpeg.c"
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

echo "== JFIF files from the Swift encoder: C decoder vs Swift decoder"
jcount=0
while read -r name; do
    [ -n "$name" ] || continue
    jcount=$((jcount + 1))
    if "$work/jpegtest" jfif "$work/cases/$name.jpg" "$work/$name.c.fb" >/dev/null && cmp -s "$work/$name.c.fb" "$work/cases/$name.swift.fb"; then
        printf '  ok    %s\n' "$name"
    else
        fail=1
        printf '  FAIL  %s\n' "$name"
    fi
done < "$work/cases/jfif.txt"

echo "== Fuzz the C JPEG decoder${san:+ under ASan/UBSan} (${FUZZ_ROUNDS:=200000} rounds)"
if [ ${#san[@]} -eq 0 ]; then echo "  (sanitizers not available with $cc; fuzzing without them)"; fi
"$work/jpegtest" fuzz "${FUZZ_SEED:-1}" "$FUZZ_ROUNDS" "$work"/cases/corpus/seed-* || { fail=1; echo "  FAIL  fuzz"; }

# Coverage-guided: whole DRAW payloads, framed with a valid CRC so that the
# mutations reach the DRAW parser and the RLE, RAW and JPEG decoders.
echo "== libFuzzer: DRAW packets as the board receives them (${FUZZ_SECONDS:=20} s)"
lf_probe='int LLVMFuzzerTestOneInput(const unsigned char *d, unsigned long n) { (void)d; (void)n; return 0; }'
if command -v clang >/dev/null && echo "$lf_probe" | clang -x c -fsanitize=fuzzer,address,undefined -o "$work/lf" - 2>/dev/null; then
    clang -std=c99 -Wall -Wextra -O1 -g -fsanitize=fuzzer,address,undefined -fno-sanitize-recover=undefined -I"$lib" \
        -o "$work/fuzz_draw" "$root/firmware/host/fuzz_draw.c" "$lib/glance_proto.c" "$lib/glance_jpeg.c"
    mkdir -p "$work/draw-seeds" "$work/draw-corpus"
    # Each JPEG corpus file is "W H\n" + data: make it a DRAW payload at 0,0.
    python3 -I -c '
import os, sys
out = sys.argv[1]
for i, path in enumerate(sys.argv[2:]):
    b = open(path, "rb").read(); nl = b.index(b"\n"); w, h = map(int, b[:nl].split())
    open(os.path.join(out, "s%d" % i), "wb").write(bytes(4) + w.to_bytes(2, "little") + h.to_bytes(2, "little") + bytes([2]) + b[nl + 1:])
' "$work/draw-seeds" "$work"/cases/corpus/seed-*
    if "$work/fuzz_draw" -max_total_time="$FUZZ_SECONDS" -max_len=4096 -seed="${FUZZ_SEED:-1}" -artifact_prefix="$work/" \
        "$work/draw-corpus" "$work/draw-seeds" > "$work/fuzz_draw.log" 2>&1; then
        printf '  ok    %s\n' "$(grep -o 'Done [0-9]* runs' "$work/fuzz_draw.log")"
    else
        fail=1; tail -40 "$work/fuzz_draw.log"; echo "  FAIL  libFuzzer DRAW"
    fi
else
    echo "  (clang with libFuzzer not available; skipped)"
fi

if [ "$fail" -ne 0 ]; then
    echo "protocol conformance FAILED"
    exit 1
fi
echo "protocol conformance ok ($count streams, $jcount JFIF files, fuzzing clean)"
