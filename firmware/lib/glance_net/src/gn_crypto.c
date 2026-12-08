/* See gn_crypto.h. Checked against the RFC test vectors and OpenSSL by
 * firmware/host/nettest.c and firmware/host/crosscheck.py. */
#include "gn_crypto.h"

#include <string.h>

/* ---- byte order ----------------------------------------------------------- */

static uint32_t ld32le(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}
static void st32le(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)v;
    p[1] = (uint8_t)(v >> 8);
    p[2] = (uint8_t)(v >> 16);
    p[3] = (uint8_t)(v >> 24);
}
static uint32_t ld32be(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}
static void st32be(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v >> 24);
    p[1] = (uint8_t)(v >> 16);
    p[2] = (uint8_t)(v >> 8);
    p[3] = (uint8_t)v;
}
static uint32_t rotr(uint32_t x, int n) { return (x >> n) | (x << (32 - n)); }
static uint32_t rotl(uint32_t x, int n) { return (x << n) | (x >> (32 - n)); }

/* ---- SHA-256 (FIPS 180-4) ------------------------------------------------- */

static const uint32_t K256[64] = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
};

static void sha256_block(uint32_t h[8], const uint8_t *p) {
    uint32_t w[64];
    for (int i = 0; i < 16; i++) w[i] = ld32be(p + 4 * i);
    for (int i = 16; i < 64; i++) {
        uint32_t s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
        uint32_t s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
        w[i] = w[i - 16] + s0 + w[i - 7] + s1;
    }
    uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], k = h[7];
    for (int i = 0; i < 64; i++) {
        uint32_t s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
        uint32_t ch = (e & f) ^ (~e & g);
        uint32_t t1 = k + s1 + ch + K256[i] + w[i];
        uint32_t s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
        uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
        uint32_t t2 = s0 + maj;
        k = g;
        g = f;
        f = e;
        e = d + t1;
        d = c;
        c = b;
        b = a;
        a = t1 + t2;
    }
    h[0] += a;
    h[1] += b;
    h[2] += c;
    h[3] += d;
    h[4] += e;
    h[5] += f;
    h[6] += g;
    h[7] += k;
}

void gn_sha256_init(gn_sha256_t *s) {
    static const uint32_t iv[8] = {0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
                                   0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19};
    memcpy(s->h, iv, sizeof iv);
    s->total = 0;
    s->fill = 0;
}

void gn_sha256_update(gn_sha256_t *s, const uint8_t *data, size_t len) {
    s->total += len;
    while (len > 0) {
        if (s->fill == 0 && len >= 64) {
            sha256_block(s->h, data);
            data += 64;
            len -= 64;
            continue;
        }
        size_t n = 64 - s->fill < len ? 64 - s->fill : len;
        memcpy(s->block + s->fill, data, n);
        s->fill += n;
        data += n;
        len -= n;
        if (s->fill == 64) {
            sha256_block(s->h, s->block);
            s->fill = 0;
        }
    }
}

void gn_sha256_final(gn_sha256_t *s, uint8_t out[32]) {
    uint64_t bits = s->total * 8;
    uint8_t pad = 0x80;
    gn_sha256_update(s, &pad, 1);
    uint8_t zero = 0;
    while (s->fill != 56) gn_sha256_update(s, &zero, 1);
    uint8_t len[8];
    for (int i = 0; i < 8; i++) len[i] = (uint8_t)(bits >> (56 - 8 * i));
    gn_sha256_update(s, len, 8);
    for (int i = 0; i < 8; i++) st32be(out + 4 * i, s->h[i]);
    gn_wipe(s, sizeof *s);
}

void gn_sha256(const uint8_t *data, size_t len, uint8_t out[32]) {
    gn_sha256_t s;
    gn_sha256_init(&s);
    gn_sha256_update(&s, data, len);
    gn_sha256_final(&s, out);
}

/* ---- HMAC ------------------------------------------------------------------- */

void gn_hmac_init(gn_hmac_t *h, const uint8_t *key, size_t key_len) {
    uint8_t k[64] = {0};
    if (key_len > 64) {
        gn_sha256(key, key_len, k);
    } else if (key_len > 0) {
        memcpy(k, key, key_len);
    }
    uint8_t pad[64];
    for (int i = 0; i < 64; i++) pad[i] = k[i] ^ 0x36;
    gn_sha256_init(&h->inner);
    gn_sha256_update(&h->inner, pad, 64);
    for (int i = 0; i < 64; i++) pad[i] = k[i] ^ 0x5c;
    gn_sha256_init(&h->outer);
    gn_sha256_update(&h->outer, pad, 64);
    gn_wipe(k, sizeof k);
    gn_wipe(pad, sizeof pad);
}

void gn_hmac_update(gn_hmac_t *h, const uint8_t *data, size_t len) { gn_sha256_update(&h->inner, data, len); }

void gn_hmac_final(gn_hmac_t *h, uint8_t out[32]) {
    uint8_t inner[32];
    gn_sha256_final(&h->inner, inner);
    gn_sha256_update(&h->outer, inner, 32);
    gn_sha256_final(&h->outer, out);
    gn_wipe(inner, sizeof inner);
}

void gn_hmac(const uint8_t *key, size_t key_len, const uint8_t *data, size_t len, uint8_t out[32]) {
    gn_hmac_t h;
    gn_hmac_init(&h, key, key_len);
    gn_hmac_update(&h, data, len);
    gn_hmac_final(&h, out);
}

/* ---- HKDF ------------------------------------------------------------------ */

void gn_hkdf_extract(const uint8_t *salt, size_t salt_len, const uint8_t *ikm, size_t ikm_len, uint8_t prk[32]) {
    static const uint8_t zeros[32] = {0};
    if (salt_len == 0) {
        salt = zeros;
        salt_len = sizeof zeros;
    }
    gn_hmac(salt, salt_len, ikm, ikm_len, prk);
}

void gn_hkdf_expand(const uint8_t prk[32], const uint8_t *info, size_t info_len, uint8_t *out, size_t out_len) {
    uint8_t t[32];
    size_t t_len = 0, done = 0;
    for (uint8_t counter = 1; done < out_len; counter++) {
        gn_hmac_t h;
        gn_hmac_init(&h, prk, 32);
        gn_hmac_update(&h, t, t_len);
        gn_hmac_update(&h, info, info_len);
        gn_hmac_update(&h, &counter, 1);
        gn_hmac_final(&h, t);
        t_len = 32;
        size_t n = out_len - done < 32 ? out_len - done : 32;
        memcpy(out + done, t, n);
        done += n;
    }
    gn_wipe(t, sizeof t);
}

/* ---- ChaCha20 -------------------------------------------------------------- */

#define QR(a, b, c, d)          \
    a += b, d ^= a, d = rotl(d, 16); \
    c += d, b ^= c, b = rotl(b, 12); \
    a += b, d ^= a, d = rotl(d, 8);  \
    c += d, b ^= c, b = rotl(b, 7)

void gn_chacha20_block(const uint8_t key[32], uint32_t counter, const uint8_t nonce[12], uint8_t out[64]) {
    uint32_t s[16], x[16];
    s[0] = 0x61707865;
    s[1] = 0x3320646e;
    s[2] = 0x79622d32;
    s[3] = 0x6b206574;
    for (int i = 0; i < 8; i++) s[4 + i] = ld32le(key + 4 * i);
    s[12] = counter;
    for (int i = 0; i < 3; i++) s[13 + i] = ld32le(nonce + 4 * i);
    memcpy(x, s, sizeof s);
    for (int i = 0; i < 10; i++) {
        QR(x[0], x[4], x[8], x[12]);
        QR(x[1], x[5], x[9], x[13]);
        QR(x[2], x[6], x[10], x[14]);
        QR(x[3], x[7], x[11], x[15]);
        QR(x[0], x[5], x[10], x[15]);
        QR(x[1], x[6], x[11], x[12]);
        QR(x[2], x[7], x[8], x[13]);
        QR(x[3], x[4], x[9], x[14]);
    }
    for (int i = 0; i < 16; i++) st32le(out + 4 * i, x[i] + s[i]);
    gn_wipe(x, sizeof x);
    gn_wipe(s, sizeof s);
}

void gn_chacha20_xor(const uint8_t key[32], uint32_t counter, const uint8_t nonce[12], uint8_t *data, size_t len) {
    uint8_t ks[64];
    while (len > 0) {
        gn_chacha20_block(key, counter++, nonce, ks);
        size_t n = len < 64 ? len : 64;
        for (size_t i = 0; i < n; i++) data[i] ^= ks[i];
        data += n;
        len -= n;
    }
    gn_wipe(ks, sizeof ks);
}

/* ---- Poly1305 (26-bit limbs, after poly1305-donna) ------------------------- */

void gn_poly1305_init(gn_poly1305_t *p, const uint8_t key[32]) {
    /* r is clamped as RFC 8439 2.5 says. */
    p->r[0] = ld32le(key + 0) & 0x3ffffff;
    p->r[1] = (ld32le(key + 3) >> 2) & 0x3ffff03;
    p->r[2] = (ld32le(key + 6) >> 4) & 0x3ffc0ff;
    p->r[3] = (ld32le(key + 9) >> 6) & 0x3f03fff;
    p->r[4] = (ld32le(key + 12) >> 8) & 0x00fffff;
    for (int i = 0; i < 5; i++) p->h[i] = 0;
    for (int i = 0; i < 4; i++) p->pad[i] = ld32le(key + 16 + 4 * i);
    p->fill = 0;
}

static void poly1305_blocks(gn_poly1305_t *p, const uint8_t *m, size_t len, uint32_t hibit) {
    const uint32_t r0 = p->r[0], r1 = p->r[1], r2 = p->r[2], r3 = p->r[3], r4 = p->r[4];
    const uint32_t s1 = r1 * 5, s2 = r2 * 5, s3 = r3 * 5, s4 = r4 * 5;
    uint32_t h0 = p->h[0], h1 = p->h[1], h2 = p->h[2], h3 = p->h[3], h4 = p->h[4];
    while (len >= 16) {
        h0 += ld32le(m + 0) & 0x3ffffff;
        h1 += (ld32le(m + 3) >> 2) & 0x3ffffff;
        h2 += (ld32le(m + 6) >> 4) & 0x3ffffff;
        h3 += (ld32le(m + 9) >> 6) & 0x3ffffff;
        h4 += (ld32le(m + 12) >> 8) | hibit;
        uint64_t d0 = (uint64_t)h0 * r0 + (uint64_t)h1 * s4 + (uint64_t)h2 * s3 + (uint64_t)h3 * s2 + (uint64_t)h4 * s1;
        uint64_t d1 = (uint64_t)h0 * r1 + (uint64_t)h1 * r0 + (uint64_t)h2 * s4 + (uint64_t)h3 * s3 + (uint64_t)h4 * s2;
        uint64_t d2 = (uint64_t)h0 * r2 + (uint64_t)h1 * r1 + (uint64_t)h2 * r0 + (uint64_t)h3 * s4 + (uint64_t)h4 * s3;
        uint64_t d3 = (uint64_t)h0 * r3 + (uint64_t)h1 * r2 + (uint64_t)h2 * r1 + (uint64_t)h3 * r0 + (uint64_t)h4 * s4;
        uint64_t d4 = (uint64_t)h0 * r4 + (uint64_t)h1 * r3 + (uint64_t)h2 * r2 + (uint64_t)h3 * r1 + (uint64_t)h4 * r0;
        uint32_t c = (uint32_t)(d0 >> 26);
        h0 = (uint32_t)d0 & 0x3ffffff;
        d1 += c;
        c = (uint32_t)(d1 >> 26);
        h1 = (uint32_t)d1 & 0x3ffffff;
        d2 += c;
        c = (uint32_t)(d2 >> 26);
        h2 = (uint32_t)d2 & 0x3ffffff;
        d3 += c;
        c = (uint32_t)(d3 >> 26);
        h3 = (uint32_t)d3 & 0x3ffffff;
        d4 += c;
        c = (uint32_t)(d4 >> 26);
        h4 = (uint32_t)d4 & 0x3ffffff;
        h0 += c * 5;
        c = h0 >> 26;
        h0 &= 0x3ffffff;
        h1 += c;
        m += 16;
        len -= 16;
    }
    p->h[0] = h0;
    p->h[1] = h1;
    p->h[2] = h2;
    p->h[3] = h3;
    p->h[4] = h4;
}

void gn_poly1305_update(gn_poly1305_t *p, const uint8_t *data, size_t len) {
    if (p->fill) {
        size_t n = 16 - p->fill < len ? 16 - p->fill : len;
        memcpy(p->buf + p->fill, data, n);
        p->fill += n;
        data += n;
        len -= n;
        if (p->fill < 16) return;
        poly1305_blocks(p, p->buf, 16, 1u << 24);
        p->fill = 0;
    }
    size_t whole = len & ~(size_t)15;
    if (whole) {
        poly1305_blocks(p, data, whole, 1u << 24);
        data += whole;
        len -= whole;
    }
    if (len) {
        memcpy(p->buf, data, len);
        p->fill = len;
    }
}

void gn_poly1305_final(gn_poly1305_t *p, uint8_t tag[16]) {
    if (p->fill) {
        /* A short last block gets its 1 bit right after the data. */
        p->buf[p->fill] = 1;
        for (size_t i = p->fill + 1; i < 16; i++) p->buf[i] = 0;
        poly1305_blocks(p, p->buf, 16, 0);
    }
    uint32_t h0 = p->h[0], h1 = p->h[1], h2 = p->h[2], h3 = p->h[3], h4 = p->h[4], c;
    /* Fully carry h. */
    c = h1 >> 26; h1 &= 0x3ffffff;
    h2 += c; c = h2 >> 26; h2 &= 0x3ffffff;
    h3 += c; c = h3 >> 26; h3 &= 0x3ffffff;
    h4 += c; c = h4 >> 26; h4 &= 0x3ffffff;
    h0 += c * 5; c = h0 >> 26; h0 &= 0x3ffffff;
    h1 += c;
    /* g = h + 5 - 2^130; use g if h >= p, without branching. */
    uint32_t g0 = h0 + 5; c = g0 >> 26; g0 &= 0x3ffffff;
    uint32_t g1 = h1 + c; c = g1 >> 26; g1 &= 0x3ffffff;
    uint32_t g2 = h2 + c; c = g2 >> 26; g2 &= 0x3ffffff;
    uint32_t g3 = h3 + c; c = g3 >> 26; g3 &= 0x3ffffff;
    uint32_t g4 = h4 + c - (1u << 26);
    uint32_t mask = (g4 >> 31) - 1; /* all ones when g4 did not go negative */
    g0 &= mask; g1 &= mask; g2 &= mask; g3 &= mask; g4 &= mask;
    mask = ~mask;
    h0 = (h0 & mask) | g0;
    h1 = (h1 & mask) | g1;
    h2 = (h2 & mask) | g2;
    h3 = (h3 & mask) | g3;
    h4 = (h4 & mask) | g4;
    /* h = h mod 2^128, then + pad. */
    h0 = (h0 | (h1 << 26)) & 0xffffffff;
    h1 = ((h1 >> 6) | (h2 << 20)) & 0xffffffff;
    h2 = ((h2 >> 12) | (h3 << 14)) & 0xffffffff;
    h3 = ((h3 >> 18) | (h4 << 8)) & 0xffffffff;
    uint64_t f = (uint64_t)h0 + p->pad[0];
    h0 = (uint32_t)f;
    f = (uint64_t)h1 + p->pad[1] + (f >> 32);
    h1 = (uint32_t)f;
    f = (uint64_t)h2 + p->pad[2] + (f >> 32);
    h2 = (uint32_t)f;
    f = (uint64_t)h3 + p->pad[3] + (f >> 32);
    h3 = (uint32_t)f;
    st32le(tag + 0, h0);
    st32le(tag + 4, h1);
    st32le(tag + 8, h2);
    st32le(tag + 12, h3);
    gn_wipe(p, sizeof *p);
}

void gn_poly1305(const uint8_t key[32], const uint8_t *data, size_t len, uint8_t tag[16]) {
    gn_poly1305_t p;
    gn_poly1305_init(&p, key);
    gn_poly1305_update(&p, data, len);
    gn_poly1305_final(&p, tag);
}

/* ---- AEAD ------------------------------------------------------------------ */

static void aead_tag(const uint8_t key[32], const uint8_t nonce[12], const uint8_t *aad, size_t aad_len,
                     const uint8_t *ct, size_t len, uint8_t tag[16]) {
    uint8_t otk[64];
    gn_chacha20_block(key, 0, nonce, otk);
    gn_poly1305_t p;
    gn_poly1305_init(&p, otk);
    static const uint8_t zeros[16] = {0};
    gn_poly1305_update(&p, aad, aad_len);
    if (aad_len % 16) gn_poly1305_update(&p, zeros, 16 - aad_len % 16);
    gn_poly1305_update(&p, ct, len);
    if (len % 16) gn_poly1305_update(&p, zeros, 16 - len % 16);
    uint8_t lens[16];
    for (int i = 0; i < 8; i++) {
        lens[i] = (uint8_t)((uint64_t)aad_len >> (8 * i));
        lens[8 + i] = (uint8_t)((uint64_t)len >> (8 * i));
    }
    gn_poly1305_update(&p, lens, 16);
    gn_poly1305_final(&p, tag);
    gn_wipe(otk, sizeof otk);
}

void gn_aead_seal(const uint8_t key[32], const uint8_t nonce[12], const uint8_t *aad, size_t aad_len, uint8_t *data,
                  size_t len, uint8_t tag[16]) {
    gn_chacha20_xor(key, 1, nonce, data, len);
    aead_tag(key, nonce, aad, aad_len, data, len, tag);
}

bool gn_aead_open(const uint8_t key[32], const uint8_t nonce[12], const uint8_t *aad, size_t aad_len, uint8_t *data,
                  size_t len, const uint8_t tag[16]) {
    uint8_t want[16];
    aead_tag(key, nonce, aad, aad_len, data, len, want);
    bool ok = gn_ct_equal(want, tag, 16);
    if (ok) gn_chacha20_xor(key, 1, nonce, data, len);
    return ok;
}

/* ---- helpers ---------------------------------------------------------------- */

bool gn_ct_equal(const uint8_t *a, const uint8_t *b, size_t len) {
    uint8_t d = 0;
    for (size_t i = 0; i < len; i++) d |= a[i] ^ b[i];
    return d == 0;
}

void gn_wipe(void *p, size_t len) {
    volatile uint8_t *v = (volatile uint8_t *)p;
    while (len--) *v++ = 0;
}
