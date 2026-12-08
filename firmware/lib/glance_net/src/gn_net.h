/*
 * The board's wireless state machine (docs/wireless.md): join the network,
 * find the paired host, dial it, prove the pairing, carry the Glance packet
 * stream, and start over whenever any of that breaks. Plain C with no
 * platform calls: the radio, the sockets, the clock and the random source
 * come in through gn_net_io_t. The firmware's net.cpp implements them with
 * the ESP32's Wi-Fi and lwIP; firmware/host/netboard.c with POSIX sockets,
 * which is how this code runs against the real Swift engine on a desktop.
 *
 * Addresses are IPv4 in host order: a.b.c.d is (a << 24) | (b << 16) | (c << 8) | d.
 */
#ifndef GN_NET_H
#define GN_NET_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "gn_link.h"

#ifdef __cplusplus
extern "C" {
#endif

#define GN_SSID_MAX 32
#define GN_PASS_MAX 64
#define GN_MAX_HINTS 4
#define GN_BROADCAST 0xFFFFFFFFu

/* What pairing over USB stores on the board (NET_JOIN, docs/wireless.md). */
typedef struct {
    char ssid[GN_SSID_MAX + 1];
    char pass[GN_PASS_MAX + 1];
    uint8_t key[GN_KEY_SIZE];
    uint16_t port;                  /* the host's discovery port (UDP) */
    uint8_t n_hints;
    uint32_t hints[GN_MAX_HINTS];   /* host addresses to query directly */
    /* Where the host was last found; the first place to try. */
    uint32_t last_ip;
    uint16_t last_port;
} gn_config_t;

typedef enum {
    GN_NET_OFF = 0,        /* not set up: the radio stays off */
    GN_NET_JOINING = 1,    /* asked the radio to join the network */
    GN_NET_NO_NETWORK = 2, /* joining failed; trying again later */
    GN_NET_SEEKING = 3,    /* on the network, looking for the host */
    GN_NET_CONNECTING = 4, /* dialling the host */
    GN_NET_HANDSHAKE = 5,  /* proving the pairing */
    GN_NET_ONLINE = 6,     /* the host link is up */
    GN_NET_REJECTED = 7,   /* the host does not know this board, or the key differs */
    GN_NET_STANDBY = 8,    /* a host is talking over USB; the wireless link waits */
} gn_net_state_t;

/* Timings in milliseconds. */
#define GN_JOIN_TIMEOUT_MS 20000u
#define GN_JOIN_RETRY_MIN_MS 5000u
#define GN_JOIN_RETRY_MAX_MS 60000u
#define GN_QUERY_FAST_MS 1000u      /* first GN_QUERY_FAST_COUNT queries */
#define GN_QUERY_FAST_COUNT 5
#define GN_QUERY_SLOW_MS 3000u
#define GN_CONNECT_TIMEOUT_MS 4000u
#define GN_HANDSHAKE_TIMEOUT_MS 5000u
#define GN_SILENCE_MS 10000u        /* no record from the host: the link is dead */
#define GN_REJECTED_RETRY_MS 30000u
#define GN_SHORT_LINK_MS 5000u      /* a link that ends sooner than this backs the next round off */
#define GN_BACKOFF_MIN_MS 1000u
#define GN_BACKOFF_MAX_MS 30000u
#define GN_TX_BUFFER 2048           /* sealed bytes waiting for the socket */

typedef struct {
    void *ctx;
    /* The radio. join may be called again to retry. */
    void (*radio_join)(void *ctx, const char *ssid, const char *pass);
    void (*radio_off)(void *ctx);
    /* UDP from the board's discovery socket. */
    bool (*udp_send)(void *ctx, uint32_t ip, uint16_t port, const uint8_t *data, size_t len);
    /* TCP: one connection at a time. connect starts a non-blocking dial;
     * the platform reports the outcome with gn_net_tcp_connected/closed. */
    bool (*tcp_connect)(void *ctx, uint32_t ip, uint16_t port);
    /* Returns the bytes taken (0 when the socket is full), -1 on error. */
    int (*tcp_write)(void *ctx, const uint8_t *data, size_t len);
    void (*tcp_close)(void *ctx);
    void (*random)(void *ctx, uint8_t *out, size_t len);
    /* Glance protocol bytes from the host (docs/protocol.md stream). Called
     * from inside gn_net_tcp_data; it may answer with gn_net_send (queued,
     * flushed when gn_net_tcp_data returns) but must not call any other
     * gn_net function. */
    void (*deliver)(void *ctx, const uint8_t *data, size_t len);
    /* The state, or anything shown on the idle screen, changed. */
    void (*changed)(void *ctx);
} gn_net_io_t;

typedef struct {
    gn_net_io_t io;
    gn_config_t cfg;
    bool configured;
    uint8_t uid[GN_UID_SIZE];
    gn_net_state_t state;
    uint32_t state_ms;           /* when the state was entered */
    uint32_t now;
    bool radio_up;
    uint32_t ip;                 /* the board's address */
    int8_t rssi;                 /* set by the platform */
    bool usb_active;
    /* Joining */
    uint32_t join_retry_ms;
    /* Seeking */
    uint8_t nonce[8], prev_nonce[8];
    uint32_t last_query_ms;
    uint32_t queries;
    bool tried_last;             /* dialled cfg.last_ip in this round */
    /* The host being dialled or connected. */
    uint32_t host_ip;
    uint16_t host_port;
    bool last_dirty;             /* cfg.last_ip/last_port changed: persist them */
    /* Link */
    gn_conn_t conn;
    uint32_t last_rx_ms;
    uint32_t online_ms;          /* when the link opened */
    uint32_t backoff_ms;         /* wait before the next round (links that end at once) */
    uint8_t tx[GN_TX_BUFFER];
    size_t tx_len;
    bool in_push;                /* inside gn_net_tcp_data: gn_net_send only queues */
    gn_error_t last_error;
    /* Counters for the idle screen and logs. */
    uint32_t connects, rejects, offers, bad_offers, drops;
} gn_net_t;

/* Starts the machine. `cfg` NULL means not set up: Wi-Fi stays off. */
void gn_net_begin(gn_net_t *n, const gn_net_io_t *io, const uint8_t uid[GN_UID_SIZE], const gn_config_t *cfg,
                  uint32_t now);
/* New settings from pairing (or NULL to forget them). Starts over. */
void gn_net_configure(gn_net_t *n, const gn_config_t *cfg, uint32_t now);

/* Platform events. */
void gn_net_radio(gn_net_t *n, bool up, uint32_t ip, uint32_t now);
void gn_net_udp(gn_net_t *n, uint32_t src_ip, uint16_t src_port, const uint8_t *data, size_t len, uint32_t now);
void gn_net_tcp_connected(gn_net_t *n, uint32_t now);
/* The dial failed, or the peer closed, or the socket broke. */
void gn_net_tcp_closed(gn_net_t *n, uint32_t now);
void gn_net_tcp_data(gn_net_t *n, const uint8_t *data, size_t len, uint32_t now);
/* Call every loop: timers, retries, and flushing queued bytes. */
void gn_net_tick(gn_net_t *n, uint32_t now);

/* A host is (or no longer is) talking over USB. While it is, the wireless
 * link is closed and not dialled, so a board never has two hosts. */
void gn_net_set_usb_active(gn_net_t *n, bool active, uint32_t now);

/* Glance protocol bytes to the host. False when not online. */
bool gn_net_send(gn_net_t *n, const uint8_t *data, size_t len);
bool gn_net_online(const gn_net_t *n);

const char *gn_net_state_name(gn_net_state_t s);
/* Formats an address as a.b.c.d into out (16 bytes). */
void gn_ip_string(uint32_t ip, char out[16]);

/* ---- settings blob ----------------------------------------------------------
 * NET_JOIN's payload (docs/wireless.md, "Messages"):
 *   ssid_len:u8 ssid pass_len:u8 pass key:32 port:u16 n_hints:u8 hints:4*n
 * Returns false for anything malformed: an SSID of 0 or more than 32 bytes,
 * a password over 64 bytes or of 1 to 7 bytes (WPA2 needs 8; empty means an
 * open network), a zero port, more than 4 hints, an all-zero key. */
bool gn_parse_join(const uint8_t *payload, size_t len, gn_config_t *out);

/* NET_STATUS's payload (docs/wireless.md, "Messages"): state, whether set
 * up, signal, addresses, key id, last error, counters and the network name.
 * Never the password. `rssi` is the radio's reading (ignored while down).
 * Returns the length, at most GN_STATUS_MAX. */
#define GN_STATUS_MAX (1 + 1 + 1 + 4 + 4 + 2 + GN_KEY_ID_SIZE + 1 + 2 + 2 + 1 + GN_SSID_MAX)
size_t gn_net_write_status(const gn_net_t *n, int8_t rssi, uint8_t *out);

#ifdef __cplusplus
}
#endif

#endif
