#!/usr/bin/env bash
# Tests for Wi-Fi (docs/wireless.md) that need no board and no network:
#
#   1. the firmware's wireless C (lib/glance_net), built with the host
#      compiler under ASan/UBSan and linked with the system's Mbed TLS (the
#      library that does its crypto on the board): RFC test vectors, the
#      wire transcript byte for byte, handshake and record attacks, fuzzing
#      (FUZZ_ROUNDS, FUZZ_SEED);
#   2. the crypto calls of both sides (that C, and the Swift host's crypto
#      layer in GlanceProtocol) against Python's hmac/hashlib and OpenSSL's
#      libcrypto, on random inputs (CROSS_ROUNDS);
#   3. end to end on loopback: firmware/host/netboard (the firmware's own
#      wireless and packet code with POSIX sockets for the ESP32's) is paired
#      by a real glanced over a pseudo-terminal "USB cable", moves to Wi-Fi
#      when the cable is pulled, gets frames and sends taps, survives a host
#      restart, is noticed when it stalls (without holding up a second
#      board), returns to USB and back, and forgets its network.
#
# Everything stays on 127.0.0.0/8: discovery goes to 127.255.255.255.
#
#   scripts/test-wireless.sh            (needs swift, gcc or cc, python3, and
#                                        the Mbed TLS headers: libmbedtls-dev,
#                                        or mbedtls/mbedtls3 on Arch)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
[ -f "$HOME/.local/share/swiftly/env.sh" ] && source "$HOME/.local/share/swiftly/env.sh"
work="$(mktemp -d)"
pids=()
cleanup() {
    for p in "${pids[@]}"; do kill -CONT "$p" 2>/dev/null || true; kill "$p" 2>/dev/null || true; done
    wait 2>/dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT
cc="${CC:-$(command -v gcc || command -v cc)}"
fail=0
ok() { printf '  ok    %s\n' "$1"; }
bad() { printf '  FAIL  %s\n' "$1"; fail=1; }

echo "== C: build under sanitizers"
san=()
if echo 'int main(void){return 0;}' | "$cc" -x c -fsanitize=address,undefined -o "$work/san" - 2>/dev/null; then
    san=(-fsanitize=address,undefined -fno-omit-frame-pointer)
fi
# The system's Mbed TLS (2.28 or 3.x; the board has 2.28). Arch keeps 3.x
# apart in /usr/lib/mbedtls3; MBEDTLS_PKG_CONFIG_PATH points elsewhere.
mbedtls_flags() {
    local d
    for d in "${MBEDTLS_PKG_CONFIG_PATH:-}" /usr/lib/mbedtls3/pkgconfig ""; do
        if command -v pkg-config >/dev/null && PKG_CONFIG_PATH="$d" pkg-config --exists mbedcrypto 2>/dev/null; then
            PKG_CONFIG_PATH="$d" pkg-config --cflags --libs mbedcrypto
            return
        fi
    done
    echo "-lmbedcrypto"
}
read -r -a mbed <<< "$(mbedtls_flags)"
if ! echo '#include <mbedtls/chachapoly.h>
#include <mbedtls/hkdf.h>
int main(void){mbedtls_chachapoly_context c; mbedtls_chachapoly_init(&c); return 0;}' |
    "$cc" -x c -o "$work/mbedtls-probe" - "${mbed[@]}" 2>/dev/null; then
    echo "Mbed TLS not found (${mbed[*]}): install libmbedtls-dev (Debian, Ubuntu) or mbedtls (Arch)" >&2
    exit 1
fi
net="$root/firmware/lib/glance_net/src"
proto="$root/firmware/lib/glance_proto/src"
"$cc" -std=c99 -Wall -Wextra -Werror -pedantic -O1 -g "${san[@]}" -o "$work/nettest" \
    "$root/firmware/host/nettest.c" "$net"/*.c "${mbed[@]}"
"$cc" -std=c99 -Wall -Wextra -Werror -O1 -g "${san[@]}" -o "$work/netboard" \
    "$root/firmware/host/netboard.c" "$net"/*.c "$proto"/*.c "${mbed[@]}"

echo "== C: vectors, wire transcript, handshake and records"
"$work/nettest" selftest > "$work/selftest.log" || { cat "$work/selftest.log"; bad "nettest selftest"; }
grep -c '^  ok' "$work/selftest.log" | xargs printf '  ok    %s checks\n'

echo "== C: fuzz (${FUZZ_ROUNDS:=20000} rounds)"
"$work/nettest" fuzz "${FUZZ_SEED:-1}" "$FUZZ_ROUNDS" || bad "fuzz"

echo "== C: libFuzzer on the board's state machine (${FUZZ_SECONDS:=20} s)"
lf_probe='int LLVMFuzzerTestOneInput(const unsigned char *d, unsigned long n) { (void)d; (void)n; return 0; }'
if command -v clang >/dev/null && echo "$lf_probe" | clang -x c -fsanitize=fuzzer,address,undefined -o "$work/lf" - 2>/dev/null; then
    clang -std=c99 -Wall -Wextra -O1 -g -fsanitize=fuzzer,address,undefined -fno-sanitize-recover=undefined -I"$net" \
        -o "$work/fuzz_net" "$root/firmware/host/fuzz_net.c" "$net"/*.c "${mbed[@]}"
    mkdir -p "$work/net-corpus"
    if "$work/fuzz_net" -max_total_time="$FUZZ_SECONDS" -max_len=20000 -seed="${FUZZ_SEED:-1}" -artifact_prefix="$work/" \
        "$work/net-corpus" > "$work/fuzz_net.log" 2>&1; then
        printf '  ok    %s\n' "$(grep -o 'Done [0-9]* runs' "$work/fuzz_net.log")"
    else
        tail -40 "$work/fuzz_net.log"; bad "libFuzzer gn_net"
    fi
else
    echo "  (clang with libFuzzer not available; skipped)"
fi

echo "== Swift: build"
cd "$root/app"
swift build --scratch-path .build-proto --product glance-proto 2>&1 | grep -E 'error|warning: unre' || true
swift build --scratch-path .build-proto --product glanced 2>&1 | grep -E 'error' || true
swift build --scratch-path .build-proto --product glancectl 2>&1 | grep -E 'error' || true
bin="$(swift build --scratch-path .build-proto --show-bin-path)"

echo "== Crypto calls against Python and OpenSSL (${CROSS_ROUNDS:=300} rounds each)"
python3 -I "$root/firmware/host/crosscheck.py" --rounds "$CROSS_ROUNDS" -- "$work/nettest" crypto && ok "C (firmware, Mbed TLS)" || bad "C crosscheck"
python3 -I "$root/firmware/host/crosscheck.py" --rounds "$CROSS_ROUNDS" -- "$bin/glance-proto" crypto && ok "Swift (host, $("$bin/glance-proto" crypto-backend))" || bad "Swift crosscheck"

echo "== End to end: netboard and glanced on loopback"
free_port() { python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'; }
wport="$(free_port)"
cport="$(free_port)"
cfg="$work/e2e"
mkdir -p "$cfg"
printf '{"wireless": {"port": %s, "deadAfter": 3}}\n' "$wport" > "$cfg/config.json"
export GLANCE_CONTROL_CONFIG="$cfg/control.json"
ctl() { "$bin/glancectl" "$@"; }

start_board() { # name uid address
    "$work/netboard" --uid "$2" --state "$cfg/$1.state" --pty "$cfg/$1.tty" --discover 127.255.255.255 \
        --address "$3" --tap 160,120@1 --stats 0 --fb "$cfg/$1.fb" > "$cfg/$1.out" 2> "$cfg/$1.log" &
    pids+=($!)
    eval "pid_$1=$!"
}
start_host() {
    "$bin/glanced" run --board "$cfg/a.tty" --board "$cfg/b.tty" --cockpit sample --animate --port "$cport" \
        --no-studio --verbose --config "$cfg/config.json" --control-config "$cfg/control.json" >> "$cfg/glanced.log" 2>&1 &
    pids+=($!)
    host_pid=$!
}
wait_for() { # seconds description command...
    local t="$1" what="$2"
    shift 2
    for _ in $(seq $((t * 10))); do
        if "$@" >/dev/null 2>&1; then ok "$what"; return 0; fi
        sleep 0.1
    done
    bad "$what"
}
# (Output captured first: grep -q closing a pipe early trips pipefail.)
on_wifi() { local o; o="$(ctl wifi)"; grep -q "\[$1\]: link wifi, ONLINE" <<< "$o"; }
on_usb() { local o; o="$(ctl wifi)"; grep -q "\[$1\]: link usb" <<< "$o"; }
live() { local o; o="$(ctl boards)"; grep -q "^$1.*connected" <<< "$o"; }
not_live() { ! live "$1"; }
both_live() { live 02c0ffee00a1 && live 02c0ffee00b2; }
start_board a 02c0ffee00a1 127.0.0.21
start_board b 02c0ffee00b2 127.0.0.22
sleep 0.3
start_host
wait_for 20 "both boards live over USB" both_live

for b in a b; do
    uid=$([ $b = a ] && echo 02c0ffee00a1 || echo 02c0ffee00b2)
    if printf 'example-pass\n' | ctl wifi setup --board "$uid" --ssid ExampleNet --hint 127.0.0.1 --password-stdin > "$cfg/setup-$b.txt"; then
        ok "board $b paired over USB"
    else
        bad "board $b paired over USB"
    fi
done
status="$(ctl wifi)"
grep -q "password" <<< "$status" && bad "a status call shows a password" || ok "no status shows the password"
mode="$(stat -c %a "$cfg/wireless-keys.json" 2>/dev/null || stat -f %Lp "$cfg/wireless-keys.json")"
[ "$mode" = 600 ] && ok "pairing keys file is private (0600)" || bad "pairing keys file mode $mode"
grep -rq "example-pass" "$cfg"/*.log "$cfg"/*.out "$cfg"/glanced.log 2>/dev/null && bad "the password is in a log" || ok "the password is in no log"

kill -USR2 "$pid_a" "$pid_b"   # pull both cables
wait_for 20 "board a moves to Wi-Fi" on_wifi 02c0ffee00a1
wait_for 20 "board b moves to Wi-Fi" on_wifi 02c0ffee00b2
wait_for 10 "taps come back over Wi-Fi" grep -q "touch 02c0ffee00a1 down at 160,120" "$cfg/glanced.log"
[ "$(ctl boards | grep -c '^02c0ffee00a1' || true)" = 1 ] && ok "board a appears once" || bad "board a appears once"

echo "-- host restarted mid-stream"
kill "$host_pid"
wait "$host_pid" 2>/dev/null || true
start_host
wait_for 30 "board a back on Wi-Fi after the host restart" on_wifi 02c0ffee00a1
wait_for 30 "board b back on Wi-Fi after the host restart" on_wifi 02c0ffee00b2

echo "-- board a stalls (SIGSTOP: sockets open, nothing read or sent)"
kill -STOP "$pid_a"
wait_for 15 "the host notices the stall" not_live 02c0ffee00a1
before="$(grep -c 'touch 02c0ffee00b2 down' "$cfg/glanced.log")"
sleep 2
after="$(grep -c 'touch 02c0ffee00b2 down' "$cfg/glanced.log")"
[ "$after" -gt "$before" ] && ok "board b keeps working meanwhile" || bad "board b keeps working meanwhile"
on_wifi 02c0ffee00b2 && ok "board b still live" || bad "board b still live"
kill -CONT "$pid_a"
wait_for 30 "board a reconnects after the stall" on_wifi 02c0ffee00a1

echo "-- back to USB and off again"
kill -USR2 "$pid_a"   # plug in
wait_for 20 "board a back on USB" on_usb 02c0ffee00a1
kill -USR2 "$pid_a"   # pull
wait_for 20 "board a on Wi-Fi again" on_wifi 02c0ffee00a1

echo "-- forget over Wi-Fi"
ctl wifi forget --board 02c0ffee00b2 > /dev/null && ok "forget answered" || bad "forget answered"
wait_for 10 "board b's flash is empty" test ! -e "$cfg/b.state"
status="$(ctl wifi)"
grep -q "02c0ffee00b2.*not paired here" <<< "$status" && ok "this host dropped b's key" || bad "this host dropped b's key"

kill "$pid_a" "$pid_b"
wait "$pid_a" "$pid_b" 2>/dev/null || true
for b in a b; do
    stats="$(cat "$cfg/$b.out")"
    case "$stats" in *"bad_draws=0"*) ok "board $b: $stats" ;; *) bad "board $b: $stats" ;; esac
done
if grep -q "ERROR: AddressSanitizer\|runtime error:" "$cfg"/a.log "$cfg"/b.log; then bad "sanitizers in netboard"; else ok "netboard clean under sanitizers"; fi

if [ "$fail" -ne 0 ]; then
    echo "--- glanced log (tail)"; tail -40 "$cfg/glanced.log"
    echo "--- board a (tail)"; tail -20 "$cfg/a.log"
    echo "wireless tests FAILED"
    exit 1
fi
echo "wireless tests ok"
