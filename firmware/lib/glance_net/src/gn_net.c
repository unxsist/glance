/* See gn_net.h and docs/wireless.md. */
#include "gn_net.h"

#include <stdio.h>
#include <string.h>

#include "gn_crypto.h"

static void enter(gn_net_t *n, gn_net_state_t s) {
    n->state = s;
    n->state_ms = n->now;
    if (n->io.changed) n->io.changed(n->io.ctx);
}

static uint32_t since(const gn_net_t *n, uint32_t t) { return n->now - t; }

/* ---- the TCP link ------------------------------------------------------- */

static void conn_write(void *ctx, const uint8_t *data, size_t len) {
    gn_net_t *n = (gn_net_t *)ctx;
    if (n->tx_len + len > sizeof n->tx) {
        /* The host stopped reading; the link is dead. Dropped in flush. */
        n->tx_len = sizeof n->tx + 1;
        return;
    }
    memcpy(n->tx + n->tx_len, data, len);
    n->tx_len += len;
}

static void conn_deliver(void *ctx, const uint8_t *data, size_t len) {
    gn_net_t *n = (gn_net_t *)ctx;
    n->last_rx_ms = n->now;
    if (n->io.deliver) n->io.deliver(n->io.ctx, data, len);
}

static gn_conn_io_t conn_io(gn_net_t *n) {
    gn_conn_io_t io = {n, conn_write, conn_deliver, NULL};
    return io;
}

/* A link that ends in the handshake or soon after opening (a host that
 * closes at once: busy, refusing a second link, backing off) makes the next
 * round wait, doubling up to GN_BACKOFF_MAX_MS; a link that lasted resets it. */
static void note_link_end(gn_net_t *n) {
    bool lasted = n->state == GN_NET_ONLINE && since(n, n->online_ms) >= GN_SHORT_LINK_MS;
    if (n->state != GN_NET_HANDSHAKE && n->state != GN_NET_ONLINE) return;
    if (lasted) n->backoff_ms = 0;
    else n->backoff_ms = n->backoff_ms ? (n->backoff_ms * 2 > GN_BACKOFF_MAX_MS ? GN_BACKOFF_MAX_MS : n->backoff_ms * 2)
                                       : GN_BACKOFF_MIN_MS;
}

static void drop_tcp(gn_net_t *n) {
    if (n->state == GN_NET_CONNECTING || n->state == GN_NET_HANDSHAKE || n->state == GN_NET_ONLINE) {
        n->io.tcp_close(n->io.ctx);
    }
    gn_conn_wipe(&n->conn);
    n->tx_len = 0;
}

static void new_nonce(gn_net_t *n) {
    memcpy(n->prev_nonce, n->nonce, sizeof n->nonce);
    n->io.random(n->io.ctx, n->nonce, sizeof n->nonce);
}

/* `fresh`: a new round, which first dials where the host was last time.
 * After that dial failed, the round goes on with discovery instead. */
static void start_seeking(gn_net_t *n, bool fresh) {
    n->queries = 0;
    n->last_query_ms = n->now - GN_QUERY_SLOW_MS; /* query at once */
    if (fresh) n->tried_last = false;
    enter(n, GN_NET_SEEKING);
}

static void dial(gn_net_t *n, uint32_t ip, uint16_t port) {
    n->host_ip = ip;
    n->host_port = port;
    if (!n->io.tcp_connect(n->io.ctx, ip, port)) {
        enter(n, GN_NET_SEEKING);
        return;
    }
    enter(n, GN_NET_CONNECTING);
}

/* Back to looking for the host (or to waiting, when USB or the radio say so). */
static void link_lost(gn_net_t *n, bool count_drop) {
    note_link_end(n);
    drop_tcp(n);
    if (count_drop) n->drops++;
    if (!n->configured) {
        enter(n, GN_NET_OFF);
    } else if (!n->radio_up) {
        enter(n, GN_NET_JOINING);
    } else if (n->usb_active) {
        enter(n, GN_NET_STANDBY);
    } else {
        start_seeking(n, true);
    }
}

static void flush(gn_net_t *n) {
    if (n->tx_len > sizeof n->tx) {
        link_lost(n, true);
        return;
    }
    size_t off = 0;
    while (off < n->tx_len) {
        int w = n->io.tcp_write(n->io.ctx, n->tx + off, n->tx_len - off);
        if (w < 0) {
            n->tx_len = 0;
            link_lost(n, true);
            return;
        }
        if (w == 0) break;
        off += (size_t)w;
    }
    if (off) {
        memmove(n->tx, n->tx + off, n->tx_len - off);
        n->tx_len -= off;
    }
}

/* ---- joining ---------------------------------------------------------------- */

static void join(gn_net_t *n) {
    n->io.radio_join(n->io.ctx, n->cfg.ssid, n->cfg.pass);
    enter(n, GN_NET_JOINING);
}

void gn_net_begin(gn_net_t *n, const gn_net_io_t *io, const uint8_t uid[GN_UID_SIZE], const gn_config_t *cfg,
                  uint32_t now) {
    memset(n, 0, sizeof *n);
    n->io = *io;
    n->now = now;
    memcpy(n->uid, uid, GN_UID_SIZE);
    n->rssi = 0;
    gn_net_configure(n, cfg, now);
}

void gn_net_configure(gn_net_t *n, const gn_config_t *cfg, uint32_t now) {
    n->now = now;
    drop_tcp(n);
    n->join_retry_ms = GN_JOIN_RETRY_MIN_MS;
    n->backoff_ms = 0;
    if (!cfg) {
        bool was = n->configured;
        gn_wipe(&n->cfg, sizeof n->cfg);
        n->configured = false;
        n->radio_up = false;
        n->ip = 0;
        if (was) n->io.radio_off(n->io.ctx);
        enter(n, GN_NET_OFF);
        return;
    }
    n->cfg = *cfg;
    n->configured = true;
    n->io.random(n->io.ctx, n->nonce, sizeof n->nonce);
    memcpy(n->prev_nonce, n->nonce, sizeof n->nonce);
    join(n);
}

void gn_net_radio(gn_net_t *n, bool up, uint32_t ip, uint32_t now) {
    n->now = now;
    if (!n->configured) return;
    if (up && (!n->radio_up || ip != n->ip)) {
        bool moved = n->radio_up && ip != n->ip;
        n->radio_up = true;
        n->ip = ip;
        n->join_retry_ms = GN_JOIN_RETRY_MIN_MS;
        if (moved || n->state == GN_NET_JOINING || n->state == GN_NET_NO_NETWORK) link_lost(n, false);
        else if (n->io.changed) n->io.changed(n->io.ctx);
    } else if (!up && n->radio_up) {
        n->radio_up = false;
        n->ip = 0;
        link_lost(n, n->state == GN_NET_ONLINE);
    }
}

/* ---- discovery -------------------------------------------------------------- */

static void send_queries(gn_net_t *n) {
    if (n->queries % 3 == 0) new_nonce(n);
    n->queries++;
    n->last_query_ms = n->now;
    uint8_t q[GN_QUERY_SIZE], kid[GN_KEY_ID_SIZE];
    if (!gn_key_id(n->cfg.key, kid)) return; /* out of memory: try next time */
    gn_write_query(n->uid, n->nonce, kid, q);
    uint16_t port = n->cfg.port ? n->cfg.port : GN_PORT;
    n->io.udp_send(n->io.ctx, GN_BROADCAST, port, q, sizeof q);
    for (uint8_t i = 0; i < n->cfg.n_hints && i < GN_MAX_HINTS; i++) {
        if (n->cfg.hints[i]) n->io.udp_send(n->io.ctx, n->cfg.hints[i], port, q, sizeof q);
    }
    if (n->cfg.last_ip) n->io.udp_send(n->io.ctx, n->cfg.last_ip, port, q, sizeof q);
}

void gn_net_udp(gn_net_t *n, uint32_t src_ip, uint16_t src_port, const uint8_t *data, size_t len, uint32_t now) {
    (void)src_port;
    n->now = now;
    if (n->state != GN_NET_SEEKING) return;
    uint16_t port;
    if (!gn_check_offer(data, len, n->cfg.key, n->uid, n->nonce, &port) &&
        !gn_check_offer(data, len, n->cfg.key, n->uid, n->prev_nonce, &port)) {
        n->bad_offers++;
        return;
    }
    n->offers++;
    dial(n, src_ip, port);
}

/* ---- TCP events -------------------------------------------------------------- */

void gn_net_tcp_connected(gn_net_t *n, uint32_t now) {
    n->now = now;
    if (n->state != GN_NET_CONNECTING) return;
    uint8_t nonce[16];
    n->io.random(n->io.ctx, nonce, sizeof nonce);
    gn_conn_io_t io = conn_io(n);
    n->tx_len = 0;
    gn_conn_board_start(&n->conn, n->cfg.key, n->uid, nonce, &io);
    enter(n, GN_NET_HANDSHAKE);
    if (n->conn.state == GN_CONN_FAILED) {
        n->last_error = n->conn.error;
        link_lost(n, false);
        return;
    }
    flush(n);
}

void gn_net_tcp_closed(gn_net_t *n, uint32_t now) {
    n->now = now;
    if (n->state != GN_NET_CONNECTING && n->state != GN_NET_HANDSHAKE && n->state != GN_NET_ONLINE) return;
    bool online = n->state == GN_NET_ONLINE;
    bool dialling = n->state == GN_NET_CONNECTING;
    note_link_end(n);
    /* The platform's socket is gone already; do not close it twice. */
    gn_conn_wipe(&n->conn);
    n->tx_len = 0;
    if (online) n->drops++;
    if (!n->configured) enter(n, GN_NET_OFF);
    else if (!n->radio_up) enter(n, GN_NET_JOINING);
    else if (n->usb_active) enter(n, GN_NET_STANDBY);
    else start_seeking(n, !dialling);
}

void gn_net_tcp_data(gn_net_t *n, const uint8_t *data, size_t len, uint32_t now) {
    n->now = now;
    if (n->state != GN_NET_HANDSHAKE && n->state != GN_NET_ONLINE) return;
    gn_conn_io_t io = conn_io(n);
    n->in_push = true;
    bool ok = gn_conn_push(&n->conn, data, len, &io);
    n->in_push = false;
    if (!ok) {
        n->last_error = n->conn.error;
        if (n->conn.error == GN_ERR_UNKNOWN_BOARD || n->conn.error == GN_ERR_AUTH || n->conn.error == GN_ERR_VERSION) {
            /* This host does not hold our key, or speaks another version
             * of the protocol. Not worth hammering. */
            drop_tcp(n);
            n->rejects++;
            enter(n, GN_NET_REJECTED);
            return;
        }
        link_lost(n, n->state == GN_NET_ONLINE);
        return;
    }
    if (n->state == GN_NET_HANDSHAKE && n->conn.state == GN_CONN_OPEN) {
        n->connects++;
        n->last_rx_ms = n->now;
        n->online_ms = n->now;
        n->last_error = GN_ERR_NONE;
        if (n->cfg.last_ip != n->host_ip || n->cfg.last_port != n->host_port) {
            n->cfg.last_ip = n->host_ip;
            n->cfg.last_port = n->host_port;
            n->last_dirty = true;
        }
        enter(n, GN_NET_ONLINE);
    }
    flush(n);
}

void gn_net_set_usb_active(gn_net_t *n, bool active, uint32_t now) {
    n->now = now;
    if (active == n->usb_active) return;
    n->usb_active = active;
    if (!n->configured || !n->radio_up) return;
    if (active) {
        if (n->state != GN_NET_JOINING && n->state != GN_NET_NO_NETWORK) {
            drop_tcp(n);
            enter(n, GN_NET_STANDBY);
        }
    } else if (n->state == GN_NET_STANDBY) {
        start_seeking(n, true);
    }
}

bool gn_net_send(gn_net_t *n, const uint8_t *data, size_t len) {
    if (n->state != GN_NET_ONLINE) return false;
    gn_conn_io_t io = conn_io(n);
    if (!gn_conn_send(&n->conn, data, len, &io)) {
        /* Sealing failed: the connection is unusable. Inside a push,
         * gn_conn_push sees the failure and gn_net_tcp_data drops it. */
        if (!n->in_push && n->conn.state == GN_CONN_FAILED) {
            n->last_error = n->conn.error;
            link_lost(n, true);
        }
        return false;
    }
    if (!n->in_push) flush(n);
    return true;
}

bool gn_net_online(const gn_net_t *n) { return n->state == GN_NET_ONLINE; }

/* ---- timers ------------------------------------------------------------------ */

void gn_net_tick(gn_net_t *n, uint32_t now) {
    n->now = now;
    switch (n->state) {
    case GN_NET_OFF:
    case GN_NET_STANDBY:
        break;
    case GN_NET_JOINING:
        if (since(n, n->state_ms) >= GN_JOIN_TIMEOUT_MS) enter(n, GN_NET_NO_NETWORK);
        break;
    case GN_NET_NO_NETWORK:
        if (since(n, n->state_ms) >= n->join_retry_ms) {
            n->join_retry_ms = n->join_retry_ms * 2 > GN_JOIN_RETRY_MAX_MS ? GN_JOIN_RETRY_MAX_MS : n->join_retry_ms * 2;
            join(n);
        }
        break;
    case GN_NET_SEEKING:
        if (since(n, n->state_ms) < n->backoff_ms) break;
        if (!n->tried_last && n->cfg.last_ip && n->cfg.last_port) {
            /* Fast path: where the host was last time. */
            n->tried_last = true;
            dial(n, n->cfg.last_ip, n->cfg.last_port);
            break;
        }
        if (since(n, n->last_query_ms) >= (n->queries < GN_QUERY_FAST_COUNT ? GN_QUERY_FAST_MS : GN_QUERY_SLOW_MS))
            send_queries(n);
        break;
    case GN_NET_CONNECTING:
        if (since(n, n->state_ms) >= GN_CONNECT_TIMEOUT_MS) {
            n->io.tcp_close(n->io.ctx);
            n->state = GN_NET_SEEKING; /* drop_tcp must not close again */
            n->state_ms = n->now;
            if (n->io.changed) n->io.changed(n->io.ctx);
        }
        break;
    case GN_NET_HANDSHAKE:
        if (since(n, n->state_ms) >= GN_HANDSHAKE_TIMEOUT_MS) link_lost(n, false);
        else flush(n);
        break;
    case GN_NET_ONLINE:
        if (since(n, n->last_rx_ms) >= GN_SILENCE_MS) link_lost(n, true);
        else flush(n);
        break;
    case GN_NET_REJECTED:
        if (since(n, n->state_ms) >= GN_REJECTED_RETRY_MS) start_seeking(n, true);
        break;
    }
}

/* ---- names and parsing ------------------------------------------------------- */

const char *gn_net_state_name(gn_net_state_t s) {
    switch (s) {
    case GN_NET_OFF: return "off";
    case GN_NET_JOINING: return "joining";
    case GN_NET_NO_NETWORK: return "no network";
    case GN_NET_SEEKING: return "looking for host";
    case GN_NET_CONNECTING: return "connecting";
    case GN_NET_HANDSHAKE: return "pairing check";
    case GN_NET_ONLINE: return "online";
    case GN_NET_REJECTED: return "host rejected board";
    case GN_NET_STANDBY: return "standby (usb)";
    }
    return "?";
}

void gn_ip_string(uint32_t ip, char out[16]) {
    snprintf(out, 16, "%u.%u.%u.%u", (unsigned)(ip >> 24), (unsigned)((ip >> 16) & 0xFF), (unsigned)((ip >> 8) & 0xFF),
             (unsigned)(ip & 0xFF));
}

bool gn_parse_join(const uint8_t *p, size_t len, gn_config_t *out) {
    gn_config_t c;
    memset(&c, 0, sizeof c);
    size_t i = 0;
    if (i + 1 > len) return false;
    size_t ssid_len = p[i++];
    if (ssid_len == 0 || ssid_len > GN_SSID_MAX || i + ssid_len > len) return false;
    memcpy(c.ssid, p + i, ssid_len);
    i += ssid_len;
    if (i + 1 > len) return false;
    size_t pass_len = p[i++];
    if (pass_len > GN_PASS_MAX || (pass_len > 0 && pass_len < 8) || i + pass_len > len) return false;
    memcpy(c.pass, p + i, pass_len);
    i += pass_len;
    if (memchr(c.ssid, 0, ssid_len) || memchr(c.pass, 0, pass_len)) return false;
    if (i + GN_KEY_SIZE + 3 > len) return false;
    memcpy(c.key, p + i, GN_KEY_SIZE);
    i += GN_KEY_SIZE;
    uint8_t any = 0;
    for (int k = 0; k < GN_KEY_SIZE; k++) any |= c.key[k];
    if (!any) return false;
    c.port = (uint16_t)(p[i] | (p[i + 1] << 8));
    i += 2;
    if (c.port == 0) return false;
    c.n_hints = p[i++];
    if (c.n_hints > GN_MAX_HINTS || i + 4u * c.n_hints > len) return false;
    for (uint8_t h = 0; h < c.n_hints; h++, i += 4) {
        c.hints[h] = ((uint32_t)p[i] << 24) | ((uint32_t)p[i + 1] << 16) | ((uint32_t)p[i + 2] << 8) | p[i + 3];
    }
    *out = c;
    gn_wipe(&c, sizeof c);
    return true;
}

static uint8_t *put_ip(uint8_t *o, uint32_t ip) {
    o[0] = (uint8_t)(ip >> 24);
    o[1] = (uint8_t)(ip >> 16);
    o[2] = (uint8_t)(ip >> 8);
    o[3] = (uint8_t)ip;
    return o + 4;
}

static uint8_t *put16(uint8_t *o, uint32_t v) {
    if (v > 0xFFFF) v = 0xFFFF;
    o[0] = (uint8_t)v;
    o[1] = (uint8_t)(v >> 8);
    return o + 2;
}

size_t gn_net_write_status(const gn_net_t *n, int8_t rssi, uint8_t *out) {
    uint8_t *o = out;
    bool linked = n->state == GN_NET_CONNECTING || n->state == GN_NET_HANDSHAKE || n->state == GN_NET_ONLINE;
    *o++ = (uint8_t)n->state;
    *o++ = n->configured ? 1 : 0;
    *o++ = (uint8_t)(n->radio_up ? rssi : 0);
    o = put_ip(o, n->radio_up ? n->ip : 0);
    o = put_ip(o, linked ? n->host_ip : 0);
    o = put16(o, linked ? n->host_port : 0);
    if (n->configured) gn_key_id(n->cfg.key, o);
    else memset(o, 0, GN_KEY_ID_SIZE);
    o += GN_KEY_ID_SIZE;
    *o++ = (uint8_t)n->last_error;
    o = put16(o, n->connects);
    o = put16(o, n->drops);
    size_t len = n->configured ? strlen(n->cfg.ssid) : 0;
    *o++ = (uint8_t)len;
    memcpy(o, n->cfg.ssid, len);
    o += len;
    return (size_t)(o - out);
}
