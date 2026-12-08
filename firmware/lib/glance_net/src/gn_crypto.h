/*
 * The cryptography of the wireless link (docs/wireless.md): SHA-256,
 * HMAC-SHA256, HKDF (RFC 5869) and ChaCha20-Poly1305 (RFC 8439). Portable
 * C99, no platform dependencies: the firmware and the host-side tests
 * (firmware/host/nettest.c, scripts/test-wireless.sh) compile this same
 * code, and the Swift host has a twin in GlanceProtocol/Wireless.
 *
 * Written for clarity and constant time over speed: no table lookups indexed
 * by secret data, no branches on secret data, tags compared in constant time.
 */
#ifndef GN_CRYPTO_H
#define GN_CRYPTO_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ---- SHA-256 -------------------------------------------------------------- */

typedef struct {
    uint32_t h[8];
    uint64_t total; /* bytes hashed so far */
    uint8_t block[64];
    size_t fill;
} gn_sha256_t;

void gn_sha256_init(gn_sha256_t *s);
void gn_sha256_update(gn_sha256_t *s, const uint8_t *data, size_t len);
void gn_sha256_final(gn_sha256_t *s, uint8_t out[32]);
void gn_sha256(const uint8_t *data, size_t len, uint8_t out[32]);

/* ---- HMAC-SHA256 ------------------------------------------------------------ */

typedef struct {
    gn_sha256_t inner, outer;
} gn_hmac_t;

void gn_hmac_init(gn_hmac_t *h, const uint8_t *key, size_t key_len);
void gn_hmac_update(gn_hmac_t *h, const uint8_t *data, size_t len);
void gn_hmac_final(gn_hmac_t *h, uint8_t out[32]);
void gn_hmac(const uint8_t *key, size_t key_len, const uint8_t *data, size_t len, uint8_t out[32]);

/* ---- HKDF-SHA256 (RFC 5869) ----------------------------------------------- */

void gn_hkdf_extract(const uint8_t *salt, size_t salt_len, const uint8_t *ikm, size_t ikm_len, uint8_t prk[32]);
/* out_len at most 255 * 32. */
void gn_hkdf_expand(const uint8_t prk[32], const uint8_t *info, size_t info_len, uint8_t *out, size_t out_len);

/* ---- ChaCha20 and Poly1305 (RFC 8439) ------------------------------------- */

/* One 64-byte keystream block. */
void gn_chacha20_block(const uint8_t key[32], uint32_t counter, const uint8_t nonce[12], uint8_t out[64]);
/* XORs the keystream starting at block `counter` into data (in place). */
void gn_chacha20_xor(const uint8_t key[32], uint32_t counter, const uint8_t nonce[12], uint8_t *data, size_t len);

typedef struct {
    uint32_t r[5], h[5], pad[4];
    uint8_t buf[16];
    size_t fill;
} gn_poly1305_t;

void gn_poly1305_init(gn_poly1305_t *p, const uint8_t key[32]);
void gn_poly1305_update(gn_poly1305_t *p, const uint8_t *data, size_t len);
void gn_poly1305_final(gn_poly1305_t *p, uint8_t tag[16]);
void gn_poly1305(const uint8_t key[32], const uint8_t *data, size_t len, uint8_t tag[16]);

/* AEAD_CHACHA20_POLY1305. Encrypts `data` in place and writes the tag. */
void gn_aead_seal(const uint8_t key[32], const uint8_t nonce[12], const uint8_t *aad, size_t aad_len, uint8_t *data,
                  size_t len, uint8_t tag[16]);
/* Checks the tag first; only if it matches, decrypts `data` in place and
 * returns true. On false, `data` is untouched. */
bool gn_aead_open(const uint8_t key[32], const uint8_t nonce[12], const uint8_t *aad, size_t aad_len, uint8_t *data,
                  size_t len, const uint8_t tag[16]);

/* ---- helpers ------------------------------------------------------------- */

/* Constant-time comparison: true when equal. */
bool gn_ct_equal(const uint8_t *a, const uint8_t *b, size_t len);
/* Zeroes memory in a way the compiler does not remove. */
void gn_wipe(void *p, size_t len);

#ifdef __cplusplus
}
#endif

#endif
