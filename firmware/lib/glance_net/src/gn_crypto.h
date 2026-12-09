/*
 * The cryptography of the wireless link (docs/wireless.md): HMAC-SHA256,
 * HKDF-SHA256 (RFC 5869) and ChaCha20-Poly1305 (RFC 8439), all done by
 * Mbed TLS. This file only adapts its calls to the link's needs; it
 * implements no primitive itself.
 *
 * On the board, Mbed TLS is the one inside arduino-esp32 (SHA-256 on the
 * ESP32's SHA accelerator), plus its ChaCha20, Poly1305, ChaCha20-Poly1305
 * and HKDF modules, which that prebuilt build leaves out
 * (lib/mbedtls_chachapoly_hkdf). The desktop builds in firmware/host link
 * the system's Mbed TLS, so the tests make the same calls.
 *
 * Every function that computes something returns false if Mbed TLS failed
 * (out of memory): callers must then treat the result as unusable.
 */
#ifndef GN_CRYPTO_H
#define GN_CRYPTO_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "mbedtls/md.h"

#ifdef __cplusplus
extern "C" {
#endif

/* ---- HMAC-SHA256 ------------------------------------------------------------ */

typedef struct {
    mbedtls_md_context_t md;
    bool ok; /* false once any step failed */
} gn_hmac_t;

/* gn_hmac_final releases the context whatever happened before; a context
 * that was initialised must reach it. */
void gn_hmac_init(gn_hmac_t *h, const uint8_t *key, size_t key_len);
void gn_hmac_update(gn_hmac_t *h, const uint8_t *data, size_t len);
bool gn_hmac_final(gn_hmac_t *h, uint8_t out[32]);
bool gn_hmac(const uint8_t *key, size_t key_len, const uint8_t *data, size_t len, uint8_t out[32]);

/* ---- HKDF-SHA256 (RFC 5869) ----------------------------------------------- */

bool gn_hkdf_extract(const uint8_t *salt, size_t salt_len, const uint8_t *ikm, size_t ikm_len, uint8_t prk[32]);
/* out_len at most 255 * 32. */
bool gn_hkdf_expand(const uint8_t prk[32], const uint8_t *info, size_t info_len, uint8_t *out, size_t out_len);

/* ---- AEAD_CHACHA20_POLY1305 (RFC 8439) ------------------------------------ */

/* Encrypts `data` in place and writes the tag. */
bool gn_aead_seal(const uint8_t key[32], const uint8_t nonce[12], const uint8_t *aad, size_t aad_len, uint8_t *data,
                  size_t len, uint8_t tag[16]);
/* Decrypts `data` in place and returns true only if the tag matches. On
 * false, `data` holds zeros: no byte of an unauthenticated record is ever
 * returned. */
bool gn_aead_open(const uint8_t key[32], const uint8_t nonce[12], const uint8_t *aad, size_t aad_len, uint8_t *data,
                  size_t len, const uint8_t tag[16]);

/* ---- helpers ------------------------------------------------------------- */

/* Constant-time comparison (mbedtls_ct_memcmp): true when equal. */
bool gn_ct_equal(const uint8_t *a, const uint8_t *b, size_t len);
/* Zeroes memory in a way the compiler does not remove (mbedtls_platform_zeroize). */
void gn_wipe(void *p, size_t len);

#ifdef __cplusplus
}
#endif

#endif
