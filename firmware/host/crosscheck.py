#!/usr/bin/env python3
"""Cross-checks a Glance crypto implementation against independent ones.

    crosscheck.py [--rounds N] [--seed S] -- COMMAND...

COMMAND reads lines on stdin and prints one hex line per request (see
`nettest crypto` in firmware/host/nettest.c; `glance-proto crypto` speaks the
same). Random inputs of random lengths are compared with:

  - SHA-256, HMAC-SHA256: Python's hashlib and hmac;
  - HKDF-SHA256: RFC 5869 written out here on top of hmac;
  - ChaCha20, Poly1305, ChaCha20-Poly1305: OpenSSL's libcrypto through ctypes
    (EVP_CIPHER "ChaCha20" and "ChaCha20-Poly1305", EVP_MAC "POLY1305").

Exits 1 on the first difference.
"""
import argparse
import ctypes
import ctypes.util
import hashlib
import hmac
import os
import random
import subprocess
import sys


def load_libcrypto():
    for name in (ctypes.util.find_library("crypto"), "libcrypto.so.3", "libcrypto.dylib"):
        if not name:
            continue
        try:
            return ctypes.CDLL(name)
        except OSError:
            pass
    sys.exit("crosscheck: OpenSSL's libcrypto not found")


lc = load_libcrypto()
vp, cp, ci = ctypes.c_void_p, ctypes.c_char_p, ctypes.c_int
lc.EVP_CIPHER_fetch.restype = vp
lc.EVP_CIPHER_fetch.argtypes = [vp, cp, cp]
lc.EVP_CIPHER_CTX_new.restype = vp
lc.EVP_CIPHER_CTX_free.argtypes = [vp]
lc.EVP_EncryptInit_ex2.argtypes = [vp, vp, cp, cp, vp]
lc.EVP_EncryptUpdate.argtypes = [vp, vp, ctypes.POINTER(ci), cp, ci]
lc.EVP_EncryptFinal_ex.argtypes = [vp, vp, ctypes.POINTER(ci)]
lc.EVP_CIPHER_CTX_ctrl.argtypes = [vp, ci, ci, vp]
lc.EVP_MAC_fetch.restype = vp
lc.EVP_MAC_fetch.argtypes = [vp, cp, cp]
lc.EVP_MAC_CTX_new.restype = vp
lc.EVP_MAC_CTX_new.argtypes = [vp]
lc.EVP_MAC_CTX_free.argtypes = [vp]
lc.EVP_MAC_init.argtypes = [vp, cp, ctypes.c_size_t, vp]
lc.EVP_MAC_update.argtypes = [vp, cp, ctypes.c_size_t]
lc.EVP_MAC_final.argtypes = [vp, vp, ctypes.POINTER(ctypes.c_size_t), ctypes.c_size_t]

CHACHA = lc.EVP_CIPHER_fetch(None, b"ChaCha20", None)
CHACHAPOLY = lc.EVP_CIPHER_fetch(None, b"ChaCha20-Poly1305", None)
POLY = lc.EVP_MAC_fetch(None, b"POLY1305", None)
if not (CHACHA and CHACHAPOLY and POLY):
    sys.exit("crosscheck: this OpenSSL lacks ChaCha20, ChaCha20-Poly1305 or Poly1305")


def ossl_encrypt(cipher, key, iv, data, aad=None):
    ctx = lc.EVP_CIPHER_CTX_new()
    try:
        assert lc.EVP_EncryptInit_ex2(ctx, cipher, key, iv, None) == 1
        outl = ci(0)
        if aad:
            assert lc.EVP_EncryptUpdate(ctx, None, ctypes.byref(outl), aad, len(aad)) == 1
        out = ctypes.create_string_buffer(len(data) + 16)
        assert lc.EVP_EncryptUpdate(ctx, out, ctypes.byref(outl), data, len(data)) == 1
        n = outl.value
        fin = ctypes.create_string_buffer(16)
        assert lc.EVP_EncryptFinal_ex(ctx, fin, ctypes.byref(outl)) == 1
        result = out.raw[:n]
        if cipher == CHACHAPOLY:
            tag = ctypes.create_string_buffer(16)
            assert lc.EVP_CIPHER_CTX_ctrl(ctx, 0x10, 16, tag) == 1  # EVP_CTRL_AEAD_GET_TAG
            result += tag.raw
        return result
    finally:
        lc.EVP_CIPHER_CTX_free(ctx)


def ossl_chacha(key, nonce, counter, data):
    return ossl_encrypt(CHACHA, key, counter.to_bytes(4, "little") + nonce, data)


def ossl_poly(key, data):
    ctx = lc.EVP_MAC_CTX_new(POLY)
    try:
        assert lc.EVP_MAC_init(ctx, key, 32, None) == 1
        assert lc.EVP_MAC_update(ctx, data, len(data)) == 1
        out = ctypes.create_string_buffer(16)
        outl = ctypes.c_size_t(0)
        assert lc.EVP_MAC_final(ctx, out, ctypes.byref(outl), 16) == 1
        return out.raw[: outl.value]
    finally:
        lc.EVP_MAC_CTX_free(ctx)


def hkdf(salt, ikm, info, length):
    prk = hmac.new(salt or bytes(32), ikm, hashlib.sha256).digest()
    out, t, i = b"", b"", 1
    while len(out) < length:
        t = hmac.new(prk, t + info + bytes([i]), hashlib.sha256).digest()
        out += t
        i += 1
    return out[:length]


def h(b):
    return b.hex() if b else "-"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--rounds", type=int, default=300)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("command", nargs=argparse.REMAINDER)
    a = ap.parse_args()
    cmd = a.command[1:] if a.command and a.command[0] == "--" else a.command
    if not cmd:
        ap.error("give the oracle command after --")
    rng = random.Random(a.seed)

    def rb(n):
        return bytes(rng.getrandbits(8) for _ in range(n))

    def rlen():
        # Mostly around block edges, sometimes long.
        return rng.choice([0, 1, 15, 16, 17, 63, 64, 65, 127, 128, 129, rng.randrange(0, 300), rng.randrange(0, 5000)])

    proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    counts = {}

    def ask(line, want, what):
        proc.stdin.write(line + "\n")
        proc.stdin.flush()
        got = proc.stdout.readline().strip()
        counts[what] = counts.get(what, 0) + 1
        if got != want.hex():
            print(f"crosscheck: {what} differs\n  input  {line[:200]}\n  got    {got[:200]}\n  want   {want.hex()[:200]}")
            sys.exit(1)

    for _ in range(a.rounds):
        m = rb(rlen())
        ask(f"sha256 {h(m)}", hashlib.sha256(m).digest(), "SHA-256 vs hashlib")
        k = rb(rng.choice([0, 1, 16, 32, 63, 64, 65, 100, 200]))
        ask(f"hmac {h(k)} {h(m)}", hmac.new(k, m, hashlib.sha256).digest(), "HMAC-SHA256 vs hmac")
        salt, ikm, info = rb(rng.choice([0, 13, 32, 80])), rb(rng.choice([1, 22, 32, 80])), rb(rng.choice([0, 10, 20, 80]))
        n = rng.choice([1, 32, 42, 64, 96, 200])
        ask(f"hkdf {h(salt)} {h(ikm)} {h(info)} {n}", hkdf(salt, ikm, info, n), "HKDF vs RFC 5869 over hmac")
        key, nonce = rb(32), rb(12)
        ctr = rng.choice([0, 1, 2, rng.randrange(0, 1000)])
        if m:
            ask(f"chacha {h(key)} {h(nonce)} {ctr} {h(m)}", ossl_chacha(key, nonce, ctr, m), "ChaCha20 vs OpenSSL")
        ask(f"poly {h(key)} {h(m)}", ossl_poly(key, m), "Poly1305 vs OpenSSL")
        aad = rb(rng.choice([0, 2, 12, 16, 17, 40]))
        ask(f"seal {h(key)} {h(nonce)} {h(aad)} {h(m)}", ossl_encrypt(CHACHAPOLY, key, nonce, m, aad),
            "ChaCha20-Poly1305 vs OpenSSL")
    proc.stdin.close()
    proc.wait()
    for what, n in counts.items():
        print(f"  ok    {what}: {n} random cases")
    return 0


if __name__ == "__main__":
    sys.exit(main())
