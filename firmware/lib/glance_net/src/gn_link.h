/*
 * The wireless link's own messages (docs/wireless.md): discovery datagrams,
 * the handshake that proves both ends hold the pairing key, and the
 * encrypted records that carry the ordinary Glance packet stream
 * (docs/protocol.md) once it is done.
 *
 * Portable C99. Both roles are here: the board's is what the firmware runs;
 * the host's is the Swift engine's job in the product and exists here so
 * the C tests can make valid traffic and fuzz the board's side with it.
 */
#ifndef GN_LINK_H
#define GN_LINK_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define GN_PORT 47478 /* UDP discovery and the host's TCP listener */
/* The link's version, in HELLO1 and HELLO2. Their first six bytes (magic,
 * version, flags or status) stay the same in every version, so each side
 * reads the other's version first and says so when they differ; there is
 * no fallback. Discovery stays version 1 whatever the link's version, so a
 * board and a host of different versions still find each other. */
#define GN_VERSION 1
#define GN_DISCOVERY_VERSION 1
#define GN_KEY_SIZE 32
#define GN_UID_SIZE 6
#define GN_KEY_ID_SIZE 4
#define GN_TAG_SIZE 16

/* ---- pairing key -------------------------------------------------------- */

/* A short public fingerprint of a pairing key: HMAC(K, "glance key id"),
 * first 4 bytes. Lets a host tell whether a board holds its key. False (and
 * zeros) if the crypto library failed. */
bool gn_key_id(const uint8_t key[GN_KEY_SIZE], uint8_t out[GN_KEY_ID_SIZE]);

/* ---- discovery (UDP) -------------------------------------------------------- */

#define GN_DISC_MAGIC "GLNC"
enum { GN_DISC_QUERY = 1, GN_DISC_OFFER = 2 };
#define GN_QUERY_SIZE 24 /* magic 4, version 1, type 1, uid 6, nonce 8, key id 4 */
#define GN_OFFER_SIZE 38 /* magic 4, version 1, type 1, uid 6, nonce 8, port 2, tag 16 */

void gn_write_query(const uint8_t uid[GN_UID_SIZE], const uint8_t nonce[8], const uint8_t key_id[GN_KEY_ID_SIZE],
                    uint8_t out[GN_QUERY_SIZE]);
/* Host side: true for a well-formed query; fills uid, nonce and key id. */
bool gn_parse_query(const uint8_t *in, size_t len, uint8_t uid[GN_UID_SIZE], uint8_t nonce[8],
                    uint8_t key_id[GN_KEY_ID_SIZE]);
/* False if the crypto library failed: send nothing. */
bool gn_write_offer(const uint8_t key[GN_KEY_SIZE], const uint8_t uid[GN_UID_SIZE], const uint8_t nonce[8],
                    uint16_t port, uint8_t out[GN_OFFER_SIZE]);
/* Board side: true when the offer answers this board's query with this
 * nonce and carries a tag made with this key; fills the host's TCP port. */
bool gn_check_offer(const uint8_t *in, size_t len, const uint8_t key[GN_KEY_SIZE], const uint8_t uid[GN_UID_SIZE],
                    const uint8_t nonce[8], uint16_t *port);

/* ---- handshake (TCP) ------------------------------------------------------- */

#define GN_LINK_MAGIC "GLNK"
#define GN_HELLO1_SIZE 32 /* board: magic 4, version 1, flags 1, uid 6, key id 4, nonce 16 */
#define GN_HELLO2_SIZE 38 /* host: magic 4, version 1, status 1, nonce 16, tag 16 */
#define GN_FINISH_SIZE 16 /* board: tag 16 */
/* In every version, HELLO1 and HELLO2 begin with the magic and the
 * version. Each side reads these 6 bytes first and goes no further on a
 * version it does not speak: there is no fallback to an older version. A
 * host answers a board of another version with GN_STATUS_VERSION in a
 * 38-byte HELLO2 of this layout (its own version, 32 zero bytes). */
#define GN_HEADER_SIZE 6
enum { GN_STATUS_OK = 0, GN_STATUS_UNKNOWN_BOARD = 1, GN_STATUS_REFUSED = 2, GN_STATUS_VERSION = 3 };

/* ---- records ------------------------------------------------------------- */

/* A record: len:u16 LE | ciphertext (len bytes) | tag:16. 1 <= len <= max. */
#define GN_RECORD_MAX 4096
#define GN_RECORD_OVERHEAD (2 + GN_TAG_SIZE)

typedef enum {
    GN_ROLE_BOARD = 0,
    GN_ROLE_HOST = 1,
} gn_role_t;

typedef enum {
    GN_CONN_IDLE = 0,
    GN_CONN_HELLO,     /* board: HELLO1 sent, waiting for HELLO2. host: waiting for HELLO1 */
    GN_CONN_FINISH,    /* host: HELLO2 sent, waiting for FINISH */
    GN_CONN_OPEN,      /* records flow */
    GN_CONN_FAILED,    /* closed for good; see `error` */
} gn_conn_state_t;

typedef enum {
    GN_ERR_NONE = 0,
    GN_ERR_PROTOCOL,      /* malformed handshake message */
    GN_ERR_UNKNOWN_BOARD, /* host says it does not know this board */
    GN_ERR_REFUSED,       /* host refused (busy, rate limit) */
    GN_ERR_AUTH,          /* a tag did not verify: wrong key, or tampering */
    GN_ERR_RECORD,        /* a record failed: bad length or tag */
    GN_ERR_CRYPTO,        /* the crypto library failed (out of memory) */
    GN_ERR_VERSION,       /* the other end speaks another version of this protocol */
} gn_error_t;

/* Host: look up the pairing key of a board. Return false if unknown. */
typedef bool (*gn_key_lookup_t)(void *ctx, const uint8_t uid[GN_UID_SIZE], uint8_t key[GN_KEY_SIZE]);

typedef struct {
    gn_role_t role;
    gn_conn_state_t state;
    gn_error_t error;
    uint8_t uid[GN_UID_SIZE];
    uint8_t peer_version;        /* the version the peer sent */
    uint8_t key[GN_KEY_SIZE];
    uint8_t confirm[32];         /* kc */
    uint8_t send_key[32], recv_key[32];
    uint64_t send_seq, recv_seq;
    uint8_t hello1[GN_HELLO1_SIZE];
    uint8_t hello2[GN_HELLO2_SIZE];
    /* Receive buffer: handshake messages, then one record at a time. */
    uint8_t rx[GN_RECORD_MAX + GN_RECORD_OVERHEAD];
    size_t rx_len;
    uint32_t records_in, records_out;
} gn_conn_t;

/* Writes bytes to the peer (the TCP socket). */
typedef void (*gn_write_t)(void *ctx, const uint8_t *data, size_t len);
/* Plaintext that arrived in a verified record. */
typedef void (*gn_deliver_t)(void *ctx, const uint8_t *data, size_t len);

typedef struct {
    void *ctx;
    gn_write_t write;
    gn_deliver_t deliver;
    gn_key_lookup_t lookup; /* host role only */
} gn_conn_io_t;

/* Board: starts a connection and writes HELLO1. `nonce` must be 16 fresh
 * random bytes. */
void gn_conn_board_start(gn_conn_t *c, const uint8_t key[GN_KEY_SIZE], const uint8_t uid[GN_UID_SIZE],
                         const uint8_t nonce[16], const gn_conn_io_t *io);
/* Host: waits for HELLO1. `nonce` must be 16 fresh random bytes; it goes
 * into HELLO2. */
void gn_conn_host_start(gn_conn_t *c, const uint8_t nonce[16]);

/* Feeds bytes from the peer. Writes handshake replies and delivers
 * plaintext through `io`. Returns false once the connection has failed
 * (then close the socket); `c->error` says why. */
bool gn_conn_push(gn_conn_t *c, const uint8_t *data, size_t len, const gn_conn_io_t *io);

/* Seals `len` plaintext bytes into records and writes them. Only when
 * open; false (and the connection failed) if sealing failed. */
bool gn_conn_send(gn_conn_t *c, const uint8_t *data, size_t len, const gn_conn_io_t *io);

/* Wipes keys. */
void gn_conn_wipe(gn_conn_t *c);

const char *gn_error_name(gn_error_t e);

#ifdef __cplusplus
}
#endif

#endif
