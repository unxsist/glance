/* See gn_link.h and docs/wireless.md ("How it works"). */
#include "gn_link.h"

#include <string.h>

#include "gn_crypto.h"

static const char kKeyIdLabel[] = "glance key id";
static const char kOfferLabel[] = "glance offer";
static const char kInfoLabel[] = "glance wifi v1";
static const char kHostLabel[] = "host";
static const char kBoardLabel[] = "board";

static void wr16(uint8_t *p, uint16_t v) {
    p[0] = (uint8_t)v;
    p[1] = (uint8_t)(v >> 8);
}
static uint16_t rd16(const uint8_t *p) { return (uint16_t)(p[0] | (p[1] << 8)); }

bool gn_key_id(const uint8_t key[GN_KEY_SIZE], uint8_t out[GN_KEY_ID_SIZE]) {
    uint8_t mac[32];
    bool ok = gn_hmac(key, GN_KEY_SIZE, (const uint8_t *)kKeyIdLabel, sizeof kKeyIdLabel - 1, mac);
    memcpy(out, mac, GN_KEY_ID_SIZE);
    return ok;
}

/* ---- discovery ------------------------------------------------------------ */

void gn_write_query(const uint8_t uid[GN_UID_SIZE], const uint8_t nonce[8], const uint8_t key_id[GN_KEY_ID_SIZE],
                    uint8_t out[GN_QUERY_SIZE]) {
    memcpy(out, GN_DISC_MAGIC, 4);
    out[4] = GN_DISCOVERY_VERSION;
    out[5] = GN_DISC_QUERY;
    memcpy(out + 6, uid, GN_UID_SIZE);
    memcpy(out + 12, nonce, 8);
    memcpy(out + 20, key_id, GN_KEY_ID_SIZE);
}

bool gn_parse_query(const uint8_t *in, size_t len, uint8_t uid[GN_UID_SIZE], uint8_t nonce[8],
                    uint8_t key_id[GN_KEY_ID_SIZE]) {
    if (len < GN_QUERY_SIZE || memcmp(in, GN_DISC_MAGIC, 4) != 0 || in[4] != GN_DISCOVERY_VERSION || in[5] != GN_DISC_QUERY)
        return false;
    memcpy(uid, in + 6, GN_UID_SIZE);
    memcpy(nonce, in + 12, 8);
    memcpy(key_id, in + 20, GN_KEY_ID_SIZE);
    return true;
}

static bool offer_tag(const uint8_t key[GN_KEY_SIZE], const uint8_t *offer, uint8_t tag[GN_TAG_SIZE]) {
    gn_hmac_t h;
    uint8_t mac[32];
    gn_hmac_init(&h, key, GN_KEY_SIZE);
    gn_hmac_update(&h, (const uint8_t *)kOfferLabel, sizeof kOfferLabel - 1);
    gn_hmac_update(&h, offer, GN_OFFER_SIZE - GN_TAG_SIZE);
    bool ok = gn_hmac_final(&h, mac);
    memcpy(tag, mac, GN_TAG_SIZE);
    return ok;
}

bool gn_write_offer(const uint8_t key[GN_KEY_SIZE], const uint8_t uid[GN_UID_SIZE], const uint8_t nonce[8],
                    uint16_t port, uint8_t out[GN_OFFER_SIZE]) {
    memcpy(out, GN_DISC_MAGIC, 4);
    out[4] = GN_DISCOVERY_VERSION;
    out[5] = GN_DISC_OFFER;
    memcpy(out + 6, uid, GN_UID_SIZE);
    memcpy(out + 12, nonce, 8);
    wr16(out + 20, port);
    return offer_tag(key, out, out + 22);
}

bool gn_check_offer(const uint8_t *in, size_t len, const uint8_t key[GN_KEY_SIZE], const uint8_t uid[GN_UID_SIZE],
                    const uint8_t nonce[8], uint16_t *port) {
    if (len != GN_OFFER_SIZE || memcmp(in, GN_DISC_MAGIC, 4) != 0 || in[4] != GN_DISCOVERY_VERSION || in[5] != GN_DISC_OFFER)
        return false;
    if (memcmp(in + 6, uid, GN_UID_SIZE) != 0 || memcmp(in + 12, nonce, 8) != 0) return false;
    uint8_t tag[GN_TAG_SIZE];
    if (!offer_tag(key, in, tag) || !gn_ct_equal(tag, in + 22, GN_TAG_SIZE)) return false;
    uint16_t p = rd16(in + 20);
    if (p == 0) return false;
    *port = p;
    return true;
}

/* ---- handshake ------------------------------------------------------------ */

/* Session keys from the pairing key and both nonces: kc to confirm the
 * handshake, then one key per direction. */
static bool derive(gn_conn_t *c, const uint8_t nb[16], const uint8_t nh[16]) {
    uint8_t salt[32], prk[32], okm[96], info[sizeof kInfoLabel - 1 + GN_UID_SIZE];
    memcpy(salt, nb, 16);
    memcpy(salt + 16, nh, 16);
    memcpy(info, kInfoLabel, sizeof kInfoLabel - 1);
    memcpy(info + sizeof kInfoLabel - 1, c->uid, GN_UID_SIZE);
    bool ok = gn_hkdf_extract(salt, sizeof salt, c->key, GN_KEY_SIZE, prk) &&
              gn_hkdf_expand(prk, info, sizeof info, okm, sizeof okm);
    if (ok) {
        memcpy(c->confirm, okm, 32);
        const uint8_t *b2h = okm + 32, *h2b = okm + 64;
        memcpy(c->send_key, c->role == GN_ROLE_BOARD ? b2h : h2b, 32);
        memcpy(c->recv_key, c->role == GN_ROLE_BOARD ? h2b : b2h, 32);
    }
    c->send_seq = c->recv_seq = 0;
    gn_wipe(prk, sizeof prk);
    gn_wipe(okm, sizeof okm);
    return ok;
}

/* tagH covers HELLO1 and HELLO2 up to the tag; tagB covers both whole. */
static bool confirm_tag(const gn_conn_t *c, bool host, uint8_t tag[GN_TAG_SIZE]) {
    gn_hmac_t h;
    uint8_t mac[32];
    gn_hmac_init(&h, c->confirm, 32);
    if (host) {
        gn_hmac_update(&h, (const uint8_t *)kHostLabel, sizeof kHostLabel - 1);
        gn_hmac_update(&h, c->hello1, GN_HELLO1_SIZE);
        gn_hmac_update(&h, c->hello2, GN_HELLO2_SIZE - GN_TAG_SIZE);
    } else {
        gn_hmac_update(&h, (const uint8_t *)kBoardLabel, sizeof kBoardLabel - 1);
        gn_hmac_update(&h, c->hello1, GN_HELLO1_SIZE);
        gn_hmac_update(&h, c->hello2, GN_HELLO2_SIZE);
    }
    bool ok = gn_hmac_final(&h, mac);
    memcpy(tag, mac, GN_TAG_SIZE);
    gn_wipe(mac, sizeof mac);
    return ok;
}

static bool fail(gn_conn_t *c, gn_error_t e) {
    c->state = GN_CONN_FAILED;
    c->error = e;
    gn_wipe(c->key, sizeof c->key);
    gn_wipe(c->confirm, sizeof c->confirm);
    gn_wipe(c->send_key, sizeof c->send_key);
    gn_wipe(c->recv_key, sizeof c->recv_key);
    c->rx_len = 0;
    return false;
}

void gn_conn_board_start(gn_conn_t *c, const uint8_t key[GN_KEY_SIZE], const uint8_t uid[GN_UID_SIZE],
                         const uint8_t nonce[16], const gn_conn_io_t *io) {
    memset(c, 0, sizeof *c);
    c->role = GN_ROLE_BOARD;
    memcpy(c->key, key, GN_KEY_SIZE);
    memcpy(c->uid, uid, GN_UID_SIZE);
    uint8_t *h = c->hello1;
    memcpy(h, GN_LINK_MAGIC, 4);
    h[4] = GN_VERSION;
    h[5] = 0;
    memcpy(h + 6, uid, GN_UID_SIZE);
    if (!gn_key_id(key, h + 12)) {
        fail(c, GN_ERR_CRYPTO);
        return;
    }
    memcpy(h + 16, nonce, 16);
    c->state = GN_CONN_HELLO;
    io->write(io->ctx, h, GN_HELLO1_SIZE);
}

void gn_conn_host_start(gn_conn_t *c, const uint8_t nonce[16]) {
    memset(c, 0, sizeof *c);
    c->role = GN_ROLE_HOST;
    memcpy(c->hello2 + 6, nonce, 16);
    c->state = GN_CONN_HELLO;
}

static void nonce_for(uint64_t seq, uint8_t nonce[12]) {
    memset(nonce, 0, 4);
    for (int i = 0; i < 8; i++) nonce[4 + i] = (uint8_t)(seq >> (8 * i));
}

/* Both roles: the first 6 bytes of HELLO1 or HELLO2 are in rx. False once
 * failed (not Glance, or a version this end does not speak). */
static bool check_header(gn_conn_t *c, const gn_conn_io_t *io) {
    const uint8_t *m = c->rx;
    if (memcmp(m, GN_LINK_MAGIC, 4) != 0) return fail(c, GN_ERR_PROTOCOL);
    c->peer_version = m[4];
    bool other = m[4] != GN_VERSION || (c->role == GN_ROLE_BOARD && m[5] == GN_STATUS_VERSION);
    if (!other) return true;
    if (c->role == GN_ROLE_HOST) {
        /* Say which version this host speaks, so the board can tell which
         * side needs an update. Unauthenticated, like "unknown board". */
        uint8_t h[GN_HELLO2_SIZE] = {0};
        memcpy(h, GN_LINK_MAGIC, 4);
        h[4] = GN_VERSION;
        h[5] = GN_STATUS_VERSION;
        io->write(io->ctx, h, sizeof h);
    }
    return fail(c, GN_ERR_VERSION);
}

/* Board: HELLO2 arrived whole in rx. */
static bool board_got_hello2(gn_conn_t *c, const gn_conn_io_t *io) {
    const uint8_t *m = c->rx;
    if (m[5] == GN_STATUS_UNKNOWN_BOARD) return fail(c, GN_ERR_UNKNOWN_BOARD);
    if (m[5] != GN_STATUS_OK) return fail(c, GN_ERR_REFUSED);
    memcpy(c->hello2, m, GN_HELLO2_SIZE);
    if (!derive(c, c->hello1 + 16, c->hello2 + 6)) return fail(c, GN_ERR_CRYPTO);
    uint8_t want[GN_TAG_SIZE];
    if (!confirm_tag(c, true, want)) return fail(c, GN_ERR_CRYPTO);
    if (!gn_ct_equal(want, c->hello2 + 22, GN_TAG_SIZE)) return fail(c, GN_ERR_AUTH);
    uint8_t finish[GN_FINISH_SIZE];
    if (!confirm_tag(c, false, finish)) return fail(c, GN_ERR_CRYPTO);
    c->state = GN_CONN_OPEN;
    io->write(io->ctx, finish, sizeof finish);
    return true;
}

/* Host: HELLO1 arrived whole in rx. */
static bool host_got_hello1(gn_conn_t *c, const gn_conn_io_t *io) {
    const uint8_t *m = c->rx;
    memcpy(c->hello1, m, GN_HELLO1_SIZE);
    memcpy(c->uid, m + 6, GN_UID_SIZE);
    uint8_t *h = c->hello2;
    memcpy(h, GN_LINK_MAGIC, 4);
    h[4] = GN_VERSION;
    uint8_t key_id[GN_KEY_ID_SIZE];
    bool known = io->lookup && io->lookup(io->ctx, c->uid, c->key) && gn_key_id(c->key, key_id);
    if (!known || !gn_ct_equal(key_id, m + 12, GN_KEY_ID_SIZE)) {
        /* Unknown board, or one paired with another key: say so, no tag. */
        h[5] = GN_STATUS_UNKNOWN_BOARD;
        memset(h + 22, 0, GN_TAG_SIZE);
        io->write(io->ctx, h, GN_HELLO2_SIZE);
        return fail(c, GN_ERR_UNKNOWN_BOARD);
    }
    h[5] = GN_STATUS_OK;
    if (!derive(c, c->hello1 + 16, h + 6) || !confirm_tag(c, true, h + 22)) return fail(c, GN_ERR_CRYPTO);
    c->state = GN_CONN_FINISH;
    io->write(io->ctx, h, GN_HELLO2_SIZE);
    return true;
}

static bool host_got_finish(gn_conn_t *c) {
    uint8_t want[GN_TAG_SIZE];
    if (!confirm_tag(c, false, want)) return fail(c, GN_ERR_CRYPTO);
    if (!gn_ct_equal(want, c->rx, GN_TAG_SIZE)) return fail(c, GN_ERR_AUTH);
    c->state = GN_CONN_OPEN;
    return true;
}

/* A whole record is in rx: verify, decrypt in place, deliver. */
static bool open_record(gn_conn_t *c, size_t len, const gn_conn_io_t *io) {
    uint8_t nonce[12];
    nonce_for(c->recv_seq, nonce);
    if (!gn_aead_open(c->recv_key, nonce, c->rx, 2, c->rx + 2, len, c->rx + 2 + len)) return fail(c, GN_ERR_RECORD);
    c->recv_seq++;
    c->records_in++;
    if (io->deliver) io->deliver(io->ctx, c->rx + 2, len);
    return true;
}

/* Bytes still needed for the message being collected. */
static size_t wanted(const gn_conn_t *c) {
    switch (c->state) {
    case GN_CONN_HELLO:
        if (c->rx_len < GN_HEADER_SIZE) return GN_HEADER_SIZE;
        return c->role == GN_ROLE_BOARD ? GN_HELLO2_SIZE : GN_HELLO1_SIZE;
    case GN_CONN_FINISH:
        return GN_FINISH_SIZE;
    case GN_CONN_OPEN:
        if (c->rx_len < 2) return 2;
        return 2 + (size_t)rd16(c->rx) + GN_TAG_SIZE;
    default:
        return 0;
    }
}

bool gn_conn_push(gn_conn_t *c, const uint8_t *data, size_t len, const gn_conn_io_t *io) {
    while (len > 0) {
        if (c->state == GN_CONN_FAILED || c->state == GN_CONN_IDLE) return false;
        size_t need = wanted(c);
        size_t n = need - c->rx_len < len ? need - c->rx_len : len;
        memcpy(c->rx + c->rx_len, data, n);
        c->rx_len += n;
        data += n;
        len -= n;
        if (c->rx_len < need) continue;
        if (c->state == GN_CONN_HELLO && need == GN_HEADER_SIZE) {
            if (!check_header(c, io)) return false;
            continue; /* now collect the rest */
        }
        if (c->state == GN_CONN_OPEN && need == 2) {
            size_t body = rd16(c->rx);
            if (body == 0 || body > GN_RECORD_MAX) return fail(c, GN_ERR_RECORD);
            continue; /* now collect the body */
        }
        bool ok;
        switch (c->state) {
        case GN_CONN_HELLO:
            ok = c->role == GN_ROLE_BOARD ? board_got_hello2(c, io) : host_got_hello1(c, io);
            break;
        case GN_CONN_FINISH:
            ok = host_got_finish(c);
            break;
        default:
            ok = open_record(c, need - 2 - GN_TAG_SIZE, io);
            break;
        }
        c->rx_len = 0;
        if (!ok) return false;
    }
    return c->state != GN_CONN_FAILED;
}

bool gn_conn_send(gn_conn_t *c, const uint8_t *data, size_t len, const gn_conn_io_t *io) {
    if (c->state != GN_CONN_OPEN) return false;
    uint8_t rec[2 + 512 + GN_TAG_SIZE];
    /* Small records from a small stack buffer: the board only sends short
     * packets (INFO, ACK, TOUCH, LOG). The host role uses it in tests. */
    const size_t chunk = 512;
    while (len > 0) {
        size_t n = len < chunk ? len : chunk;
        wr16(rec, (uint16_t)n);
        memcpy(rec + 2, data, n);
        uint8_t nonce[12];
        nonce_for(c->send_seq++, nonce);
        if (!gn_aead_seal(c->send_key, nonce, rec, 2, rec + 2, n, rec + 2 + n)) return fail(c, GN_ERR_CRYPTO);
        io->write(io->ctx, rec, 2 + n + GN_TAG_SIZE);
        c->records_out++;
        data += n;
        len -= n;
    }
    return true;
}

void gn_conn_wipe(gn_conn_t *c) { gn_wipe(c, sizeof *c); }

const char *gn_error_name(gn_error_t e) {
    switch (e) {
    case GN_ERR_NONE: return "none";
    case GN_ERR_PROTOCOL: return "protocol";
    case GN_ERR_UNKNOWN_BOARD: return "unknown board";
    case GN_ERR_REFUSED: return "refused";
    case GN_ERR_AUTH: return "authentication failed";
    case GN_ERR_RECORD: return "bad record";
    case GN_ERR_CRYPTO: return "crypto failed";
    case GN_ERR_VERSION: return "wi-fi version differs";
    }
    return "?";
}
