/*
 * Host-side tests for the firmware's wireless code (lib/glance_net), built
 * with gcc from the exact sources the firmware uses.
 *
 *   nettest selftest           RFC test vectors, handshake and record checks
 *   nettest crypto             reads "op hex hex..." lines on stdin, prints
 *                              hex results (firmware/host/crosscheck.py
 *                              compares them with OpenSSL and Python)
 *   nettest fuzz SEED ROUNDS   feeds damaged handshakes, records, offers and
 *                              NET_JOIN payloads to the board's parsers
 *
 * scripts/test-wireless.sh runs all three under ASan and UBSan.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../lib/glance_net/src/gn_crypto.h"
#include "../lib/glance_net/src/gn_link.h"
#include "../lib/glance_net/src/gn_net.h"

static int failures = 0;

static void check(int ok, const char *what) {
    if (!ok) {
        failures++;
        printf("  FAIL  %s\n", what);
    } else {
        printf("  ok    %s\n", what);
    }
}

static size_t unhex(const char *s, uint8_t *out, size_t cap) {
    size_t n = 0;
    while (s[0] && s[1] && n < cap) {
        unsigned v;
        if (sscanf(s, "%2x", &v) != 1) break;
        out[n++] = (uint8_t)v;
        s += 2;
    }
    return n;
}

static void hex(const uint8_t *p, size_t n, char *out) {
    for (size_t i = 0; i < n; i++) sprintf(out + 2 * i, "%02x", p[i]);
    out[2 * n] = 0;
}

static int hex_is(const uint8_t *p, size_t n, const char *want) {
    char buf[1024];
    hex(p, n, buf);
    return strcmp(buf, want) == 0;
}

/* ---- RFC vectors ------------------------------------------------------- */

static void vectors(void) {
    uint8_t out[128], key[64], msg[256];
    printf("== SHA-256 (FIPS 180-2 examples)\n");
    gn_sha256((const uint8_t *)"abc", 3, out);
    check(hex_is(out, 32, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"), "sha256 abc");
    gn_sha256((const uint8_t *)"", 0, out);
    check(hex_is(out, 32, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"), "sha256 empty");
    const char *two = "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq";
    gn_sha256((const uint8_t *)two, strlen(two), out);
    check(hex_is(out, 32, "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"), "sha256 two blocks");
    gn_sha256_t s;
    gn_sha256_init(&s);
    for (int i = 0; i < 1000000; i++) gn_sha256_update(&s, (const uint8_t *)"a", 1);
    gn_sha256_final(&s, out);
    check(hex_is(out, 32, "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0"), "sha256 million a");

    printf("== HMAC-SHA256 (RFC 4231)\n");
    memset(key, 0x0b, 20);
    gn_hmac(key, 20, (const uint8_t *)"Hi There", 8, out);
    check(hex_is(out, 32, "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7"), "rfc4231 case 1");
    gn_hmac((const uint8_t *)"Jefe", 4, (const uint8_t *)"what do ya want for nothing?", 28, out);
    check(hex_is(out, 32, "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"), "rfc4231 case 2");
    uint8_t big[131];
    memset(big, 0xaa, sizeof big);
    const char *t6 = "Test Using Larger Than Block-Size Key - Hash Key First";
    gn_hmac(big, sizeof big, (const uint8_t *)t6, strlen(t6), out);
    check(hex_is(out, 32, "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54"), "rfc4231 case 6");

    printf("== HKDF-SHA256 (RFC 5869)\n");
    uint8_t ikm[22], salt[13], info[10], prk[32];
    memset(ikm, 0x0b, sizeof ikm);
    for (int i = 0; i < 13; i++) salt[i] = (uint8_t)i;
    for (int i = 0; i < 10; i++) info[i] = (uint8_t)(0xf0 + i);
    gn_hkdf_extract(salt, sizeof salt, ikm, sizeof ikm, prk);
    check(hex_is(prk, 32, "077709362c2e32df0ddc3f0dc47bba6390b6c73bb50f9c3122ec844ad7c2b3e5"), "rfc5869 case 1 prk");
    gn_hkdf_expand(prk, info, sizeof info, out, 42);
    check(hex_is(out, 42, "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"),
          "rfc5869 case 1 okm");
    gn_hkdf_extract(NULL, 0, ikm, sizeof ikm, prk);
    gn_hkdf_expand(prk, NULL, 0, out, 42);
    check(hex_is(out, 42, "8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d9d201395faa4b61a96c8"),
          "rfc5869 case 3 okm");

    printf("== ChaCha20, Poly1305, AEAD (RFC 8439)\n");
    uint8_t ckey[32], nonce[12];
    for (int i = 0; i < 32; i++) ckey[i] = (uint8_t)i;
    unhex("000000090000004a00000000", nonce, 12);
    gn_chacha20_block(ckey, 1, nonce, out);
    check(hex_is(out, 64,
                 "10f1e7e4d13b5915500fdd1fa32071c4c7d1f4c733c068030422aa9ac3d46c4e"
                 "d2826446079faa0914c2d705d98b02a2b5129cd1de164eb9cbd083e8a2503c4e"),
          "rfc8439 2.3.2 block");
    const char *sun = "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, "
                      "sunscreen would be it.";
    size_t sun_len = strlen(sun);
    memcpy(msg, sun, sun_len);
    unhex("000000000000004a00000000", nonce, 12);
    gn_chacha20_xor(ckey, 1, nonce, msg, sun_len);
    check(hex_is(msg, 16, "6e2e359a2568f98041ba0728dd0d6981"), "rfc8439 2.4.2 encryption (first block)");

    uint8_t pkey[32];
    unhex("85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b", pkey, 32);
    const char *cfrg = "Cryptographic Forum Research Group";
    gn_poly1305(pkey, (const uint8_t *)cfrg, strlen(cfrg), out);
    check(hex_is(out, 16, "a8061dc1305136c6c22b8baf0c0127a9"), "rfc8439 2.5.2 poly1305");

    uint8_t akey[32], aad[12], tag[16];
    for (int i = 0; i < 32; i++) akey[i] = (uint8_t)(0x80 + i);
    unhex("070000004041424344454647", nonce, 12);
    unhex("50515253c0c1c2c3c4c5c6c7", aad, 12);
    memcpy(msg, sun, sun_len);
    gn_aead_seal(akey, nonce, aad, 12, msg, sun_len, tag);
    check(hex_is(msg, 16, "d31a8d34648e60db7b86afbc53ef7ec2"), "rfc8439 2.8.2 ciphertext");
    check(hex_is(tag, 16, "1ae10b594f09e26a7e902ecbd0600691"), "rfc8439 2.8.2 tag");
    check(gn_aead_open(akey, nonce, aad, 12, msg, sun_len, tag) && memcmp(msg, sun, sun_len) == 0, "aead opens");
    gn_aead_seal(akey, nonce, aad, 12, msg, sun_len, tag);
    msg[5] ^= 1;
    uint8_t copy[256];
    memcpy(copy, msg, sun_len);
    check(!gn_aead_open(akey, nonce, aad, 12, msg, sun_len, tag) && memcmp(copy, msg, sun_len) == 0,
          "aead refuses a flipped bit and leaves the data alone");
    /* Poly1305 edge from RFC 8439 A.3 #11-ish: h wraps past 2^130 - 5. */
    uint8_t k2[32] = {0}, m2[16], t2[16];
    k2[0] = 2;
    memset(m2, 0xff, 16);
    gn_poly1305(k2, m2, 16, t2);
    check(hex_is(t2, 16, "03000000000000000000000000000000"), "rfc8439 A.3 #5 (wraps)");
}

/* ---- handshake and records ------------------------------------------------- */

typedef struct {
    uint8_t buf[1 << 16];
    size_t len;
} pipe_t;

static void pipe_write(void *ctx, const uint8_t *data, size_t len) {
    pipe_t *p = (pipe_t *)ctx;
    if (p->len + len > sizeof p->buf) abort();
    memcpy(p->buf + p->len, data, len);
    p->len += len;
}

typedef struct {
    pipe_t out;            /* what this end wrote */
    uint8_t got[1 << 16];  /* plaintext delivered */
    size_t got_len;
    const uint8_t *key;    /* host: the key it knows */
    const uint8_t *uid;
} end_t;

static void end_write(void *ctx, const uint8_t *d, size_t n) { pipe_write(&((end_t *)ctx)->out, d, n); }
static void end_deliver(void *ctx, const uint8_t *d, size_t n) {
    end_t *e = (end_t *)ctx;
    if (e->got_len + n <= sizeof e->got) {
        memcpy(e->got + e->got_len, d, n);
        e->got_len += n;
    }
}
static bool end_lookup(void *ctx, const uint8_t uid[6], uint8_t key[32]) {
    end_t *e = (end_t *)ctx;
    if (!e->key || memcmp(uid, e->uid, 6) != 0) return false;
    memcpy(key, e->key, 32);
    return true;
}

static gn_conn_t board_c, host_c;

/* Runs a handshake between a board holding bkey and a host holding hkey. */
static void handshake(const uint8_t *bkey, const uint8_t *hkey, end_t *b, end_t *h) {
    static const uint8_t uid[6] = {0x24, 0x0a, 0xc4, 0x12, 0x34, 0x56};
    uint8_t nb[16], nh[16];
    for (int i = 0; i < 16; i++) nb[i] = (uint8_t)(i * 7), nh[i] = (uint8_t)(i * 13 + 1);
    memset(b, 0, sizeof *b);
    memset(h, 0, sizeof *h);
    h->key = hkey;
    h->uid = uid;
    gn_conn_io_t bio = {b, end_write, end_deliver, NULL}, hio = {h, end_write, end_deliver, end_lookup};
    gn_conn_host_start(&host_c, nh);
    gn_conn_board_start(&board_c, bkey, uid, nb, &bio);
    for (int round = 0; round < 4; round++) {
        size_t n = b->out.len;
        b->out.len = 0;
        if (n) gn_conn_push(&host_c, b->out.buf, n, &hio);
        n = h->out.len;
        h->out.len = 0;
        if (n) gn_conn_push(&board_c, h->out.buf, n, &bio);
    }
}

static void link_tests(void) {
    printf("== handshake and records\n");
    uint8_t key[32], other[32];
    for (int i = 0; i < 32; i++) key[i] = (uint8_t)(i * 3 + 1), other[i] = (uint8_t)(i * 5 + 2);
    end_t b, h;
    gn_conn_io_t bio = {&b, end_write, end_deliver, NULL}, hio = {&h, end_write, end_deliver, end_lookup};

    handshake(key, key, &b, &h);
    check(board_c.state == GN_CONN_OPEN && host_c.state == GN_CONN_OPEN, "same key: both ends open");
    const char *msg = "frames go host to board";
    gn_conn_send(&host_c, (const uint8_t *)msg, strlen(msg), &hio);
    gn_conn_push(&board_c, h.out.buf, h.out.len, &bio);
    check(b.got_len == strlen(msg) && memcmp(b.got, msg, b.got_len) == 0, "record host to board");
    pipe_t saved = h.out;
    h.out.len = 0;
    gn_conn_send(&board_c, (const uint8_t *)"touch", 5, &bio);
    gn_conn_push(&host_c, b.out.buf, b.out.len, &hio);
    check(h.got_len == 5 && memcmp(h.got, "touch", 5) == 0, "record board to host");

    /* Replay: the same record again fails (its nonce is used up). */
    check(!gn_conn_push(&board_c, saved.buf, saved.len, &bio) && board_c.error == GN_ERR_RECORD, "replayed record refused");

    /* Reorder: two records swapped. */
    handshake(key, key, &b, &h);
    h.out.len = 0;
    gn_conn_send(&host_c, (const uint8_t *)"first", 5, &hio);
    size_t first = h.out.len;
    gn_conn_send(&host_c, (const uint8_t *)"second", 6, &hio);
    uint8_t swapped[256];
    size_t second = h.out.len - first;
    memcpy(swapped, h.out.buf + first, second);
    memcpy(swapped + second, h.out.buf, first);
    b.got_len = 0;
    check(!gn_conn_push(&board_c, swapped, h.out.len, &bio) && b.got_len == 0, "reordered records refused, nothing delivered");

    /* Dropped record: the next one fails too. */
    handshake(key, key, &b, &h);
    h.out.len = 0;
    gn_conn_send(&host_c, (const uint8_t *)"lost", 4, &hio);
    size_t lost = h.out.len;
    gn_conn_send(&host_c, (const uint8_t *)"next", 4, &hio);
    check(!gn_conn_push(&board_c, h.out.buf + lost, h.out.len - lost, &bio), "record after a dropped one refused");

    /* Replay of an old session's records into a new session. */
    handshake(key, key, &b, &h);
    h.out.len = 0;
    gn_conn_send(&host_c, (const uint8_t *)"old", 3, &hio);
    pipe_t old = h.out;
    handshake(key, key, &b, &h);
    /* Same nonces in this test harness give the same keys; a real board
     * draws fresh nonces. Change the board's nonce to show the effect. */
    {
        static const uint8_t uid[6] = {0x24, 0x0a, 0xc4, 0x12, 0x34, 0x56};
        uint8_t nb[16], nh[16];
        for (int i = 0; i < 16; i++) nb[i] = (uint8_t)(i * 9 + 3), nh[i] = (uint8_t)(i * 13 + 1);
        memset(&b, 0, sizeof b);
        memset(&h, 0, sizeof h);
        h.key = key;
        h.uid = uid;
        gn_conn_host_start(&host_c, nh);
        gn_conn_board_start(&board_c, key, uid, nb, &bio);
        gn_conn_push(&host_c, b.out.buf, b.out.len, &hio);
        b.out.len = 0;
        gn_conn_push(&board_c, h.out.buf, h.out.len, &bio);
    }
    check(board_c.state == GN_CONN_OPEN, "fresh session open");
    check(!gn_conn_push(&board_c, old.buf, old.len, &bio), "old session's record refused in a new session");

    /* Tampered byte in a record. */
    handshake(key, key, &b, &h);
    h.out.len = 0;
    gn_conn_send(&host_c, (const uint8_t *)"tamper me", 9, &hio);
    h.out.buf[5] ^= 0x40;
    check(!gn_conn_push(&board_c, h.out.buf, h.out.len, &bio), "tampered record refused");

    /* Wrong key: the host does not hold the board's key. */
    handshake(key, other, &b, &h);
    check(host_c.state == GN_CONN_FAILED && host_c.error == GN_ERR_UNKNOWN_BOARD, "host with another key: unknown board");
    check(board_c.state == GN_CONN_FAILED && board_c.error == GN_ERR_UNKNOWN_BOARD, "board told it is unknown");
    /* Unknown board: host knows no key at all. */
    handshake(key, NULL, &b, &h);
    check(board_c.state == GN_CONN_FAILED && board_c.error == GN_ERR_UNKNOWN_BOARD, "unknown board refused");

    /* An impostor board: right uid and key id (both public), wrong key. It
     * forges the key id of the real key to get past the lookup. */
    {
        static const uint8_t uid[6] = {0x24, 0x0a, 0xc4, 0x12, 0x34, 0x56};
        uint8_t nb[16] = {1, 2, 3}, nh[16] = {4, 5, 6};
        memset(&b, 0, sizeof b);
        memset(&h, 0, sizeof h);
        h.key = key;
        h.uid = uid;
        gn_conn_host_start(&host_c, nh);
        gn_conn_board_start(&board_c, other, uid, nb, &bio);
        gn_key_id(key, b.out.buf + 12); /* the real board's public key id */
        memcpy(board_c.hello1 + 12, b.out.buf + 12, 4);
        gn_conn_push(&host_c, b.out.buf, b.out.len, &hio);
        b.out.len = 0;
        gn_conn_push(&board_c, h.out.buf, h.out.len, &bio);
        check(board_c.state == GN_CONN_FAILED && board_c.error == GN_ERR_AUTH, "impostor board cannot verify the host");
        /* It answers with a guessed FINISH anyway. */
        uint8_t guess[16] = {0};
        check(!gn_conn_push(&host_c, guess, 16, &hio) && host_c.error == GN_ERR_AUTH, "host refuses the impostor's FINISH");
        check(h.got_len == 0, "nothing from the impostor delivered");
    }

    /* An impostor host: answers HELLO1 with a made-up HELLO2. */
    {
        static const uint8_t uid[6] = {0x24, 0x0a, 0xc4, 0x12, 0x34, 0x56};
        uint8_t nb[16] = {9};
        memset(&b, 0, sizeof b);
        gn_conn_board_start(&board_c, key, uid, nb, &bio);
        uint8_t fake[GN_HELLO2_SIZE] = {'G', 'L', 'N', 'K', 1, 0};
        check(!gn_conn_push(&board_c, fake, sizeof fake, &bio) && board_c.error == GN_ERR_AUTH, "impostor host refused");
    }

    /* Oversized and empty records. */
    handshake(key, key, &b, &h);
    uint8_t hdr[2] = {0x01, 0x10}; /* 4097 */
    check(!gn_conn_push(&board_c, hdr, 2, &bio) && board_c.error == GN_ERR_RECORD, "record over 4096 refused");
    handshake(key, key, &b, &h);
    uint8_t zero[2] = {0, 0};
    check(!gn_conn_push(&board_c, zero, 2, &bio), "empty record refused");

    /* Byte-at-a-time delivery works. */
    handshake(key, key, &b, &h);
    h.out.len = 0;
    uint8_t big[5000];
    for (size_t i = 0; i < sizeof big; i++) big[i] = (uint8_t)(i * 31);
    /* The host role seals 512-byte records; split by hand into one 4096. */
    gn_conn_send(&host_c, big, sizeof big, &hio);
    b.got_len = 0;
    int ok = 1;
    for (size_t i = 0; i < h.out.len && ok; i++) ok = gn_conn_push(&board_c, h.out.buf + i, 1, &bio);
    check(ok && b.got_len == sizeof big && memcmp(b.got, big, sizeof big) == 0, "byte-at-a-time stream of 5000 bytes");

    printf("== discovery\n");
    static const uint8_t uid[6] = {0x24, 0x0a, 0xc4, 0x12, 0x34, 0x56};
    uint8_t nonce[8] = {1, 2, 3, 4, 5, 6, 7, 8}, q[GN_QUERY_SIZE], o[GN_OFFER_SIZE], kid[4], u2[6], n2[8], k2[4];
    gn_key_id(key, kid);
    gn_write_query(uid, nonce, kid, q);
    check(gn_parse_query(q, sizeof q, u2, n2, k2) && !memcmp(u2, uid, 6) && !memcmp(n2, nonce, 8), "query round trip");
    gn_write_offer(key, uid, nonce, 47478, o);
    uint16_t port = 0;
    check(gn_check_offer(o, sizeof o, key, uid, nonce, &port) && port == 47478, "offer accepted");
    check(!gn_check_offer(o, sizeof o, other, uid, nonce, &port), "offer with another key refused");
    uint8_t stale[8] = {8, 7, 6, 5, 4, 3, 2, 1};
    check(!gn_check_offer(o, sizeof o, key, uid, stale, &port), "offer for an old query refused");
    o[21] ^= 1;
    check(!gn_check_offer(o, sizeof o, key, uid, nonce, &port), "offer with a changed port refused");

    printf("== NET_JOIN payload\n");
    uint8_t p[128];
    size_t i = 0;
    p[i++] = 7;
    memcpy(p + i, "Example", 7), i += 7;
    p[i++] = 12;
    memcpy(p + i, "not-a-secret", 12), i += 12;
    memcpy(p + i, key, 32), i += 32;
    p[i++] = 0x76, p[i++] = 0xb9; /* 47478 */
    p[i++] = 1;
    p[i++] = 10, p[i++] = 0, p[i++] = 0, p[i++] = 2;
    gn_config_t cfg;
    check(gn_parse_join(p, i, &cfg) && !strcmp(cfg.ssid, "Example") && !strcmp(cfg.pass, "not-a-secret") &&
              cfg.port == 47478 && cfg.n_hints == 1 && cfg.hints[0] == 0x0A000002u,
          "join parsed");
    check(!gn_parse_join(p, i - 1, &cfg), "join cut short refused");
    p[8] = 5; /* password length 5 */
    check(!gn_parse_join(p, i, &cfg), "join with a 5-byte password refused");
}

/* ---- crypto oracle ------------------------------------------------------- */

/* Lines on stdin:
 *   sha256 MSG | hmac KEY MSG | hkdf SALT IKM INFO LEN | chacha KEY NONCE CTR MSG
 *   poly KEY MSG | seal KEY NONCE AAD MSG     ("-" is empty)
 * Prints one hex line each (seal: ciphertext then tag). */
static int crypto_oracle(void) {
    static char line[1 << 17];
    static uint8_t a[1 << 15], b[1 << 15], c[1 << 15], d[1 << 15];
    static char o[1 << 17];
    while (fgets(line, sizeof line, stdin)) {
        char op[16], s1[1 << 15], s2[1 << 15], s3[1 << 15], s4[1 << 15];
        s1[0] = s2[0] = s3[0] = s4[0] = 0;
        int k = sscanf(line, "%15s %32767s %32767s %32767s %32767s", op, s1, s2, s3, s4);
        if (k < 2) continue;
#define H(s, buf) (strcmp((s), "-") == 0 ? 0 : unhex((s), (buf), sizeof(buf)))
        if (!strcmp(op, "sha256")) {
            size_t n = H(s1, a);
            gn_sha256(a, n, b);
            hex(b, 32, o);
        } else if (!strcmp(op, "hmac")) {
            size_t kn = H(s1, a), n = H(s2, b);
            gn_hmac(a, kn, b, n, c);
            hex(c, 32, o);
        } else if (!strcmp(op, "hkdf")) {
            size_t sn = H(s1, a), in = H(s2, b), fn = H(s3, c);
            int len = atoi(s4);
            uint8_t prk[32];
            gn_hkdf_extract(a, sn, b, in, prk);
            gn_hkdf_expand(prk, c, fn, d, (size_t)len);
            hex(d, (size_t)len, o);
        } else if (!strcmp(op, "chacha")) {
            H(s1, a);
            H(s2, b);
            size_t n = H(s4, c);
            gn_chacha20_xor(a, (uint32_t)strtoul(s3, NULL, 10), b, c, n);
            hex(c, n, o);
        } else if (!strcmp(op, "poly")) {
            H(s1, a);
            size_t n = H(s2, b);
            gn_poly1305(a, b, n, c);
            hex(c, 16, o);
        } else if (!strcmp(op, "seal")) {
            H(s1, a);
            H(s2, b);
            size_t an = H(s3, c), n = H(s4, d);
            uint8_t tag[16];
            gn_aead_seal(a, b, c, an, d, n, tag);
            hex(d, n, o);
            hex(tag, 16, o + 2 * n);
        } else {
            strcpy(o, "?");
        }
        puts(o);
        fflush(stdout);
    }
    return 0;
}

/* ---- fuzzing --------------------------------------------------------------- */

static uint64_t rng_state;
static uint64_t rnd(void) {
    rng_state ^= rng_state >> 12;
    rng_state ^= rng_state << 25;
    rng_state ^= rng_state >> 27;
    return rng_state * 2685821657736338717ULL;
}

static void mutate(uint8_t *buf, size_t *len, size_t cap) {
    int kind = (int)(rnd() % 6);
    size_t n = *len;
    switch (kind) {
    case 0: if (n) buf[rnd() % n] ^= (uint8_t)(1u << (rnd() % 8)); break;
    case 1: if (n) buf[rnd() % n] = (uint8_t)rnd(); break;
    case 2: if (n) *len = rnd() % n; break;
    case 3: if (n + 16 < cap) { for (int i = 0; i < 16; i++) buf[n + i] = (uint8_t)rnd(); *len = n + 16; } break;
    case 4: if (n > 2) { size_t at = rnd() % (n - 1); uint8_t t = buf[at]; buf[at] = buf[at + 1]; buf[at + 1] = t; } break;
    default: if (n >= 2) { buf[0] = (uint8_t)rnd(); buf[1] = (uint8_t)(rnd() % 0x14); } break;
    }
}

static int fuzz(uint64_t seed, long rounds) {
    rng_state = seed ? seed : 1;
    uint8_t key[32];
    for (int i = 0; i < 32; i++) key[i] = (uint8_t)(i * 3 + 1);
    static end_t b, h;
    gn_conn_io_t hio = {&h, end_write, end_deliver, end_lookup};
    static uint8_t stream[1 << 16];
    long opened = 0, delivered = 0;
    for (long r = 0; r < rounds; r++) {
        /* A valid host side: HELLO2 then a few records, then damage it. */
        handshake(key, key, &b, &h);
        h.out.len = 0;
        size_t nrec = rnd() % 4;
        static uint8_t sent[4 * 700];
        size_t sent_len = 0;
        for (size_t i = 0; i < nrec; i++) {
            uint8_t *pt = sent + sent_len;
            size_t n = 1 + rnd() % 700;
            for (size_t k = 0; k < n; k++) pt[k] = (uint8_t)rnd();
            gn_conn_send(&host_c, pt, n, &hio);
            sent_len += n;
        }
        size_t len = h.out.len;
        memcpy(stream, h.out.buf, len);
        int m = 1 + (int)(rnd() % 3);
        for (int i = 0; i < m; i++) mutate(stream, &len, sizeof stream);
        b.got_len = 0;
        gn_conn_io_t bio = {&b, end_write, end_deliver, NULL};
        /* Feed in random-sized pieces. */
        size_t at = 0;
        while (at < len) {
            size_t piece = 1 + rnd() % 300;
            if (piece > len - at) piece = len - at;
            if (!gn_conn_push(&board_c, stream + at, piece, &bio)) break;
            at += piece;
        }
        if (board_c.state == GN_CONN_OPEN) opened++;
        /* Whatever came through must be exactly what the host sent, in
         * order: damage may cut the stream short, never change it. */
        if (b.got_len > sent_len || memcmp(b.got, sent, b.got_len) != 0) {
            printf("  FAIL  damaged stream delivered bytes the host never sent\n");
            return 1;
        }
        delivered += (long)b.got_len;

        /* A fresh board facing a damaged HELLO2. */
        uint8_t hello2[GN_HELLO2_SIZE + 32];
        size_t hl = GN_HELLO2_SIZE;
        static const uint8_t uid[6] = {0x24, 0x0a, 0xc4, 0x12, 0x34, 0x56};
        uint8_t nb[16] = {0};
        gn_conn_board_start(&board_c, key, uid, nb, &bio);
        for (size_t i = 0; i < hl; i++) hello2[i] = (uint8_t)rnd();
        memcpy(hello2, "GLNK\x01", 5);
        hello2[5] = (uint8_t)(rnd() % 4);
        mutate(hello2, &hl, sizeof hello2);
        gn_conn_push(&board_c, hello2, hl, &bio);
        if (board_c.state == GN_CONN_OPEN) {
            printf("  FAIL  a random HELLO2 opened the link\n");
            return 1;
        }

        /* Offers and NET_JOIN payloads. */
        uint8_t o[GN_OFFER_SIZE + 16];
        size_t ol = GN_OFFER_SIZE;
        uint8_t nonce[8] = {1};
        gn_write_offer(key, uid, nonce, 47478, o);
        mutate(o, &ol, sizeof o);
        uint16_t port;
        if (gn_check_offer(o, ol, key, uid, nonce, &port) && (ol != GN_OFFER_SIZE)) {
            printf("  FAIL  an offer of %zu bytes passed\n", ol);
            return 1;
        }
        uint8_t j[200];
        size_t jl = rnd() % sizeof j;
        for (size_t i = 0; i < jl; i++) j[i] = (uint8_t)rnd();
        if (jl) j[0] = (uint8_t)(rnd() % 40);
        gn_config_t cfg;
        if (gn_parse_join(j, jl, &cfg)) {
            if (strlen(cfg.ssid) == 0 || strlen(cfg.ssid) > 32 || strlen(cfg.pass) > 64 || cfg.n_hints > 4) {
                printf("  FAIL  join accepted a bad config\n");
                return 1;
            }
        }
    }
    printf("  fuzz: %ld rounds, %ld still open after damage, %ld bytes delivered, every one as sent\n", rounds,
           opened, delivered);
    return 0;
}

int main(int argc, char **argv) {
    if (argc >= 2 && !strcmp(argv[1], "selftest")) {
        vectors();
        link_tests();
        if (failures) {
            printf("%d FAILED\n", failures);
            return 1;
        }
        printf("all passed\n");
        return 0;
    }
    if (argc >= 2 && !strcmp(argv[1], "crypto")) return crypto_oracle();
    if (argc >= 4 && !strcmp(argv[1], "fuzz")) return fuzz(strtoull(argv[2], NULL, 10), atol(argv[3]));
    fprintf(stderr, "usage: nettest selftest | crypto | fuzz SEED ROUNDS\n");
    return 2;
}
