// TLS to a printer through SChannel, Windows' own TLS: the client side of a
// handshake on a non-blocking socket, then records both ways, every step
// with a deadline. No authority is consulted (SCH_CRED_MANUAL_CRED_VALIDATION):
// the caller compares the server's certificate with the remembered one
// before anything is sent, as Glance does with OpenSSL and Network.framework.
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define SECURITY_WIN32
#define SCHANNEL_USE_BLACKLISTS
#include <winsock2.h>
#include <windows.h>
#include <subauth.h>
#include <wincrypt.h>
#include <sspi.h>
#include <schannel.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "CGlanceWin.h"

/// A TLS record is at most 16 KB of data plus its framing; room for a few.
#define GLANCE_TLS_BUFFER (64 * 1024)

struct glance_tls {
    SOCKET socket;
    CredHandle credentials;
    CtxtHandle context;
    int have_credentials, have_context;
    SecPkgContext_StreamSizes sizes;
    /// Encrypted bytes received and not yet decrypted.
    unsigned char *incoming;
    int incoming_length;
    /// Decrypted bytes not yet handed out.
    unsigned char *plain;
    int plain_start, plain_length;
    int closed;
    char error[512];
};

// MARK: Plumbing

static ULONGLONG now_ms(void) { return GetTickCount64(); }

static int left_ms(ULONGLONG deadline) {
    ULONGLONG now = now_ms();
    return now >= deadline ? 0 : (int)(deadline - now);
}

/// Waits until the socket can be read (or written); 1 ready, 0 timed out, -1 failed.
static int wait_socket(SOCKET s, int for_write, int timeout_ms) {
    fd_set set;
    FD_ZERO(&set);
    FD_SET(s, &set);
    fd_set error_set;
    FD_ZERO(&error_set);
    FD_SET(s, &error_set);
    struct timeval tv;
    tv.tv_sec = timeout_ms / 1000;
    tv.tv_usec = (timeout_ms % 1000) * 1000;
    int n = select(0, for_write ? NULL : &set, for_write ? &set : NULL, &error_set, &tv);
    if (n < 0) return -1;
    if (n == 0) return 0;
    return 1;
}

/// Sends all of `bytes` before the deadline: GLANCE_TLS_OK, _TIMEOUT or _CLOSED.
static int send_all(SOCKET s, const unsigned char *bytes, int length, ULONGLONG deadline) {
    int sent = 0;
    while (sent < length) {
        int n = send(s, (const char *)bytes + sent, length - sent, 0);
        if (n > 0) {
            sent += n;
            continue;
        }
        int error = WSAGetLastError();
        if (n < 0 && error == WSAEWOULDBLOCK) {
            int ready = wait_socket(s, 1, left_ms(deadline));
            if (ready == 0) return GLANCE_TLS_TIMEOUT;
            if (ready < 0) return GLANCE_TLS_CLOSED;
            continue;
        }
        return GLANCE_TLS_CLOSED;
    }
    return GLANCE_TLS_OK;
}

/// Receives what has come (waiting up to the deadline) into `incoming`:
/// the count, 0 at the deadline, or minus a GLANCE_TLS_ result.
static int receive_some(glance_tls *tls, ULONGLONG deadline) {
    if (tls->incoming_length >= GLANCE_TLS_BUFFER) {
        snprintf(tls->error, sizeof(tls->error), "a TLS record larger than %d bytes", GLANCE_TLS_BUFFER);
        return -GLANCE_TLS_FAILED;
    }
    for (;;) {
        int n = recv(tls->socket, (char *)tls->incoming + tls->incoming_length, GLANCE_TLS_BUFFER - tls->incoming_length, 0);
        if (n > 0) {
            tls->incoming_length += n;
            return n;
        }
        if (n == 0) return -GLANCE_TLS_CLOSED;
        int error = WSAGetLastError();
        if (error != WSAEWOULDBLOCK) return -GLANCE_TLS_CLOSED;
        int ready = wait_socket(tls->socket, 0, left_ms(deadline));
        if (ready == 0) return 0;
        if (ready < 0) return -GLANCE_TLS_CLOSED;
    }
}

/// Windows' words for a security status, with its number.
static void describe(char *out, size_t capacity, const char *what, SECURITY_STATUS status) {
    char words[300] = "";
    DWORD n = FormatMessageA(FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS, NULL, (DWORD)status, 0, words, sizeof(words), NULL);
    while (n > 0 && (words[n - 1] == '\r' || words[n - 1] == '\n' || words[n - 1] == ' ' || words[n - 1] == '.')) words[--n] = 0;
    snprintf(out, capacity, "%s: %s (0x%08lx)", what, n > 0 ? words : "SChannel error", (unsigned long)status);
}

static void free_tls(glance_tls *tls) {
    if (!tls) return;
    if (tls->have_context) DeleteSecurityContext(&tls->context);
    if (tls->have_credentials) FreeCredentialsHandle(&tls->credentials);
    if (tls->socket != INVALID_SOCKET) closesocket(tls->socket);
    free(tls->incoming);
    free(tls->plain);
    free(tls);
}

static const DWORD request_flags = ISC_REQ_SEQUENCE_DETECT | ISC_REQ_REPLAY_DETECT | ISC_REQ_CONFIDENTIALITY | ISC_REQ_EXTENDED_ERROR |
                                   ISC_REQ_ALLOCATE_MEMORY | ISC_REQ_STREAM | ISC_REQ_MANUAL_CRED_VALIDATION;

/// Sends the token SChannel produced (when there is one) and frees it.
static int send_token(glance_tls *tls, SecBuffer *token, ULONGLONG deadline) {
    int result = GLANCE_TLS_OK;
    if (token->pvBuffer && token->cbBuffer > 0) result = send_all(tls->socket, token->pvBuffer, (int)token->cbBuffer, deadline);
    if (token->pvBuffer) FreeContextBuffer(token->pvBuffer);
    token->pvBuffer = NULL;
    token->cbBuffer = 0;
    return result;
}

/// Feeds `incoming` to InitializeSecurityContext until the handshake is
/// done: the first one (`first`, with no input), or the one after a
/// TLS 1.3 post-handshake message. Leaves what follows the handshake in
/// `incoming`.
static int handshake(glance_tls *tls, const wchar_t *target, int first, ULONGLONG deadline) {
    SECURITY_STATUS status;
    DWORD out_flags = 0;
    if (first) {
        SecBuffer out_buffer = {0, SECBUFFER_TOKEN, NULL};
        SecBufferDesc out_desc = {SECBUFFER_VERSION, 1, &out_buffer};
        status = InitializeSecurityContextW(&tls->credentials, NULL, (SEC_WCHAR *)target, request_flags, 0, 0, NULL, 0, &tls->context,
                                            &out_desc, &out_flags, NULL);
        if (status != SEC_I_CONTINUE_NEEDED) {
            if (out_buffer.pvBuffer) FreeContextBuffer(out_buffer.pvBuffer);
            describe(tls->error, sizeof(tls->error), "the TLS hello could not be made", status);
            return GLANCE_TLS_HANDSHAKE;
        }
        tls->have_context = 1;
        int sent = send_token(tls, &out_buffer, deadline);
        if (sent != GLANCE_TLS_OK) {
            snprintf(tls->error, sizeof(tls->error), "the TLS hello could not be sent");
            return sent;
        }
    }
    int need_more = first || tls->incoming_length == 0;
    for (;;) {
        if (need_more) {
            int got = receive_some(tls, deadline);
            if (got == 0) {
                snprintf(tls->error, sizeof(tls->error), "no answer to the TLS hello");
                return GLANCE_TLS_TIMEOUT;
            }
            if (got < 0) {
                if (got == -GLANCE_TLS_CLOSED) snprintf(tls->error, sizeof(tls->error), "the connection broke during the handshake");
                return got == -GLANCE_TLS_CLOSED ? GLANCE_TLS_HANDSHAKE : -got;
            }
        }
        SecBuffer in_buffers[2] = {{(unsigned long)tls->incoming_length, SECBUFFER_TOKEN, tls->incoming}, {0, SECBUFFER_EMPTY, NULL}};
        SecBufferDesc in_desc = {SECBUFFER_VERSION, 2, in_buffers};
        SecBuffer out_buffers[2] = {{0, SECBUFFER_TOKEN, NULL}, {0, SECBUFFER_ALERT, NULL}};
        SecBufferDesc out_desc = {SECBUFFER_VERSION, 2, out_buffers};
        status = InitializeSecurityContextW(&tls->credentials, &tls->context, (SEC_WCHAR *)target, request_flags, 0, 0, &in_desc, 0, NULL,
                                            &out_desc, &out_flags, NULL);
        if (status == SEC_E_INCOMPLETE_MESSAGE) {
            for (int i = 0; i < 2; i++) if (out_buffers[i].pvBuffer) FreeContextBuffer(out_buffers[i].pvBuffer);
            need_more = 1;
            continue;
        }
        // Whatever was not consumed stays for the next round (or for data).
        if (in_buffers[1].BufferType == SECBUFFER_EXTRA && in_buffers[1].cbBuffer > 0) {
            int extra = (int)in_buffers[1].cbBuffer;
            memmove(tls->incoming, tls->incoming + tls->incoming_length - extra, extra);
            tls->incoming_length = extra;
        } else {
            tls->incoming_length = 0;
        }
        if (status == SEC_E_OK || status == SEC_I_CONTINUE_NEEDED) {
            int sent = send_token(tls, &out_buffers[0], deadline);
            if (out_buffers[1].pvBuffer) FreeContextBuffer(out_buffers[1].pvBuffer);
            if (sent != GLANCE_TLS_OK) {
                snprintf(tls->error, sizeof(tls->error), "the handshake could not be sent");
                return sent == GLANCE_TLS_CLOSED ? GLANCE_TLS_HANDSHAKE : sent;
            }
            if (status == SEC_E_OK) return GLANCE_TLS_OK;
            need_more = tls->incoming_length == 0;
            continue;
        }
        if (status == SEC_I_INCOMPLETE_CREDENTIALS) {
            // The server asks for a client certificate; there is none, so
            // go on without (the server decides whether that will do).
            for (int i = 0; i < 2; i++) if (out_buffers[i].pvBuffer) FreeContextBuffer(out_buffers[i].pvBuffer);
            need_more = tls->incoming_length == 0;
            continue;
        }
        // Failed: tell the server why when SChannel has an alert for it.
        (void)send_token(tls, &out_buffers[0], deadline);
        if (out_buffers[1].pvBuffer) FreeContextBuffer(out_buffers[1].pvBuffer);
        describe(tls->error, sizeof(tls->error), "the TLS handshake failed", status);
        return GLANCE_TLS_HANDSHAKE;
    }
}

// MARK: The API

glance_tls *glance_tls_connect(unsigned long long socket, const unsigned short *server_name, int allow_tls13, int timeout_ms,
                               int *result, char *error, int error_capacity) {
    ULONGLONG deadline = now_ms() + (ULONGLONG)(timeout_ms > 0 ? timeout_ms : 1);
    glance_tls *tls = calloc(1, sizeof(glance_tls));
    if (!tls) {
        closesocket((SOCKET)socket);
        *result = GLANCE_TLS_FAILED;
        snprintf(error, error_capacity, "out of memory");
        return NULL;
    }
    tls->socket = (SOCKET)socket;
    tls->incoming = malloc(GLANCE_TLS_BUFFER);
    tls->plain = malloc(GLANCE_TLS_BUFFER);
    if (!tls->incoming || !tls->plain) {
        free_tls(tls);
        *result = GLANCE_TLS_FAILED;
        snprintf(error, error_capacity, "out of memory");
        return NULL;
    }
    u_long nonblocking = 1;
    ioctlsocket(tls->socket, FIONBIO, &nonblocking);
    BOOL nodelay = TRUE;
    setsockopt(tls->socket, IPPROTO_TCP, TCP_NODELAY, (const char *)&nodelay, sizeof(nodelay));

    // TLS 1.2 at least; 1.3 only when allowed (some printer firmware never
    // answers a 1.3 hello). A credential of its own per connection, so no
    // session from an earlier connection is resumed.
    TLS_PARAMETERS parameters;
    memset(&parameters, 0, sizeof(parameters));
    parameters.grbitDisabledProtocols = SP_PROT_SSL2_CLIENT | SP_PROT_SSL3_CLIENT | SP_PROT_TLS1_0_CLIENT | SP_PROT_TLS1_1_CLIENT |
                                        (allow_tls13 ? 0 : SP_PROT_TLS1_3_CLIENT);
    SCH_CREDENTIALS credentials;
    memset(&credentials, 0, sizeof(credentials));
    credentials.dwVersion = SCH_CREDENTIALS_VERSION;
    credentials.dwFlags = SCH_CRED_MANUAL_CRED_VALIDATION | SCH_CRED_NO_DEFAULT_CREDS | SCH_USE_STRONG_CRYPTO;
    credentials.cTlsParameters = 1;
    credentials.pTlsParameters = &parameters;
    SECURITY_STATUS status = AcquireCredentialsHandleW(NULL, (SEC_WCHAR *)UNISP_NAME_W, SECPKG_CRED_OUTBOUND, NULL, &credentials, NULL, NULL,
                                                       &tls->credentials, NULL);
    if (status != SEC_E_OK) {
        describe(error, error_capacity, "SChannel refused the TLS settings", status);
        free_tls(tls);
        *result = GLANCE_TLS_HANDSHAKE;
        return NULL;
    }
    tls->have_credentials = 1;

    const wchar_t *target = server_name && server_name[0] ? (const wchar_t *)server_name : NULL;
    int outcome = handshake(tls, target, 1, deadline);
    if (outcome == GLANCE_TLS_OK) {
        status = QueryContextAttributesW(&tls->context, SECPKG_ATTR_STREAM_SIZES, &tls->sizes);
        if (status != SEC_E_OK) {
            describe(tls->error, sizeof(tls->error), "the connection's record sizes are unknown", status);
            outcome = GLANCE_TLS_HANDSHAKE;
        }
    }
    if (outcome != GLANCE_TLS_OK) {
        snprintf(error, error_capacity, "%s", tls->error);
        free_tls(tls);
        *result = outcome;
        return NULL;
    }
    *result = GLANCE_TLS_OK;
    return tls;
}

int glance_tls_peer_certificate(glance_tls *tls, unsigned char *der, int capacity) {
    PCCERT_CONTEXT certificate = NULL;
    if (QueryContextAttributesW(&tls->context, SECPKG_ATTR_REMOTE_CERT_CONTEXT, &certificate) != SEC_E_OK || !certificate) return 0;
    int length = (int)certificate->cbCertEncoded;
    if (length > capacity) {
        CertFreeCertificateContext(certificate);
        return -length;
    }
    memcpy(der, certificate->pbCertEncoded, length);
    CertFreeCertificateContext(certificate);
    return length;
}

int glance_tls_version(glance_tls *tls) {
    SecPkgContext_ConnectionInfo info;
    if (QueryContextAttributesW(&tls->context, SECPKG_ATTR_CONNECTION_INFO, &info) != SEC_E_OK) return 0;
    if (info.dwProtocol & SP_PROT_TLS1_3) return 13;
    if (info.dwProtocol & SP_PROT_TLS1_2) return 12;
    return 0;
}

int glance_tls_read(glance_tls *tls, unsigned char *buffer, int capacity, int timeout_ms) {
    if (capacity <= 0) capacity = 1;
    ULONGLONG deadline = now_ms() + (ULONGLONG)(timeout_ms > 0 ? timeout_ms : 0);
    for (;;) {
        if (tls->plain_length > 0) {
            int n = tls->plain_length < capacity ? tls->plain_length : capacity;
            memcpy(buffer, tls->plain + tls->plain_start, n);
            tls->plain_start += n;
            tls->plain_length -= n;
            return n;
        }
        if (tls->closed) return -GLANCE_TLS_CLOSED;
        if (tls->incoming_length > 0) {
            SecBuffer buffers[4] = {{(unsigned long)tls->incoming_length, SECBUFFER_DATA, tls->incoming},
                                    {0, SECBUFFER_EMPTY, NULL}, {0, SECBUFFER_EMPTY, NULL}, {0, SECBUFFER_EMPTY, NULL}};
            SecBufferDesc desc = {SECBUFFER_VERSION, 4, buffers};
            SECURITY_STATUS status = DecryptMessage(&tls->context, &desc, 0, NULL);
            if (status == SEC_E_OK || status == SEC_I_RENEGOTIATE || status == SEC_I_CONTEXT_EXPIRED) {
                SecBuffer *data = NULL, *extra = NULL;
                for (int i = 1; i < 4; i++) {
                    if (buffers[i].BufferType == SECBUFFER_DATA) data = &buffers[i];
                    if (buffers[i].BufferType == SECBUFFER_EXTRA) extra = &buffers[i];
                }
                // The record was decrypted in place: copy the text out
                // before the next bytes move over it.
                tls->plain_start = 0;
                tls->plain_length = 0;
                if (data && data->cbBuffer > 0) {
                    memcpy(tls->plain, data->pvBuffer, data->cbBuffer);
                    tls->plain_length = (int)data->cbBuffer;
                }
                if (extra && extra->cbBuffer > 0) {
                    int n = (int)extra->cbBuffer;
                    memmove(tls->incoming, tls->incoming + tls->incoming_length - n, n);
                    tls->incoming_length = n;
                } else {
                    tls->incoming_length = 0;
                }
                if (status == SEC_I_CONTEXT_EXPIRED) {
                    // The server said goodbye; what it sent before still counts.
                    tls->closed = 1;
                    continue;
                }
                if (status == SEC_I_RENEGOTIATE) {
                    // TLS 1.3 sends messages after the handshake (tickets, key
                    // updates); SChannel takes them through the handshake call.
                    int again = handshake(tls, NULL, 0, deadline);
                    if (again != GLANCE_TLS_OK) return again == GLANCE_TLS_TIMEOUT ? 0 : -again;
                }
                continue;
            }
            if (status != SEC_E_INCOMPLETE_MESSAGE) {
                describe(tls->error, sizeof(tls->error), "a TLS record could not be read", status);
                return -GLANCE_TLS_FAILED;
            }
        }
        int got = receive_some(tls, deadline);
        if (got == 0) return 0;
        if (got < 0) {
            // The peer went away without a TLS goodbye.
            if (got == -GLANCE_TLS_CLOSED) tls->closed = 1;
            return got;
        }
    }
}

int glance_tls_write(glance_tls *tls, const unsigned char *bytes, int length, int timeout_ms) {
    if (tls->closed) return GLANCE_TLS_CLOSED;
    ULONGLONG deadline = now_ms() + (ULONGLONG)(timeout_ms > 0 ? timeout_ms : 0);
    int header = (int)tls->sizes.cbHeader, trailer = (int)tls->sizes.cbTrailer, most = (int)tls->sizes.cbMaximumMessage;
    unsigned char *record = malloc(header + most + trailer);
    if (!record) return GLANCE_TLS_FAILED;
    int done = 0, result = GLANCE_TLS_OK;
    while (done < length) {
        int n = length - done < most ? length - done : most;
        memcpy(record + header, bytes + done, n);
        SecBuffer buffers[4] = {{(unsigned long)header, SECBUFFER_STREAM_HEADER, record}, {(unsigned long)n, SECBUFFER_DATA, record + header},
                                {(unsigned long)trailer, SECBUFFER_STREAM_TRAILER, record + header + n}, {0, SECBUFFER_EMPTY, NULL}};
        SecBufferDesc desc = {SECBUFFER_VERSION, 4, buffers};
        SECURITY_STATUS status = EncryptMessage(&tls->context, 0, &desc, 0);
        if (status != SEC_E_OK) {
            describe(tls->error, sizeof(tls->error), "a TLS record could not be made", status);
            result = GLANCE_TLS_FAILED;
            break;
        }
        int total = (int)(buffers[0].cbBuffer + buffers[1].cbBuffer + buffers[2].cbBuffer);
        result = send_all(tls->socket, record, total, deadline);
        if (result != GLANCE_TLS_OK) break;
        done += n;
    }
    free(record);
    if (result == GLANCE_TLS_CLOSED) tls->closed = 1;
    return result;
}

const char *glance_tls_last_error(glance_tls *tls) { return tls->error; }

void glance_tls_close(glance_tls *tls) {
    if (!tls) return;
    if (tls->have_context && !tls->closed) {
        // One try at a goodbye (close_notify); the socket does not block.
        DWORD type = SCHANNEL_SHUTDOWN;
        SecBuffer control = {sizeof(type), SECBUFFER_TOKEN, &type};
        SecBufferDesc control_desc = {SECBUFFER_VERSION, 1, &control};
        if (ApplyControlToken(&tls->context, &control_desc) == SEC_E_OK) {
            SecBuffer out_buffer = {0, SECBUFFER_TOKEN, NULL};
            SecBufferDesc out_desc = {SECBUFFER_VERSION, 1, &out_buffer};
            DWORD out_flags = 0;
            SECURITY_STATUS status = InitializeSecurityContextW(&tls->credentials, &tls->context, NULL, request_flags, 0, 0, NULL, 0, NULL,
                                                                &out_desc, &out_flags, NULL);
            if ((status == SEC_E_OK || status == SEC_I_CONTEXT_EXPIRED) && out_buffer.pvBuffer && out_buffer.cbBuffer > 0) {
                send(tls->socket, out_buffer.pvBuffer, (int)out_buffer.cbBuffer, 0);
            }
            if (out_buffer.pvBuffer) FreeContextBuffer(out_buffer.pvBuffer);
        }
    }
    free_tls(tls);
}

#endif
