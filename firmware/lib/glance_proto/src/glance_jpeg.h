/*
 * Baseline JPEG decoding for the Glance board: the JPEG pixel encoding of a
 * DRAW (docs/protocol.md, section 4) and, for tests, plain baseline JFIF
 * files. Portable C99 with no allocation and no platform dependencies: the
 * firmware, the host conformance harness (firmware/host/replay.c) and the
 * fuzzer (firmware/host/jpegtest.c) compile this same file.
 *
 * The integer arithmetic (IDCT, colour conversion, clamps) is part of the
 * protocol: the Swift VirtualBoard (GlanceCore JPEGDecoder) does exactly
 * the same and the conformance test compares the two pixel for pixel.
 */
#ifndef GLANCE_JPEG_H
#define GLANCE_JPEG_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Largest JPEG DRAW in pixels. The device decodes a whole DRAW into a
 * buffer of this many RGB565 pixels before it touches the panel. */
#define GJ_MAX_PIXELS 16384
/* Bytes before the entropy-coded data in a JPEG DRAW: mode, qY, qC. */
#define GJ_WIRE_HEADER 3

enum { GJ_MODE_420 = 0, GJ_MODE_444 = 1 };

/* A Huffman table ready for decoding. */
typedef struct {
    uint16_t lut[512];     /* 9-bit lookahead: (length << 8) | symbol, 0 = longer code */
    int32_t maxcode[17];   /* largest code of each length, -1 if none */
    int32_t valptr[17];    /* index into vals of the first code of each length */
    int32_t mincode[17];
    uint8_t vals[256];
} gj_huff_t;

/* One baseline scan: three components (Y, Cb, Cr) interleaved, Y sampled
 * 2x2 (4:2:0) or 1x1 (4:4:4), chroma 1x1, no restart markers. */
typedef struct {
    uint16_t width, height;
    uint8_t subsampled;          /* 1: 4:2:0, 0: 4:4:4 */
    uint16_t quant[2][64];       /* in zigzag order, 1..255 */
    uint8_t comp_quant[3];       /* quant table per component (0 or 1) */
    const gj_huff_t *dc[3];      /* per component */
    const gj_huff_t *ac[3];
    const uint8_t *scan;         /* entropy-coded data, 0xFF stuffed */
    size_t scan_len;
} gj_image_t;

/* Builds a decoding table from a JPEG DHT spec (counts per code length,
 * then the symbols). Returns false for an over-full or malformed spec. */
bool gj_huff_build(gj_huff_t *h, const uint8_t bits[16], const uint8_t *vals, size_t nvals);

/* IJG quality scaling of a base table (natural order) into zigzag order. */
void gj_quant_table(const uint8_t base[64], int quality, uint16_t out_zigzag[64]);

/* Decodes a scan into width * height big-endian RGB565 pixels (2 bytes
 * each, row-major). Returns false if the data is malformed in any way; out
 * may then hold anything, but nothing outside it is ever read or written. */
bool gj_decode(const gj_image_t *img, uint8_t *out_be565);

/* Cheap checks of a JPEG DRAW's data (header, size): what can be known
 * without decoding. gj_decode_wire does them again. */
bool gj_wire_check(const uint8_t *data, size_t len, uint16_t w, uint16_t h);

/* Decodes the data of a JPEG DRAW of w x h pixels into out
 * (w * h * 2 bytes). False for anything malformed. */
bool gj_decode_wire(const uint8_t *data, size_t len, uint16_t w, uint16_t h, uint8_t *out_be565);

/* Parses a baseline JFIF file with the layout gj_image_t describes (used by
 * the host tests to check the decoder against other encoders). `tables`
 * receives up to four Huffman tables the image points into. */
bool gj_parse_jfif(const uint8_t *file, size_t len, gj_image_t *img, gj_huff_t tables[4]);

/* The standard tables of ITU T.81 Annex K. */
extern const uint8_t gj_std_luma_quant[64];
extern const uint8_t gj_std_chroma_quant[64];
extern const uint8_t gj_zigzag[64]; /* zigzag index -> natural index */

#ifdef __cplusplus
}
#endif

#endif
