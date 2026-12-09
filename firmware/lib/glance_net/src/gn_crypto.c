/* See gn_crypto.h: adapters to Mbed TLS, no cryptography of our own.
 * Checked against the RFC test vectors, Python's hmac/hashlib and OpenSSL
 * by firmware/host/nettest.c and firmware/host/crosscheck.py. */
#include "gn_crypto.h"

#include "mbedtls/chachapoly.h"
#include "mbedtls/constant_time.h"
#include "mbedtls/hkdf.h"
#include "mbedtls/platform_util.h"

static const mbedtls_md_info_t *sha256(void) { return mbedtls_md_info_from_type(MBEDTLS_MD_SHA256); }

/* ---- HMAC-SHA256 ------------------------------------------------------------ */

void gn_hmac_init(gn_hmac_t *h, const uint8_t *key, size_t key_len) {
    mbedtls_md_init(&h->md);
    const mbedtls_md_info_t *md = sha256();
    h->ok = md && mbedtls_md_setup(&h->md, md, 1) == 0 && mbedtls_md_hmac_starts(&h->md, key, key_len) == 0;
}

void gn_hmac_update(gn_hmac_t *h, const uint8_t *data, size_t len) {
    if (h->ok && len > 0) h->ok = mbedtls_md_hmac_update(&h->md, data, len) == 0;
}

bool gn_hmac_final(gn_hmac_t *h, uint8_t out[32]) {
    bool ok = h->ok && mbedtls_md_hmac_finish(&h->md, out) == 0;
    mbedtls_md_free(&h->md); /* also zeroes the key schedule */
    h->ok = false;
    if (!ok) gn_wipe(out, 32);
    return ok;
}

bool gn_hmac(const uint8_t *key, size_t key_len, const uint8_t *data, size_t len, uint8_t out[32]) {
    gn_hmac_t h;
    gn_hmac_init(&h, key, key_len);
    gn_hmac_update(&h, data, len);
    return gn_hmac_final(&h, out);
}

/* ---- HKDF-SHA256 ------------------------------------------------------------ */

bool gn_hkdf_extract(const uint8_t *salt, size_t salt_len, const uint8_t *ikm, size_t ikm_len, uint8_t prk[32]) {
    const mbedtls_md_info_t *md = sha256();
    bool ok = md && mbedtls_hkdf_extract(md, salt, salt_len, ikm, ikm_len, prk) == 0;
    if (!ok) gn_wipe(prk, 32);
    return ok;
}

bool gn_hkdf_expand(const uint8_t prk[32], const uint8_t *info, size_t info_len, uint8_t *out, size_t out_len) {
    const mbedtls_md_info_t *md = sha256();
    bool ok = md && mbedtls_hkdf_expand(md, prk, 32, info, info_len, out, out_len) == 0;
    if (!ok) gn_wipe(out, out_len);
    return ok;
}

/* ---- ChaCha20-Poly1305 -------------------------------------------------------- */

bool gn_aead_seal(const uint8_t key[32], const uint8_t nonce[12], const uint8_t *aad, size_t aad_len, uint8_t *data,
                  size_t len, uint8_t tag[16]) {
    mbedtls_chachapoly_context ctx;
    mbedtls_chachapoly_init(&ctx);
    bool ok = mbedtls_chachapoly_setkey(&ctx, key) == 0 &&
              mbedtls_chachapoly_encrypt_and_tag(&ctx, len, nonce, aad, aad_len, data, data, tag) == 0;
    mbedtls_chachapoly_free(&ctx);
    if (!ok) {
        gn_wipe(data, len);
        gn_wipe(tag, 16);
    }
    return ok;
}

bool gn_aead_open(const uint8_t key[32], const uint8_t nonce[12], const uint8_t *aad, size_t aad_len, uint8_t *data,
                  size_t len, const uint8_t tag[16]) {
    mbedtls_chachapoly_context ctx;
    mbedtls_chachapoly_init(&ctx);
    /* Mbed TLS compares the tag in constant time and zeroes the output when
     * it does not match. */
    bool ok = mbedtls_chachapoly_setkey(&ctx, key) == 0 &&
              mbedtls_chachapoly_auth_decrypt(&ctx, len, nonce, aad, aad_len, tag, data, data) == 0;
    mbedtls_chachapoly_free(&ctx);
    if (!ok) gn_wipe(data, len);
    return ok;
}

/* ---- helpers ------------------------------------------------------------- */

bool gn_ct_equal(const uint8_t *a, const uint8_t *b, size_t len) { return mbedtls_ct_memcmp(a, b, len) == 0; }

void gn_wipe(void *p, size_t len) { mbedtls_platform_zeroize(p, len); }
