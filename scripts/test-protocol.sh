#!/usr/bin/env bash
# Conformance test for the wire protocol: the Swift encoder writes byte
# streams for real rendered screens (plus corrupted, truncated and malformed
# ones); the firmware's C decoder, built here with the host compiler, replays
# them; its framebuffer and counters must equal the Swift VirtualBoard's, and
# the source pictures, byte for byte. Streams with JPEG regions are compared
# with the VirtualBoard (JPEG is lossy, but both decoders must produce the
# same pixels); JFIF files from the Swift encoder are decoded by both; the C
# JPEG decoder is fuzzed from the JPEG DRAWs of the streams under the
# sanitizers (FUZZ_ROUNDS, FUZZ_SEED). The C DEFLATE decoder is tested and
# fuzzed against zlib, from the DEFLATE565 DRAWs of the streams, and timed.
#
# Page slides (SCROLL) are streams a real session wrote; the scroll offset
# is one of the counters.
#
#   scripts/test-protocol.sh            (needs swift, gcc or cc, and zlib's headers)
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
    -o "$work/replay" "$root/firmware/host/replay.c" "$lib/glance_proto.c" "$lib/glance_jpeg.c" "$lib/glance_inflate.c"
"$cc" -std=c99 -Wall -Wextra -Werror -pedantic -O1 -g "${san[@]}" \
    -o "$work/jpegtest" "$root/firmware/host/jpegtest.c" "$lib/glance_jpeg.c"
# The DEFLATE decoder against zlib (the host compresses with it anyway).
"$cc" -std=c99 -Wall -Wextra -Werror -pedantic -O1 -g "${san[@]}" \
    -o "$work/inflatetest" "$root/firmware/host/inflatetest.c" "$lib/glance_inflate.c" -lz
"$work/replay" --selftest
"$work/inflatetest" selftest
# The splash's BOOT press, which a program on the port can fake through DTR.
"$cc" -std=c99 -Wall -Wextra -Werror -pedantic -O1 -g "${san[@]}" -I"$root/firmware/src" \
    -o "$work/bootpress" "$root/firmware/host/bootpress_test.c" "$root/firmware/src/bootpress.c"
"$work/bootpress"

echo "== Swift: build glance-proto and write streams"
cd "$root/app"
# GLANCE_PROTO_BUILD: another SwiftPM build directory (one of your own
# when several people or agents build in the same checkout).
scratch="${GLANCE_PROTO_BUILD:-.build-proto}"
swift build --scratch-path "$scratch" --product glance-proto 2>&1 | grep -Ev '^(\[|Building|Compiling|Write|Emitting|Linking|Planning)' || true
proto="$(swift build --scratch-path "$scratch" --show-bin-path)/glance-proto"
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

echo "== Fuzz the C DEFLATE decoder${san:+ under ASan/UBSan} against zlib ($FUZZ_ROUNDS rounds)"
"$work/inflatetest" fuzz "${FUZZ_SEED:-1}" "$FUZZ_ROUNDS" "$work"/cases/corpus/deflate-* || { fail=1; echo "  FAIL  fuzz"; }

echo "== Speed of the C DEFLATE decoder on this machine (-O2, no sanitizers)"
"$cc" -std=c99 -O2 -o "$work/inflatebench" "$root/firmware/host/inflatetest.c" "$lib/glance_inflate.c" -lz
"$work/inflatebench" bench "$work"/cases/corpus/deflate-full-* | sed 's/^/  /'

# Coverage-guided: whole DRAW payloads, framed with a valid CRC so that the
# mutations reach the DRAW parser and the RLE, RAW, JPEG and DEFLATE decoders.
echo "== libFuzzer: DRAW packets as the board receives them (${FUZZ_SECONDS:=20} s)"
lf_probe='int LLVMFuzzerTestOneInput(const unsigned char *d, unsigned long n) { (void)d; (void)n; return 0; }'
if command -v clang >/dev/null && echo "$lf_probe" | clang -x c -fsanitize=fuzzer,address,undefined -o "$work/lf" - 2>/dev/null; then
    clang -std=c99 -Wall -Wextra -O1 -g -fsanitize=fuzzer,address,undefined -fno-sanitize-recover=undefined -I"$lib" \
        -o "$work/fuzz_draw" "$root/firmware/host/fuzz_draw.c" "$lib/glance_proto.c" "$lib/glance_jpeg.c" "$lib/glance_inflate.c"
    mkdir -p "$work/draw-seeds" "$work/draw-corpus"
    # Each corpus file is "W H\n" + data: make it a DRAW payload at 0,0
    # (seed-* are JPEG, encoding 2; deflate-* are DEFLATE565, encoding 3).
    python3 -I -c '
import os, sys
out = sys.argv[1]
for i, path in enumerate(sys.argv[2:]):
    b = open(path, "rb").read(); nl = b.index(b"\n"); w, h = map(int, b[:nl].split())
    enc = 3 if os.path.basename(path).startswith("deflate") else 2
    open(os.path.join(out, "s%d" % i), "wb").write(bytes(4) + w.to_bytes(2, "little") + h.to_bytes(2, "little") + bytes([enc]) + b[nl + 1:])
' "$work/draw-seeds" "$work"/cases/corpus/seed-* "$work"/cases/corpus/deflate-*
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
