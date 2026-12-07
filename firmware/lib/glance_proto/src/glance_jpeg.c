/*
 * Baseline JPEG decoder for Glance. See glance_jpeg.h and docs/protocol.md.
 *
 * The integer IDCT follows stb_image's (Sean Barrett, public domain or MIT,
 * see firmware/lib/glance_proto/THIRD_PARTY.md), which follows the IJG's
 * jidctint "islow" algorithm with 12-bit constants. Everything else is
 * written for Glance. The Swift JPEGDecoder mirrors this file operation for
 * operation; change both or neither.
 */
#include "glance_jpeg.h"

#include <string.h>

/* The firmware builds with -Os; the decoder's inner loops are worth -O2. */
#if defined(__GNUC__) && !defined(__clang__)
#define GJ_HOT __attribute__((optimize("O2")))
#else
#define GJ_HOT
#endif

const uint8_t gj_zigzag[64] = {
    0,  1,  8,  16, 9,  2,  3,  10, 17, 24, 32, 25, 18, 11, 4,  5,  12, 19, 26, 33, 40, 48,
    41, 34, 27, 20, 13, 6,  7,  14, 21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23,
    30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63,
};

const uint8_t gj_std_luma_quant[64] = {
    16, 11, 10, 16, 24,  40,  51,  61,  12, 12, 14, 19, 26,  58,  60,  55,
    14, 13, 16, 24, 40,  57,  69,  56,  14, 17, 22, 29, 51,  87,  80,  62,
    18, 22, 37, 56, 68,  109, 103, 77,  24, 35, 55, 64, 81,  104, 113, 92,
    49, 64, 78, 87, 103, 121, 120, 101, 72, 92, 95, 98, 112, 100, 103, 99,
};

const uint8_t gj_std_chroma_quant[64] = {
    17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99, 24, 26, 56, 99, 99, 99,
    99, 99, 47, 66, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
};

/* ITU T.81 Annex K.3. */
static const uint8_t dc_luma_bits[16] = {0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0};
static const uint8_t dc_chroma_bits[16] = {0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0};
static const uint8_t dc_vals[12] = {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11};
static const uint8_t ac_luma_bits[16] = {0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 0x7d};
static const uint8_t ac_luma_vals[162] = {
    0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61, 0x07, 0x22, 0x71,
    0x14, 0x32, 0x81, 0x91, 0xa1, 0x08, 0x23, 0x42, 0xb1, 0xc1, 0x15, 0x52, 0xd1, 0xf0, 0x24, 0x33, 0x62, 0x72,
    0x82, 0x09, 0x0a, 0x16, 0x17, 0x18, 0x19, 0x1a, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2a, 0x34, 0x35, 0x36, 0x37,
    0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59,
    0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x83,
    0x84, 0x85, 0x86, 0x87, 0x88, 0x89, 0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3,
    0xa4, 0xa5, 0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3,
    0xc4, 0xc5, 0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda, 0xe1, 0xe2,
    0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf1, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8, 0xf9, 0xfa,
};
static const uint8_t ac_chroma_bits[16] = {0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 0x77};
static const uint8_t ac_chroma_vals[162] = {
    0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, 0x51, 0x07, 0x61, 0x71, 0x13, 0x22,
    0x32, 0x81, 0x08, 0x14, 0x42, 0x91, 0xa1, 0xb1, 0xc1, 0x09, 0x23, 0x33, 0x52, 0xf0, 0x15, 0x62, 0x72, 0xd1,
    0x0a, 0x16, 0x24, 0x34, 0xe1, 0x25, 0xf1, 0x17, 0x18, 0x19, 0x1a, 0x26, 0x27, 0x28, 0x29, 0x2a, 0x35, 0x36,
    0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58,
    0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a,
    0x82, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89, 0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a,
    0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba,
    0xc2, 0xc3, 0xc4, 0xc5, 0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda,
    0xe2, 0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8, 0xf9, 0xfa,
};

/* ---- tables -------------------------------------------------------------- */

bool gj_huff_build(gj_huff_t *h, const uint8_t bits[16], const uint8_t *vals, size_t nvals) {
    memset(h, 0, sizeof *h);
    size_t total = 0;
    for (int l = 0; l < 16; l++) total += bits[l];
    if (total == 0 || total > 256 || total > nvals) return false;
    memcpy(h->vals, vals, total);
    int32_t code = 0;
    int32_t k = 0;
    for (int l = 1; l <= 16; l++) {
        int n = bits[l - 1];
        h->valptr[l] = k;
        h->mincode[l] = code;
        if (n == 0) {
            h->maxcode[l] = -1;
        } else {
            for (int i = 0; i < n; i++, k++, code++) {
                /* More codes than fit in l bits is a broken table. */
                if (code >= (1 << l)) return false;
                if (l <= 9) {
                    int shift = 9 - l;
                    for (int j = 0; j < (1 << shift); j++) h->lut[(code << shift) | j] = (uint16_t)((l << 8) | h->vals[k]);
                }
            }
            h->maxcode[l] = code - 1;
        }
        code <<= 1;
    }
    return true;
}

void gj_quant_table(const uint8_t base[64], int quality, uint16_t out[64]) {
    if (quality < 1) quality = 1;
    if (quality > 100) quality = 100;
    int scale = quality < 50 ? 5000 / quality : 200 - quality * 2;
    for (int i = 0; i < 64; i++) {
        int q = (base[gj_zigzag[i]] * scale + 50) / 100;
        if (q < 1) q = 1;
        if (q > 255) q = 255;
        out[i] = (uint16_t)q;
    }
}

/* ---- bit reader ------------------------------------------------------------ */

typedef struct {
    const uint8_t *p, *end;
    uint32_t acc;   /* next bits, MSB first */
    int nbits;      /* valid bits in acc (past the end they are zeros) */
    uint32_t used;  /* bits consumed so far */
} gj_bits_t;

static inline void fill(gj_bits_t *b) {
    while (b->nbits <= 24) {
        uint32_t byte = 0;
        if (b->p < b->end) {
            byte = *b->p++;
            if (byte == 0xFF) b->p++; /* the stuffed 0x00, checked by the prescan */
        }
        b->acc |= byte << (24 - b->nbits);
        b->nbits += 8;
    }
}

static inline uint32_t take(gj_bits_t *b, int n) {
    if (n == 0) return 0;
    fill(b);
    uint32_t v = b->acc >> (32 - n);
    b->acc <<= n;
    b->nbits -= n;
    b->used += (uint32_t)n;
    return v;
}

/* Returns the symbol, or -1 for a code that is not in the table. */
static inline int huff_decode(gj_bits_t *b, const gj_huff_t *h) {
    fill(b);
    uint16_t e = h->lut[b->acc >> 23];
    if (e) {
        int len = e >> 8;
        b->acc <<= len;
        b->nbits -= len;
        b->used += (uint32_t)len;
        return e & 0xFF;
    }
    uint32_t code16 = b->acc >> 16;
    for (int l = 10; l <= 16; l++) {
        int32_t code = (int32_t)(code16 >> (16 - l));
        if (code <= h->maxcode[l]) {
            b->acc <<= l;
            b->nbits -= l;
            b->used += (uint32_t)l;
            return h->vals[h->valptr[l] + code - h->mincode[l]];
        }
    }
    return -1;
}

static inline int extend(uint32_t v, int s) {
    return s == 0 ? 0 : (v < (1u << (s - 1)) ? (int)v - (1 << s) + 1 : (int)v);
}

static inline int clamp_coef(int v) { return v < -2048 ? -2048 : v > 2047 ? 2047 : v; }

/* ---- IDCT -------------------------------------------------------------------- */

#define GJ_IDCT_1D(s0, s1, s2, s3, s4, s5, s6, s7)  \
    int t0, t1, t2, t3, p1, p2, p3, p4, p5, x0, x1, x2, x3; \
    p2 = s2;                                    \
    p3 = s6;                                    \
    p1 = (p2 + p3) * 2217;                      \
    t2 = p1 + p3 * -7567;                       \
    t3 = p1 + p2 * 3135;                        \
    p2 = s0;                                    \
    p3 = s4;                                    \
    t0 = (p2 + p3) * 4096;                      \
    t1 = (p2 - p3) * 4096;                      \
    x0 = t0 + t3;                               \
    x3 = t0 - t3;                               \
    x1 = t1 + t2;                               \
    x2 = t1 - t2;                               \
    t0 = s7;                                    \
    t1 = s5;                                    \
    t2 = s3;                                    \
    t3 = s1;                                    \
    p3 = t0 + t2;                               \
    p4 = t1 + t3;                               \
    p1 = t0 + t3;                               \
    p2 = t1 + t2;                               \
    p5 = (p3 + p4) * 4816;                      \
    t0 = t0 * 1223;                             \
    t1 = t1 * 8410;                             \
    t2 = t2 * 12586;                            \
    t3 = t3 * 6149;                             \
    p1 = p5 + p1 * -3685;                       \
    p2 = p5 + p2 * -10497;                      \
    p3 = p3 * -8034;                            \
    p4 = p4 * -1597;                            \
    t3 += p1 + p4;                              \
    t2 += p2 + p3;                              \
    t1 += p2 + p4;                              \
    t0 += p1 + p3;

static inline uint8_t clamp8(int v) { return (uint8_t)(v < 0 ? 0 : v > 255 ? 255 : v); }

/* Coefficients in natural order, each within -2048..2047 (that bound keeps
 * every intermediate below 2^31). Writes 8x8 samples with the given stride. */
static GJ_HOT void idct_block(const int *d, uint8_t *out, int stride) {
    int val[64];
    for (int i = 0; i < 8; i++) {
        const int *c = d + i;
        int *v = val + i;
        if (c[8] == 0 && c[16] == 0 && c[24] == 0 && c[32] == 0 && c[40] == 0 && c[48] == 0 && c[56] == 0) {
            int dc = c[0] * 4;
            v[0] = v[8] = v[16] = v[24] = v[32] = v[40] = v[48] = v[56] = dc;
        } else {
            GJ_IDCT_1D(c[0], c[8], c[16], c[24], c[32], c[40], c[48], c[56])
            x0 += 512; x1 += 512; x2 += 512; x3 += 512;
            v[0] = (x0 + t3) >> 10;
            v[56] = (x0 - t3) >> 10;
            v[8] = (x1 + t2) >> 10;
            v[48] = (x1 - t2) >> 10;
            v[16] = (x2 + t1) >> 10;
            v[40] = (x2 - t1) >> 10;
            v[24] = (x3 + t0) >> 10;
            v[32] = (x3 - t0) >> 10;
        }
    }
    for (int i = 0; i < 8; i++) {
        const int *v = val + i * 8;
        uint8_t *o = out + i * stride;
        GJ_IDCT_1D(v[0], v[1], v[2], v[3], v[4], v[5], v[6], v[7])
        x0 += 65536 + (128 << 17);
        x1 += 65536 + (128 << 17);
        x2 += 65536 + (128 << 17);
        x3 += 65536 + (128 << 17);
        o[0] = clamp8((x0 + t3) >> 17);
        o[7] = clamp8((x0 - t3) >> 17);
        o[1] = clamp8((x1 + t2) >> 17);
        o[6] = clamp8((x1 - t2) >> 17);
        o[2] = clamp8((x2 + t1) >> 17);
        o[5] = clamp8((x2 - t1) >> 17);
        o[3] = clamp8((x3 + t0) >> 17);
        o[4] = clamp8((x3 - t0) >> 17);
    }
}

/* ---- decoding ------------------------------------------------------------------ */

/* Decodes one block's coefficients into natural order. False on a bad code. */
static GJ_HOT bool decode_block(gj_bits_t *b, const gj_huff_t *dc, const gj_huff_t *ac, const uint16_t *q, int *pred,
                                int *coef) {
    memset(coef, 0, 64 * sizeof(int));
    int s = huff_decode(b, dc);
    if (s < 0 || s > 11) return false;
    int v = *pred + extend(take(b, s), s);
    if (v < -2048 || v > 2047) return false;
    *pred = v;
    coef[0] = clamp_coef(v * q[0]);
    for (int k = 1; k < 64;) {
        int rs = huff_decode(b, ac);
        if (rs < 0) return false;
        int r = rs >> 4;
        s = rs & 15;
        if (s == 0) {
            if (r != 15) break; /* end of block */
            k += 16;
            if (k > 64) return false;
            continue;
        }
        k += r;
        if (k > 63 || s > 10) return false;
        coef[gj_zigzag[k]] = clamp_coef(extend(take(b, s), s) * q[k]);
        k++;
    }
    return true;
}

/* JFIF YCbCr to RGB, 16.16 fixed point, then RGB565 by truncation (as the
 * host converts its own pixels). */
static inline void put565(uint8_t *o, int y, int cb, int cr) {
    cb -= 128;
    cr -= 128;
    int r = y + ((91881 * cr + 32768) >> 16);
    int g = y + ((-22554 * cb - 46802 * cr + 32768) >> 16);
    int bl = y + ((116130 * cb + 32768) >> 16);
    uint8_t r8 = clamp8(r), g8 = clamp8(g), b8 = clamp8(bl);
    o[0] = (uint8_t)((r8 & 0xF8) | (g8 >> 5));
    o[1] = (uint8_t)(((g8 & 0x1C) << 3) | (b8 >> 3));
}

/* Validates 0xFF stuffing and returns the number of data bytes, or -1. */
static long prescan(const uint8_t *p, size_t len) {
    long n = 0;
    for (size_t i = 0; i < len; i++, n++) {
        if (p[i] == 0xFF) {
            if (i + 1 >= len || p[i + 1] != 0x00) return -1;
            i++;
        }
    }
    return n;
}

GJ_HOT bool gj_decode(const gj_image_t *img, uint8_t *out) {
    if (img->width == 0 || img->height == 0) return false;
    long nbytes = prescan(img->scan, img->scan_len);
    if (nbytes < 0) return false;
    const uint32_t total_bits = (uint32_t)nbytes * 8u;
    const int mcu = img->subsampled ? 16 : 8;
    const int cols = (img->width + mcu - 1) / mcu, rows = (img->height + mcu - 1) / mcu;
    gj_bits_t b = {img->scan, img->scan + img->scan_len, 0, 0, 0};
    int pred[3] = {0, 0, 0};
    int coef[64];
    uint8_t ys[256], cbs[64], crs[64];
    const uint16_t *qy = img->quant[img->comp_quant[0] & 1];
    const uint16_t *qcb = img->quant[img->comp_quant[1] & 1];
    const uint16_t *qcr = img->quant[img->comp_quant[2] & 1];
    const int w = img->width, h = img->height;
    for (int my = 0; my < rows; my++) {
        for (int mx = 0; mx < cols; mx++) {
            if (img->subsampled) {
                for (int i = 0; i < 4; i++) {
                    if (!decode_block(&b, img->dc[0], img->ac[0], qy, &pred[0], coef)) return false;
                    idct_block(coef, ys + (i >> 1) * 128 + (i & 1) * 8, 16);
                }
            } else {
                if (!decode_block(&b, img->dc[0], img->ac[0], qy, &pred[0], coef)) return false;
                idct_block(coef, ys, 8);
            }
            if (!decode_block(&b, img->dc[1], img->ac[1], qcb, &pred[1], coef)) return false;
            idct_block(coef, cbs, 8);
            if (!decode_block(&b, img->dc[2], img->ac[2], qcr, &pred[2], coef)) return false;
            idct_block(coef, crs, 8);
            /* Garbage gets no further than a few blocks past the end. */
            if (b.used > total_bits + 64) return false;

            const int x0 = mx * mcu, y0 = my * mcu;
            const int pw = w - x0 < mcu ? w - x0 : mcu, ph = h - y0 < mcu ? h - y0 : mcu;
            for (int y = 0; y < ph; y++) {
                uint8_t *o = out + ((size_t)(y0 + y) * w + x0) * 2;
                if (img->subsampled) {
                    const uint8_t *yr = ys + y * 16, *cbr = cbs + (y >> 1) * 8, *crr = crs + (y >> 1) * 8;
                    for (int x = 0; x < pw; x++, o += 2) put565(o, yr[x], cbr[x >> 1], crr[x >> 1]);
                } else {
                    const uint8_t *yr = ys + y * 8, *cbr = cbs + y * 8, *crr = crs + y * 8;
                    for (int x = 0; x < pw; x++, o += 2) put565(o, yr[x], cbr[x], crr[x]);
                }
            }
        }
    }
    /* Everything consumed, nothing left over but the final byte's padding. */
    return b.used <= total_bits && (b.used + 7) / 8 == (uint32_t)nbytes;
}

/* ---- the wire form ---------------------------------------------------------------- */

static gj_huff_t std_tables[4];
static bool std_ready = false;

static void std_init(void) {
    if (std_ready) return;
    gj_huff_build(&std_tables[0], dc_luma_bits, dc_vals, sizeof dc_vals);
    gj_huff_build(&std_tables[1], ac_luma_bits, ac_luma_vals, sizeof ac_luma_vals);
    gj_huff_build(&std_tables[2], dc_chroma_bits, dc_vals, sizeof dc_vals);
    gj_huff_build(&std_tables[3], ac_chroma_bits, ac_chroma_vals, sizeof ac_chroma_vals);
    std_ready = true;
}

bool gj_wire_check(const uint8_t *data, size_t len, uint16_t w, uint16_t h) {
    if (len < GJ_WIRE_HEADER || w == 0 || h == 0) return false;
    if ((uint32_t)w * h > GJ_MAX_PIXELS) return false;
    if (data[0] > GJ_MODE_444) return false;
    if (data[1] < 1 || data[1] > 100 || data[2] < 1 || data[2] > 100) return false;
    return true;
}

bool gj_decode_wire(const uint8_t *data, size_t len, uint16_t w, uint16_t h, uint8_t *out) {
    if (!gj_wire_check(data, len, w, h)) return false;
    std_init();
    /* Quant tables are recomputed only when the qualities change. */
    static gj_image_t img;
    static uint8_t cached_qy = 0, cached_qc = 0;
    if (cached_qy != data[1]) {
        gj_quant_table(gj_std_luma_quant, data[1], img.quant[0]);
        cached_qy = data[1];
    }
    if (cached_qc != data[2]) {
        gj_quant_table(gj_std_chroma_quant, data[2], img.quant[1]);
        cached_qc = data[2];
    }
    img.width = w;
    img.height = h;
    img.subsampled = data[0] == GJ_MODE_420;
    img.comp_quant[0] = 0;
    img.comp_quant[1] = img.comp_quant[2] = 1;
    img.dc[0] = &std_tables[0];
    img.ac[0] = &std_tables[1];
    img.dc[1] = img.dc[2] = &std_tables[2];
    img.ac[1] = img.ac[2] = &std_tables[3];
    img.scan = data + GJ_WIRE_HEADER;
    img.scan_len = len - GJ_WIRE_HEADER;
    return gj_decode(&img, out);
}

/* ---- JFIF files (tests) --------------------------------------------------------------- */

static uint16_t be16(const uint8_t *p) { return (uint16_t)(p[0] << 8 | p[1]); }

bool gj_parse_jfif(const uint8_t *f, size_t len, gj_image_t *img, gj_huff_t tables[4]) {
    memset(img, 0, sizeof *img);
    if (len < 4 || f[0] != 0xFF || f[1] != 0xD8) return false;
    bool have_quant[4] = {false, false, false, false};
    uint16_t quant[4][64];
    bool have_huff[4] = {false, false, false, false}; /* dc0 dc1 ac0 ac1 */
    int comp_ids[3] = {-1, -1, -1}, comp_q[3] = {0, 0, 0};
    bool frame = false;
    size_t i = 2;
    while (i + 4 <= len) {
        if (f[i] != 0xFF) return false;
        uint8_t marker = f[i + 1];
        if (marker == 0xFF) { i++; continue; }
        size_t seg = be16(f + i + 2);
        if (seg < 2 || i + 2 + seg > len) return false;
        const uint8_t *s = f + i + 4;
        size_t n = seg - 2;
        switch (marker) {
        case 0xDB: /* DQT */
            for (size_t k = 0; k < n;) {
                int pq = s[k] >> 4, tq = s[k] & 15;
                if (pq != 0 || tq > 3 || k + 65 > n) return false;
                for (int j = 0; j < 64; j++) quant[tq][j] = s[k + 1 + j];
                have_quant[tq] = true;
                k += 65;
            }
            break;
        case 0xC4: /* DHT */
            for (size_t k = 0; k < n;) {
                if (k + 17 > n) return false;
                int tc = s[k] >> 4, th = s[k] & 15;
                if (tc > 1 || th > 1) return false;
                size_t count = 0;
                for (int j = 0; j < 16; j++) count += s[k + 1 + j];
                if (k + 17 + count > n) return false;
                if (!gj_huff_build(&tables[tc * 2 + th], s + k + 1, s + k + 17, count)) return false;
                have_huff[tc * 2 + th] = true;
                k += 17 + count;
            }
            break;
        case 0xC0: { /* SOF0, baseline */
            if (n < 15 || s[0] != 8 || s[5] != 3) return false;
            img->height = be16(s + 1);
            img->width = be16(s + 3);
            for (int c = 0; c < 3; c++) {
                comp_ids[c] = s[6 + c * 3];
                int hv = s[7 + c * 3];
                comp_q[c] = s[8 + c * 3];
                if (comp_q[c] > 3) return false;
                if (c == 0) {
                    if (hv == 0x22) img->subsampled = 1;
                    else if (hv == 0x11) img->subsampled = 0;
                    else return false;
                } else if (hv != 0x11) {
                    return false;
                }
            }
            frame = true;
            break;
        }
        case 0xC1: case 0xC2: case 0xC3: case 0xC5: case 0xC6: case 0xC7:
        case 0xC9: case 0xCA: case 0xCB: case 0xCD: case 0xCE: case 0xCF:
            return false; /* not baseline */
        case 0xDD: /* DRI */
            if (n < 2 || be16(s) != 0) return false;
            break;
        case 0xDA: { /* SOS */
            if (!frame || n < 1 || s[0] != 3 || n < 1 + 3 * 2 + 3) return false;
            for (int c = 0; c < 3; c++) {
                if (s[1 + c * 2] != comp_ids[c]) return false;
                int td = s[2 + c * 2] >> 4, ta = s[2 + c * 2] & 15;
                if (td > 1 || ta > 1 || !have_huff[td] || !have_huff[2 + ta]) return false;
                img->dc[c] = &tables[td];
                img->ac[c] = &tables[2 + ta];
            }
            /* Only tables 0 (luma) and 1 (chroma) are kept, by component. */
            int used[2] = {-1, -1};
            for (int c = 0; c < 3; c++) {
                if (!have_quant[comp_q[c]]) return false;
                int slot = c == 0 ? 0 : 1;
                if (used[slot] >= 0 && used[slot] != comp_q[c]) return false;
                used[slot] = comp_q[c];
                memcpy(img->quant[slot], quant[comp_q[c]], sizeof quant[0]);
                img->comp_quant[c] = (uint8_t)slot;
            }
            size_t start = i + 2 + seg;
            /* The scan runs to the next marker that is not stuffing (EOI). */
            size_t end = start;
            while (end + 1 < len && !(f[end] == 0xFF && f[end + 1] != 0x00)) end++;
            if (end + 1 >= len) end = len;
            img->scan = f + start;
            img->scan_len = end - start;
            return img->width > 0 && img->height > 0;
        }
        default:
            break; /* APPn, COM and the like */
        }
        i += 2 + seg;
    }
    return false;
}
