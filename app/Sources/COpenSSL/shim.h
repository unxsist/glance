#ifndef GLANCE_COPENSSL_SHIM_H
#define GLANCE_COPENSSL_SHIM_H

#include <limits.h>
#include <openssl/crypto.h>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/kdf.h>
#include <openssl/ssl.h>
#include <openssl/x509.h>

// These are macros in OpenSSL, which Swift does not import.

static inline void glance_ssl_init(void) {
    OPENSSL_init_ssl(0, NULL);
}

// Caps the protocol at TLS 1.2 (some printer firmware never answers a
// TLS 1.3 hello).
static inline int glance_ssl_ctx_max_tls12(SSL_CTX *ctx) {
    return (int)SSL_CTX_set_max_proto_version(ctx, TLS1_2_VERSION);
}

static inline int glance_ssl_ctx_min_tls12(SSL_CTX *ctx) {
    return (int)SSL_CTX_set_min_proto_version(ctx, TLS1_2_VERSION);
}

// Server Name Indication.
static inline int glance_ssl_set_server_name(SSL *ssl, const char *name) {
    return (int)SSL_set_tlsext_host_name(ssl, name);
}

// The peer's certificate with a reference the caller frees (X509_free).
static inline X509 *glance_ssl_peer_certificate(SSL *ssl) {
    return SSL_get_peer_certificate(ssl);
}

// The Wi-Fi link's cryptography (docs/wireless.md), as one call each. Some
// of these steps are macros in OpenSSL 1.1.1; all of them work with 1.1.1
// and 3.x. Each returns 1 on success and 0 on a failure of the library, and
// wipes its output when it fails. Lengths are checked against int because
// OpenSSL takes int lengths.

// HMAC-SHA256 into out[32].
static inline int glance_hmac_sha256(const unsigned char *key, size_t key_len,
                                     const unsigned char *data, size_t len,
                                     unsigned char *out) {
    static const unsigned char none = 0;
    unsigned int n = 0;
    int ok = key_len <= INT_MAX
        && HMAC(EVP_sha256(), key ? key : &none, (int)key_len, data ? data : &none, len, out, &n) != NULL
        && n == 32;
    if (!ok) OPENSSL_cleanse(out, 32);
    return ok;
}

// HKDF-SHA256 (RFC 5869), extract and expand, into out[out_len]. No salt
// means HashLen zeros (the RFC's rule; OpenSSL applies it).
static inline int glance_hkdf_sha256(const unsigned char *ikm, size_t ikm_len,
                                     const unsigned char *salt, size_t salt_len,
                                     const unsigned char *info, size_t info_len,
                                     unsigned char *out, size_t out_len) {
    size_t written = out_len;
    EVP_PKEY_CTX *ctx = NULL;
    int ok = ikm_len > 0 && ikm_len <= INT_MAX && salt_len <= INT_MAX && info_len <= INT_MAX
        && (ctx = EVP_PKEY_CTX_new_id(EVP_PKEY_HKDF, NULL)) != NULL
        && EVP_PKEY_derive_init(ctx) > 0
        && EVP_PKEY_CTX_set_hkdf_md(ctx, EVP_sha256()) > 0
        && (salt_len == 0 || EVP_PKEY_CTX_set1_hkdf_salt(ctx, salt, (int)salt_len) > 0)
        && EVP_PKEY_CTX_set1_hkdf_key(ctx, ikm, (int)ikm_len) > 0
        && (info_len == 0 || EVP_PKEY_CTX_add1_hkdf_info(ctx, info, (int)info_len) > 0)
        && EVP_PKEY_derive(ctx, out, &written) > 0
        && written == out_len;
    EVP_PKEY_CTX_free(ctx);
    if (!ok) OPENSSL_cleanse(out, out_len);
    return ok;
}

// AEAD_CHACHA20_POLY1305 (RFC 8439): key[32], nonce[12]; out[len] gets the
// ciphertext and tag[16] the tag.
static inline int glance_chachapoly_seal(const unsigned char *key, const unsigned char *nonce,
                                         const unsigned char *aad, size_t aad_len,
                                         const unsigned char *in, size_t len,
                                         unsigned char *out, unsigned char *tag) {
    unsigned char rest[16];
    int n = 0;
    EVP_CIPHER_CTX *ctx = NULL;
    int ok = aad_len <= INT_MAX && len <= INT_MAX
        && (ctx = EVP_CIPHER_CTX_new()) != NULL
        && EVP_EncryptInit_ex(ctx, EVP_chacha20_poly1305(), NULL, NULL, NULL) == 1
        && EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_SET_IVLEN, 12, NULL) == 1
        && EVP_EncryptInit_ex(ctx, NULL, NULL, key, nonce) == 1
        && (aad_len == 0 || EVP_EncryptUpdate(ctx, NULL, &n, aad, (int)aad_len) == 1)
        && (len == 0 || (EVP_EncryptUpdate(ctx, out, &n, in, (int)len) == 1 && (size_t)n == len))
        && EVP_EncryptFinal_ex(ctx, rest, &n) == 1 && n == 0
        && EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_GET_TAG, 16, tag) == 1;
    EVP_CIPHER_CTX_free(ctx);
    if (!ok) {
        if (len) OPENSSL_cleanse(out, len);
        OPENSSL_cleanse(tag, 16);
    }
    return ok;
}

// Opens what glance_chachapoly_seal made: 1 with the plaintext in out[len],
// 0 when the tag does not verify, -1 when the library failed. On 0 and -1
// out holds zeros: no byte of a refused message is handed back.
static inline int glance_chachapoly_open(const unsigned char *key, const unsigned char *nonce,
                                         const unsigned char *aad, size_t aad_len,
                                         const unsigned char *in, size_t len,
                                         const unsigned char *tag, unsigned char *out) {
    unsigned char rest[16];
    int n = 0, result = -1;
    EVP_CIPHER_CTX *ctx = NULL;
    if (aad_len <= INT_MAX && len <= INT_MAX
        && (ctx = EVP_CIPHER_CTX_new()) != NULL
        && EVP_DecryptInit_ex(ctx, EVP_chacha20_poly1305(), NULL, NULL, NULL) == 1
        && EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_SET_IVLEN, 12, NULL) == 1
        && EVP_DecryptInit_ex(ctx, NULL, NULL, key, nonce) == 1
        && (aad_len == 0 || EVP_DecryptUpdate(ctx, NULL, &n, aad, (int)aad_len) == 1)
        && (len == 0 || (EVP_DecryptUpdate(ctx, out, &n, in, (int)len) == 1 && (size_t)n == len))
        && EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_SET_TAG, 16, (void *)tag) == 1) {
        // The tag is checked here, in constant time.
        result = EVP_DecryptFinal_ex(ctx, rest, &n) == 1 && n == 0 ? 1 : 0;
    }
    EVP_CIPHER_CTX_free(ctx);
    if (result != 1 && len) OPENSSL_cleanse(out, len);
    return result;
}

#endif
