#ifndef GLANCE_COPENSSL_SHIM_H
#define GLANCE_COPENSSL_SHIM_H

#include <openssl/err.h>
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

#endif
