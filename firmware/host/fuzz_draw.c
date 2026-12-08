/*
 * libFuzzer target for a DRAW as the board receives it (lib/glance_proto):
 * the input is a DRAW payload; it is framed with a valid CRC first, so the
 * mutations reach gp_parse_draw and the RLE/RAW, JPEG and DEFLATE decoders
 * instead of dying at the CRC. Checks that a DRAW that parses fills exactly
 * w*h pixels. Built and run by scripts/test-protocol.sh when clang has
 * -fsanitize=fuzzer; seeds are the JPEG and DEFLATE corpus
 * `glance-proto conformance` writes.
 */
#include <stdlib.h>
#include <string.h>
#include "glance_proto.h"
#include "glance_jpeg.h"
static size_t got;
static void px(void *c, const uint8_t *be, size_t n) { (void)c; volatile uint8_t x = 0; for (size_t i = 0; i < n * 2; i++) x ^= be[i]; got += n; }
static void fl(void *c, uint16_t v, size_t n) { (void)c; (void)v; got += n; }
int LLVMFuzzerTestOneInput(const uint8_t *data, size_t len) {
    if (len > GP_MAX_PAYLOAD) return 0;
    static uint8_t enc[GP_MAX_ENCODED + 1];
    size_t n = gp_encode_packet(0x02, data, len, enc);
    if (!n) return 0;
    gp_framer_t *f = malloc(sizeof *f); gp_framer_init(f);
    gp_packet_t p; gp_result_t r = GP_NONE;
    for (size_t i = 0; i < n; i++) r = gp_framer_push(f, enc[i], &p);
    if (r == GP_PACKET) {
        uint8_t *copy = malloc(p.len ? p.len : 1); memcpy(copy, p.payload, p.len);
        gp_draw_t d;
        if (gp_parse_draw(copy, p.len, &d)) {
            got = 0;
            if (d.encoding == GP_ENC_JPEG) {
                uint8_t *buf = malloc(GJ_MAX_PIXELS * 2);
                gp_sink_t s = {0, px, fl};
                if (gp_decode_jpeg_draw(&d, buf, &s) && got != (size_t)d.w * d.h) abort();
                free(buf);
            } else if (d.encoding == GP_ENC_DEFLATE565) {
                gz_t *z = malloc(sizeof *z);
                gz_init(z);
                gp_sink_t s = {0, px, fl};
                /* One pass: a bad stream has drawn whole windows, never the rest. */
                if (gp_decode_deflate_draw(&d, z, &s) ? got != (size_t)d.w * d.h
                                                      : (got % (GZ_WINDOW / 2) != 0 || got > (size_t)d.w * d.h)) abort();
                free(z);
            } else {
                gp_sink_t s = {0, px, fl};
                gp_decode_draw(&d, &s);
                if (got != (size_t)d.w * d.h) abort();
            }
        }
        free(copy);
    }
    free(f);
    return 0;
}
