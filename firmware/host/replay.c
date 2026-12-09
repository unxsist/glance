/*
 * Host-side harness for the firmware's protocol decoder. Builds with gcc on
 * any machine from the exact sources the firmware uses (lib/glance_proto).
 *
 *   replay STREAM OUT.fb     feed a host->device byte stream into a model
 *                            device; write its 320x240 framebuffer as
 *                            big-endian RGB565 and print counters
 *   replay --selftest        CRC check value, COBS and packet round trips
 *
 * The device model here mirrors what firmware/src/link.cpp does with each
 * packet type that affects the screen. scripts/test-protocol.sh compares the
 * result with the Swift VirtualBoard and the source bitmaps byte for byte.
 * The framebuffer written is frame memory; `scroll` in the counters is the
 * offset the panel shows it at (SCROLL), which HELLO and BYE put back to 0.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../lib/glance_proto/src/glance_jpeg.h"
#include "../lib/glance_proto/src/glance_proto.h"

typedef struct {
    uint8_t fb[GP_WIDTH * GP_HEIGHT * 2];
    int x, y, w, h; /* current DRAW window */
    long cursor;    /* pixel index inside the window */
} device_t;

static void put(device_t *d, uint8_t hi, uint8_t lo) {
    int px = d->x + (int)(d->cursor % d->w);
    int py = d->y + (int)(d->cursor / d->w);
    size_t at = ((size_t)py * GP_WIDTH + px) * 2;
    d->fb[at] = hi;
    d->fb[at + 1] = lo;
    d->cursor++;
}

static void sink_pixels(void *ctx, const uint8_t *be, size_t n) {
    device_t *d = ctx;
    for (size_t i = 0; i < n; i++) put(d, be[2 * i], be[2 * i + 1]);
}

static void sink_fill(void *ctx, uint16_t v, size_t n) {
    device_t *d = ctx;
    for (size_t i = 0; i < n; i++) put(d, (uint8_t)(v >> 8), (uint8_t)v);
}

static int replay(const char *in_path, const char *out_path) {
    FILE *in = fopen(in_path, "rb");
    if (!in) {
        perror(in_path);
        return 2;
    }
    static device_t dev;
    static gp_framer_t framer;
    gp_framer_init(&framer);
    gp_sink_t sink = {&dev, sink_pixels, sink_fill};
    unsigned long draws = 0, bad_draws = 0, frames = 0, hellos = 0, other = 0;
    unsigned scroll = 0;
    bool idle = true; /* until the first DRAW; the idle screen is never scrolled */
    int c;
    while ((c = fgetc(in)) != EOF) {
        gp_packet_t p;
        if (gp_framer_push(&framer, (uint8_t)c, &p) != GP_PACKET) continue;
        switch (p.type) {
        case GP_DRAW: {
            gp_draw_t d;
            if (!gp_parse_draw(p.payload, p.len, &d)) {
                bad_draws++;
                break;
            }
            dev.x = d.x;
            dev.y = d.y;
            dev.w = d.w;
            dev.h = d.h;
            dev.cursor = 0;
            bool ok = true;
            if (d.encoding == GP_ENC_JPEG) {
                /* Decoded whole before anything is drawn, as link.cpp does. */
                static uint8_t buf[GJ_MAX_PIXELS * 2];
                ok = gp_decode_jpeg_draw(&d, buf, &sink);
            } else if (d.encoding == GP_ENC_DEFLATE565) {
                /* One pass, as link.cpp does: a bad stream has drawn the
                 * full windows before its fault. */
                static gz_t inflater;
                ok = gp_decode_deflate_draw(&d, &inflater, &sink);
            } else {
                gp_decode_draw(&d, &sink);
            }
            /* Anything drawn ends the idle screen. */
            if (dev.cursor > 0) idle = false;
            if (ok) draws++;
            else bad_draws++;
            break;
        }
        case GP_FRAME_END:
            if (p.len >= 2) frames++;
            break;
        case GP_HELLO:
            if (p.len >= 1) {
                hellos++;
                scroll = 0;
            }
            break;
        case GP_SCROLL: {
            uint16_t offset;
            if (gp_parse_scroll(p.payload, p.len, &offset) && !idle) scroll = offset;
            other++;
            break;
        }
        case GP_BYE:
            /* The idle screen (which this model does not draw). */
            idle = true;
            scroll = 0;
            other++;
            break;
        default:
            other++;
            break;
        }
    }
    fclose(in);
    FILE *out = fopen(out_path, "wb");
    if (!out) {
        perror(out_path);
        return 2;
    }
    fwrite(dev.fb, 1, sizeof dev.fb, out);
    fclose(out);
    /* Same keys, same order as `glance-proto replay` prints. */
    printf("packets=%lu errors=%lu draws=%lu bad_draws=%lu frames=%lu hellos=%lu other=%lu scroll=%u\n",
           (unsigned long)framer.packets, (unsigned long)framer.errors, draws, bad_draws, frames, hellos, other, scroll);
    return 0;
}

static int failures = 0;
#define CHECK(cond)                                                     \
    do {                                                                \
        if (!(cond)) {                                                  \
            fprintf(stderr, "selftest: %s:%d: %s\n", __FILE__, __LINE__, #cond); \
            failures++;                                                 \
        }                                                               \
    } while (0)

static int selftest(void) {
    CHECK(gp_crc16((const uint8_t *)"123456789", 9, 0xFFFF) == 0x29B1);

    static uint8_t payload[GP_MAX_PAYLOAD], wire[GP_MAX_ENCODED + 1];
    srand(1234);
    size_t sizes[] = {0, 1, 2, 250, 251, 252, 253, 254, 255, 508, 1000, 4095, GP_MAX_PAYLOAD};
    for (int pattern = 0; pattern < 3; pattern++) {
        for (size_t s = 0; s < sizeof sizes / sizeof sizes[0]; s++) {
            size_t len = sizes[s];
            for (size_t i = 0; i < len; i++)
                payload[i] = pattern == 0 ? 0 : pattern == 1 ? (uint8_t)(1 + i % 255) : (uint8_t)rand();
            size_t n = gp_encode_packet(0x42, payload, len, wire);
            CHECK(n > 0 && n <= GP_MAX_ENCODED + 1);
            CHECK(wire[n - 1] == 0);
            for (size_t i = 0; i + 1 < n; i++) CHECK(wire[i] != 0);
            gp_framer_t f;
            gp_framer_init(&f);
            gp_packet_t p;
            int got = 0;
            for (size_t i = 0; i < n; i++) {
                gp_result_t r = gp_framer_push(&f, wire[i], &p);
                if (r == GP_PACKET) {
                    got = 1;
                    CHECK(p.type == 0x42 && p.len == len && memcmp(p.payload, payload, len) == 0);
                }
                CHECK(r != GP_ERROR);
            }
            CHECK(got);
        }
    }
    CHECK(gp_encode_packet(1, payload, GP_MAX_PAYLOAD + 1, wire) == 0);

    /* Corruption is caught and the framer recovers on the next packet. */
    {
        uint8_t a[64], b[64];
        size_t na = gp_encode_packet(GP_FRAME_END, (const uint8_t *)"\x01\x00", 2, a);
        size_t nb = gp_encode_packet(GP_FRAME_END, (const uint8_t *)"\x02\x00", 2, b);
        a[2] ^= 0x10;
        gp_framer_t f;
        gp_framer_init(&f);
        gp_packet_t p;
        int errors = 0, packets = 0;
        for (size_t i = 0; i < na; i++) errors += gp_framer_push(&f, a[i], &p) == GP_ERROR;
        for (size_t i = 0; i < nb; i++) packets += gp_framer_push(&f, b[i], &p) == GP_PACKET;
        CHECK(errors == 1 && packets == 1 && p.payload[0] == 2);
    }

    /* DRAW validation. */
    {
        uint8_t d[16] = {0};
        gp_draw_t dr;
        gp_wr16(d, 0); gp_wr16(d + 2, 0); gp_wr16(d + 4, 2); gp_wr16(d + 6, 1);
        d[8] = GP_ENC_RLE565;
        d[9] = 0x80; d[10] = 0xF8; d[11] = 0x00; /* repeat red twice */
        CHECK(gp_parse_draw(d, 12, &dr));
        d[9] = 0x81; /* three pixels: too many */
        CHECK(!gp_parse_draw(d, 12, &dr));
        d[9] = 0x00; /* literal of one: too few */
        CHECK(!gp_parse_draw(d, 12, &dr));
        gp_wr16(d, 319); d[9] = 0x80; /* out of bounds */
        CHECK(!gp_parse_draw(d, 12, &dr));
        gp_wr16(d, 318); d[8] = GP_ENC_JPEG; /* mode 0x80 does not exist */
        CHECK(!gp_parse_draw(d, 12, &dr));
    }

    /* A JPEG DRAW: one 8x8 4:4:4 block per component, every coefficient
     * zero, so mid grey. Bits: Y DC 00, Y EOB 1010, Cb DC 00, Cb EOB 00,
     * Cr DC 00, Cr EOB 00, then 1s to the byte. */
    {
        static device_t dev;
        uint8_t d[9 + 5];
        gp_draw_t dr;
        gp_sink_t sink = {&dev, sink_pixels, sink_fill};
        static uint8_t buf[GJ_MAX_PIXELS * 2];
        gp_wr16(d, 10); gp_wr16(d + 2, 20); gp_wr16(d + 4, 8); gp_wr16(d + 6, 8);
        d[8] = GP_ENC_JPEG;
        d[9] = GJ_MODE_444; d[10] = 50; d[11] = 50; d[12] = 0x28; d[13] = 0x03;
        CHECK(gp_parse_draw(d, sizeof d, &dr));
        dev.x = 10; dev.y = 20; dev.w = 8; dev.h = 8; dev.cursor = 0;
        CHECK(gp_decode_jpeg_draw(&dr, buf, &sink));
        CHECK(dev.cursor == 64);
        CHECK(dev.fb[(20 * GP_WIDTH + 10) * 2] == 0x84 && dev.fb[(27 * GP_WIDTH + 17) * 2 + 1] == 0x10);
        /* Damaged: a trailing byte too many, a missing byte, a bad quality,
         * too many pixels. Nothing reaches the sink. */
        dev.cursor = 0;
        CHECK(gp_parse_draw(d, sizeof d - 1, &dr) && !gp_decode_jpeg_draw(&dr, buf, &sink));
        d[13] = 0xFF;
        CHECK(!gp_parse_draw(d, sizeof d, &dr) || !gp_decode_jpeg_draw(&dr, buf, &sink));
        d[13] = 0x03; d[10] = 0;
        CHECK(!gp_parse_draw(d, sizeof d, &dr));
        d[10] = 50; gp_wr16(d + 4, 160); gp_wr16(d + 6, 160);
        CHECK(!gp_parse_draw(d, sizeof d, &dr));
        CHECK(dev.cursor == 0);
    }

    /* A DEFLATE565 DRAW: a fixed block with the literal 0xFF and a match of
     * 7 bytes at distance 1, so four white pixels. */
    {
        static device_t dev;
        static gz_t inflater;
        static const uint8_t stream[] = {0xFB, 0xFF, 0x1F, 0x02, 0x00};
        uint8_t d[9 + sizeof stream];
        gp_draw_t dr;
        gp_sink_t sink = {&dev, sink_pixels, sink_fill};
        gp_wr16(d, 316); gp_wr16(d + 2, 239); gp_wr16(d + 4, 4); gp_wr16(d + 6, 1);
        d[8] = GP_ENC_DEFLATE565;
        memcpy(d + 9, stream, sizeof stream);
        CHECK(gp_parse_draw(d, sizeof d, &dr));
        dev.x = 316; dev.y = 239; dev.w = 4; dev.h = 1; dev.cursor = 0;
        CHECK(gp_decode_deflate_draw(&dr, &inflater, &sink));
        CHECK(dev.cursor == 4);
        CHECK(dev.fb[(239 * GP_WIDTH + 316) * 2] == 0xFF && dev.fb[(239 * GP_WIDTH + 319) * 2 + 1] == 0xFF);
        /* Not four pixels' worth, a byte short, a byte too many, a block
         * type that does not exist, no data, out of bounds: nothing reaches
         * the sink. */
        dev.cursor = 0;
        gp_wr16(d + 4, 3);
        CHECK(gp_parse_draw(d, sizeof d, &dr) && !gp_decode_deflate_draw(&dr, &inflater, &sink));
        gp_wr16(d + 4, 4);
        CHECK(gp_parse_draw(d, sizeof d - 1, &dr) && !gp_decode_deflate_draw(&dr, &inflater, &sink));
        uint8_t longer[sizeof d + 1];
        memcpy(longer, d, sizeof d);
        longer[sizeof d] = 0;
        CHECK(gp_parse_draw(longer, sizeof longer, &dr) && !gp_decode_deflate_draw(&dr, &inflater, &sink));
        d[9] = 0xFF;
        CHECK(gp_parse_draw(d, sizeof d, &dr) && !gp_decode_deflate_draw(&dr, &inflater, &sink));
        d[9] = stream[0];
        CHECK(!gp_parse_draw(d, 9, &dr));
        gp_wr16(d, 317);
        CHECK(!gp_parse_draw(d, sizeof d, &dr));
        CHECK(dev.cursor == 0);
        /* The other decoders leave a DEFLATE565 DRAW alone. */
        gp_wr16(d, 316);
        CHECK(gp_parse_draw(d, sizeof d, &dr) && !gp_decode_jpeg_draw(&dr, dev.fb, &sink));
        gp_decode_draw(&dr, &sink);
        CHECK(dev.cursor == 0);
    }

    /* DEFLATE565 is drawn in one pass. 6000 pixels of one colour as a
     * stored block of two bytes and 39 matches of 258 at distance 2, then,
     * instead of the rest, a match that reaches back past the start: the
     * fault is found 10064 bytes in, so two full windows (4096 pixels) have
     * been drawn and nothing after them. The same stream cut after one
     * match draws nothing. */
    {
        static device_t dev;
        static gz_t inflater;
        uint8_t d[9 + 96];
        size_t n = 9;
        gp_draw_t dr;
        gp_sink_t sink = {&dev, sink_pixels, sink_fill};
        gp_wr16(d, 0); gp_wr16(d + 2, 0); gp_wr16(d + 4, 100); gp_wr16(d + 6, 60);
        d[8] = GP_ENC_DEFLATE565;
        /* Stored, not final: 2 bytes 0x07 0xE0 (green). */
        d[n++] = 0x00; d[n++] = 0x02; d[n++] = 0x00; d[n++] = 0xFD; d[n++] = 0xFF; d[n++] = 0x07; d[n++] = 0xE0;
        /* Fixed block, final. Bits go in from bit 0; codes most significant
         * bit first. Length 258 is symbol 285 (8 bits 11000101), distance 2
         * is symbol 1 (5 bits 00001), distance 4097 is symbol 24 (11000)
         * and 11 extra bits. */
        uint32_t acc = 0;
        int nb = 0;
#define PUT_BITS(value, count)                                          \
    do {                                                                \
        acc |= (uint32_t)(value) << nb;                                 \
        nb += (count);                                                  \
        while (nb >= 8) { d[n++] = (uint8_t)acc; acc >>= 8; nb -= 8; }   \
    } while (0)
#define PUT_CODE(code, count)                                           \
    do {                                                                \
        for (int b_ = (count) - 1; b_ >= 0; b_--) PUT_BITS(((code) >> b_) & 1, 1); \
    } while (0)
        PUT_BITS(1, 1); /* final */
        PUT_BITS(1, 2); /* fixed */
        for (int i = 0; i < 39; i++) {
            PUT_CODE(0xC5, 8); /* length 258 */
            PUT_CODE(1, 5);    /* distance 2 */
        }
        PUT_CODE(0xC5, 8);
        PUT_CODE(24, 5);
        PUT_BITS(0, 11); /* distance 4097: further back than the window */
        PUT_CODE(0, 7);  /* end of block */
        if (nb) PUT_BITS(0, 8 - nb);
        CHECK(n <= sizeof d);
        CHECK(gp_parse_draw(d, n, &dr));
        dev.x = 0; dev.y = 0; dev.w = 100; dev.h = 60; dev.cursor = 0;
        CHECK(!gp_decode_deflate_draw(&dr, &inflater, &sink));
        CHECK(dev.cursor == 4096);
        /* Pixel 4095 is at 95,40 in the rectangle; 4096 was not drawn. */
        CHECK(dev.fb[0] == 0x07 && dev.fb[1] == 0xE0);
        CHECK(dev.fb[(40 * GP_WIDTH + 95) * 2] == 0x07 && dev.fb[(40 * GP_WIDTH + 95) * 2 + 1] == 0xE0);
        CHECK(dev.fb[(40 * GP_WIDTH + 96) * 2] == 0 && dev.fb[(40 * GP_WIDTH + 96) * 2 + 1] == 0);
        dev.cursor = 0;
        CHECK(gp_parse_draw(d, 9 + 7 + 3, &dr) && !gp_decode_deflate_draw(&dr, &inflater, &sink));
        CHECK(dev.cursor == 0);
#undef PUT_BITS
#undef PUT_CODE
    }

    /* SCROLL: an offset on the screen, two bytes. */
    {
        uint8_t b[3] = {0x3F, 0x01, 0xEE};
        uint16_t offset = 9;
        CHECK(gp_parse_scroll(b, 2, &offset) && offset == 319);
        CHECK(gp_parse_scroll(b, 3, &offset) && offset == 319); /* trailing bytes are ignored */
        CHECK(!gp_parse_scroll(b, 1, &offset));
        b[0] = 0x40; /* 320: not a column */
        CHECK(!gp_parse_scroll(b, 2, &offset) && offset == 319);
        b[0] = 0; b[1] = 0;
        CHECK(gp_parse_scroll(b, 2, &offset) && offset == 0);
    }

    /* Line speed: accepted rates, probation, silence, BYE. */
    {
        gp_speed_t sp;
        gp_speed_init(&sp, 2000000);
        CHECK(sp.baud == GP_DEFAULT_BAUD && gp_speed_poll(&sp, 100000) == 0);
        CHECK(gp_speed_request(&sp, 3000000) == GP_SPEED_UNSUPPORTED && sp.pending == 0);
        CHECK(gp_speed_request(&sp, 1234567) == GP_SPEED_UNSUPPORTED);
        CHECK(gp_speed_take_switch(&sp, 0) == 0);
        /* Switch, then nothing arrives: back to the default after probation. */
        CHECK(gp_speed_request(&sp, 2000000) == GP_SPEED_OK);
        CHECK(gp_speed_take_switch(&sp, 1000) == 2000000 && sp.baud == 2000000 && sp.on_probation);
        CHECK(gp_speed_poll(&sp, 1000 + GP_SPEED_PROBATION_MS - 1) == 0);
        CHECK(gp_speed_poll(&sp, 1000 + GP_SPEED_PROBATION_MS) == GP_DEFAULT_BAUD && sp.baud == GP_DEFAULT_BAUD);
        CHECK(gp_speed_poll(&sp, 99999) == 0);
        /* Switch, a packet arrives: kept while packets keep coming. */
        CHECK(gp_speed_request(&sp, 1500000) == GP_SPEED_OK);
        CHECK(gp_speed_take_switch(&sp, 5000) == 1500000);
        gp_speed_valid_packet(&sp, 5100);
        CHECK(!sp.on_probation);
        for (uint32_t t = 5100; t < 20000; t += 1000) {
            gp_speed_valid_packet(&sp, t);
            CHECK(gp_speed_poll(&sp, t + 999) == 0);
        }
        /* Then silence: back to the default. */
        CHECK(gp_speed_poll(&sp, 19100 + GP_SPEED_SILENCE_MS - 1) == 0);
        CHECK(gp_speed_poll(&sp, 19100 + GP_SPEED_SILENCE_MS) == GP_DEFAULT_BAUD);
        /* BYE at a fast rate switches back at once; at the default it is a no-op. */
        CHECK(gp_speed_request(&sp, 2000000) == GP_SPEED_OK && gp_speed_take_switch(&sp, 30000) == 2000000);
        CHECK(gp_speed_bye(&sp) == GP_DEFAULT_BAUD && sp.baud == GP_DEFAULT_BAUD && gp_speed_bye(&sp) == 0);
        /* The default is always accepted, also without a faster rate on offer;
         * the millisecond clock may wrap. */
        gp_speed_init(&sp, 0);
        CHECK(gp_speed_request(&sp, 2000000) == GP_SPEED_UNSUPPORTED);
        CHECK(gp_speed_request(&sp, GP_DEFAULT_BAUD) == GP_SPEED_OK);
        gp_speed_init(&sp, 2000000);
        CHECK(gp_speed_request(&sp, 2000000) == GP_SPEED_OK && gp_speed_take_switch(&sp, 0xFFFFFF00u) == 2000000);
        CHECK(gp_speed_poll(&sp, 0x100) == 0);
        CHECK(gp_speed_poll(&sp, 0xFFFFFF00u + GP_SPEED_PROBATION_MS) == GP_DEFAULT_BAUD);
        /* Base rate: bytes that never make a packet move the device through
         * gp_base_rates until a packet is valid; silence moves nothing. */
        gp_speed_init(&sp, 2000000);
        CHECK(sp.base == GP_DEFAULT_BAUD && !sp.locked);
        CHECK(gp_speed_undecoded(&sp, 1000) == 0);                       /* first sign */
        CHECK(gp_speed_undecoded(&sp, 1000 + GP_HUNT_DWELL_MS - 1) == 0);
        CHECK(gp_speed_undecoded(&sp, 1000 + GP_HUNT_DWELL_MS) == 460800 && sp.base == 460800 && sp.baud == 460800);
        CHECK(gp_speed_poll(&sp, 5000) == 0);                            /* silence: stays */
        CHECK(gp_speed_undecoded(&sp, 5000) == 0);                       /* a new incident starts its own clock */
        CHECK(gp_speed_undecoded(&sp, 5100) == 0);
        CHECK(gp_speed_undecoded(&sp, 5200) == 230400);
        CHECK(gp_speed_undecoded(&sp, 5300) == 0 && gp_speed_undecoded(&sp, 5450) == 115200);
        CHECK(gp_speed_undecoded(&sp, 5500) == 0 && gp_speed_undecoded(&sp, 5650) == GP_DEFAULT_BAUD); /* round again */
        CHECK(gp_speed_undecoded(&sp, 5700) == 0 && gp_speed_undecoded(&sp, 5850) == 460800);
        /* A valid packet locks the rate: a burst of noise no longer moves it. */
        gp_speed_valid_packet(&sp, 6000);
        CHECK(sp.locked && !sp.noisy);
        CHECK(gp_speed_undecoded(&sp, 6100) == 0);
        CHECK(gp_speed_undecoded(&sp, 6100 + GP_HUNT_LOCKED_MS - 1) == 0);
        gp_speed_valid_packet(&sp, 7200);                                /* a long packet completes */
        CHECK(gp_speed_undecoded(&sp, 7300) == 0 && gp_speed_undecoded(&sp, 7300 + GP_HUNT_LOCKED_MS - 1) == 0);
        /* Undecodable bytes far apart are separate incidents. */
        gp_speed_valid_packet(&sp, 10000);
        CHECK(gp_speed_undecoded(&sp, 10100) == 0);
        CHECK(gp_speed_undecoded(&sp, 10100 + GP_HUNT_STALE_MS + 1) == 0);
        CHECK(gp_speed_undecoded(&sp, 10100 + GP_HUNT_STALE_MS + GP_HUNT_LOCKED_MS) == 0);
        /* An idle host's 1 s heartbeat at another rate is one incident. */
        gp_speed_valid_packet(&sp, 12700);
        CHECK(sp.base == 460800 && gp_speed_undecoded(&sp, 13000) == 0 && gp_speed_undecoded(&sp, 14000) == 230400);
        CHECK(gp_speed_undecoded(&sp, 15000) == 0 && gp_speed_undecoded(&sp, 16000) == 115200);
        CHECK(gp_speed_undecoded(&sp, 17000) == 0 && gp_speed_undecoded(&sp, 18000) == GP_DEFAULT_BAUD);
        CHECK(gp_speed_undecoded(&sp, 18100) == 0 && gp_speed_undecoded(&sp, 18300) == 460800);
        /* A host that moved away: a second of garbage, then the device follows. */
        gp_speed_valid_packet(&sp, 20000);
        CHECK(gp_speed_undecoded(&sp, 20100) == 0 && gp_speed_undecoded(&sp, 20600) == 0);
        CHECK(gp_speed_undecoded(&sp, 20100 + GP_HUNT_LOCKED_MS) == 230400 && !sp.locked);
        /* Faster rates start from, and fall back to, the base rate. */
        gp_speed_valid_packet(&sp, 30000);
        CHECK(sp.base == 230400 && gp_speed_supported(&sp, 230400) && !gp_speed_supported(&sp, 460800));
        CHECK(gp_speed_request(&sp, 2000000) == GP_SPEED_OK && gp_speed_take_switch(&sp, 30100) == 2000000 && sp.on_probation);
        CHECK(gp_speed_undecoded(&sp, 30200) == 0 && gp_speed_undecoded(&sp, 31000) == 0); /* not while faster */
        CHECK(gp_speed_poll(&sp, 30100 + GP_SPEED_PROBATION_MS) == 230400 && sp.baud == 230400 && sp.base == 230400);
        CHECK(gp_speed_request(&sp, 1500000) == GP_SPEED_OK && gp_speed_take_switch(&sp, 40000) == 1500000);
        CHECK(gp_speed_bye(&sp) == 230400 && !sp.locked);
        /* After BYE the next host is followed at once. */
        CHECK(gp_speed_undecoded(&sp, 41000) == 0 && gp_speed_undecoded(&sp, 41000 + GP_HUNT_DWELL_MS) == 115200);
        /* Wraparound of the millisecond clock. */
        gp_speed_init(&sp, 0);
        CHECK(gp_speed_undecoded(&sp, 0xFFFFFFF0u) == 0 && gp_speed_undecoded(&sp, 0xFFFFFFF0u + GP_HUNT_DWELL_MS) == 460800);
        /* INFO carries max_baud at offset 34. */
        gp_info_t info = {0};
        uint8_t raw[GP_INFO_SIZE];
        info.max_baud = 2000000;
        info.features = GP_FEATURE_SCROLL;
        gp_write_info(&info, raw);
        CHECK(GP_INFO_SIZE == 38 && gp_rd32(raw + 34) == 2000000);
        /* ... and the features byte at offset 25, zero before firmware 0.5. */
        CHECK(raw[25] == 1 && GP_SCROLL == 0x10);
        /* An image for another board than the ESP32-2432S024 appends the
         * board right after max_baud (the Swift host reads it at 38). */
        CHECK(GP_INFO_BOARD_SIZE == GP_INFO_SIZE + 1 && GP_BOARD_2432S024 == 0 && GP_BOARD_2432S028 == 1);
    }

    if (failures) {
        fprintf(stderr, "selftest: %d failures\n", failures);
        return 1;
    }
    printf("selftest ok\n");
    return 0;
}

int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "--selftest") == 0) return selftest();
    if (argc == 3) return replay(argv[1], argv[2]);
    fprintf(stderr, "usage: replay STREAM OUT.fb | replay --selftest\n");
    return 2;
}
