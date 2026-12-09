#!/usr/bin/env python3
"""Cross-checks how Glance calls its crypto libraries against independent
implementations.

    crosscheck.py [--rounds N] [--seed S] -- COMMAND...

COMMAND reads lines on stdin and prints one hex line per request (see
`nettest crypto` in firmware/host/nettest.c, which calls Mbed TLS;
`glance-proto crypto` speaks the same through the host's crypto layer).
Random inputs of random lengths are compared with:

  - HMAC-SHA256: Python's hmac and hashlib;
  - HKDF-SHA256: RFC 5869 written out here on top of hmac;
  - ChaCha20-Poly1305 sealing and opening: OpenSSL's libcrypto through
    ctypes (EVP_CIPHER "ChaCha20-Poly1305"); damaged ciphertexts, tags and
    associated data must be refused.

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

CHACHAPOLY = lc.EVP_CIPHER_fetch(None, b"ChaCha20-Poly1305", None)
if not CHACHAPOLY:
    sys.exit("crosscheck: this OpenSSL lacks ChaCha20-Poly1305")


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

    def ask_text(line, want, what):
        proc.stdin.write(line + "\n")
        proc.stdin.flush()
        got = proc.stdout.readline().strip()
        counts[what] = counts.get(what, 0) + 1
        if got != want:
            print(f"crosscheck: {what} differs\n  input  {line[:200]}\n  got    {got[:200]}\n  want   {want[:200]}")
            sys.exit(1)

    for _ in range(a.rounds):
        m = rb(rlen())
        k = rb(rng.choice([0, 1, 16, 32, 63, 64, 65, 100, 200]))
        ask(f"hmac {h(k)} {h(m)}", hmac.new(k, m, hashlib.sha256).digest(), "HMAC-SHA256 vs Python hmac")
        salt, ikm, info = rb(rng.choice([0, 13, 32, 80])), rb(rng.choice([1, 22, 32, 80])), rb(rng.choice([0, 10, 20, 80]))
        n = rng.choice([1, 32, 42, 64, 96, 200])
        ask(f"hkdf {h(salt)} {h(ikm)} {h(info)} {n}", hkdf(salt, ikm, info, n), "HKDF vs RFC 5869 over Python hmac")
        key, nonce = rb(32), rb(12)
        aad = rb(rng.choice([0, 2, 12, 16, 17, 40]))
        sealed = ossl_encrypt(CHACHAPOLY, key, nonce, m, aad)
        ask(f"seal {h(key)} {h(nonce)} {h(aad)} {h(m)}", sealed, "ChaCha20-Poly1305 seal vs OpenSSL")
        ct, tag = sealed[:-16], sealed[-16:]
        ask_text(f"open {h(key)} {h(nonce)} {h(aad)} {h(ct)} {h(tag)}", m.hex(), "ChaCha20-Poly1305 open of OpenSSL's")
        # One damaged part (ciphertext bit, tag bit, associated data, nonce): refused.
        part = rng.choice(["ct", "tag", "aad", "nonce"] if ct else ["tag", "aad", "nonce"])
        if part == "aad" and not aad:
            aad2 = b"\x00"
        else:
            aad2 = aad
        ct2, tag2, nonce2 = bytearray(ct), bytearray(tag), bytearray(nonce)
        if part == "ct":
            ct2[rng.randrange(len(ct2))] ^= 1 << rng.randrange(8)
        elif part == "tag":
            tag2[rng.randrange(16)] ^= 1 << rng.randrange(8)
        elif part == "aad" and aad:
            aad2 = bytearray(aad)
            aad2[rng.randrange(len(aad2))] ^= 1 << rng.randrange(8)
            aad2 = bytes(aad2)
        elif part == "nonce":
            nonce2[rng.randrange(12)] ^= 1 << rng.randrange(8)
        ask_text(f"open {h(key)} {h(bytes(nonce2))} {h(aad2)} {h(bytes(ct2))} {h(bytes(tag2))}", "refused",
                 "ChaCha20-Poly1305 refuses damage")
    proc.stdin.close()
    proc.wait()
    for what, n in counts.items():
        print(f"  ok    {what}: {n} cases")
    return 0


if __name__ == "__main__":
    sys.exit(main())
