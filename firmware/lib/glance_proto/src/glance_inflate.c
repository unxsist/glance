/*
 * Raw DEFLATE decoder for Glance. See glance_inflate.h and docs/protocol.md,
 * section 4.2. Written for this project from RFC 1951; no code from zlib,
 * miniz or puff.
 *
 * Every table index is bounded by construction and every length by a check
 * before use, so malformed input ends in `false`, never in a stray access.
 * Keep `Inflate.swift` (GlanceProtocol) in step with this file: the two
 * must accept exactly the same streams.
 */
#include "glance_inflate.h"

#include <string.h>

#define WINDOW_MASK (GZ_WINDOW - 1u)

static const uint16_t length_base[29] = {3,  4,  5,  6,  7,  8,  9,  10, 11,  13,  15,  17,  19,  23, 27,
                                         31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258};
static const uint8_t length_extra[29] = {0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0};
static const uint16_t dist_base[30] = {1,   2,   3,   4,   5,   7,    9,    13,   17,   25,   33,   49,   65,    97,    129,
                                       193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577};
static const uint8_t dist_extra[30] = {0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13};
/* The order code length code lengths are sent in. */
static const uint8_t clen_order[19] = {16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15};

/* The four bits of a nibble in reverse order. */
static const uint8_t rev4[16] = {0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15};

/* ---- bits ------------------------------------------------------------------ */

/* Tops the bit buffer up to at least 25 bits, or to the end of the input.
 * Bits above nbits are always zero. */
static inline void refill(gz_t *z) {
    while (z->nbits <= 24 && z->in < z->end) {
        z->bits |= (uint32_t)*z->in++ << z->nbits;
        z->nbits += 8;
    }
}

/* Takes n bits (n <= 16). False when the input has run out. */
static inline bool take(gz_t *z, unsigned n, uint32_t *value) {
    refill(z);
    if (z->nbits < n) return false;
    *value = z->bits & ((1u << n) - 1u);
    z->bits >>= n;
    z->nbits -= n;
    return true;
}

/* ---- Huffman codes --------------------------------------------------------- */

/* Which code a set of lengths is for: the rules for an incomplete set differ. */
enum { CODE_LENGTHS, LITERALS, DISTANCES };

/* Builds the decoding tables for n code lengths (0 = symbol unused, at most
 * 15). `fast` has 1 << fast_bits entries, `symbol` room for n.
 *
 * An over-subscribed set is refused. An incomplete one is refused too,
 * with the two exceptions zlib's inflate makes, so that both take the same
 * streams: a literal or distance code that is a single code of one bit, and
 * a distance code with no codes at all (a block of literals only). A bit
 * pattern that no code owns is an error when it is met. */
static bool build(const uint8_t *lens, unsigned n, gz_counts_t *counts, uint16_t *symbol, uint16_t *fast,
                  unsigned fast_bits, int kind) {
    uint16_t *count = counts->count;
    uint16_t next[16], offset[16];
    memset(count, 0, sizeof counts->count);
    for (unsigned i = 0; i < n; i++) count[lens[i] & 15]++;
    count[0] = 0;
    unsigned longest = 0;
    int32_t left = 1;
    for (unsigned len = 1; len <= 15; len++) {
        left = left * 2 - (int32_t)count[len];
        if (left < 0) return false; /* over-subscribed */
        if (count[len]) longest = len;
    }
    if (longest == 0) {
        if (kind != DISTANCES) return false;
    } else if (left > 0 && (kind == CODE_LENGTHS || longest != 1)) {
        return false; /* incomplete */
    }
    /* First code and first symbol slot of each length. */
    uint32_t code = 0, slot = 0;
    for (unsigned len = 1; len <= 15; len++) {
        code = (code + count[len - 1]) << 1;
        next[len] = (uint16_t)code;
        offset[len] = (uint16_t)slot;
        slot += count[len];
    }
    memset(fast, 0, sizeof(uint16_t) << fast_bits);
    for (unsigned sym = 0; sym < n; sym++) {
        unsigned len = lens[sym] & 15;
        if (len == 0) continue;
        symbol[offset[len]++] = (uint16_t)sym;
        uint32_t c = next[len]++;
        if (len > fast_bits) continue;
        /* Codes are sent most significant bit first; the buffer is read
         * from bit 0. Reverse (a nibble at a time: this loop is most of
         * what a stream costs before its first byte), then fill every
         * entry that starts with it. */
        uint32_t r = ((uint32_t)rev4[c & 15u] << 12 | (uint32_t)rev4[(c >> 4) & 15u] << 8 |
                      (uint32_t)rev4[(c >> 8) & 15u] << 4 | rev4[(c >> 12) & 15u]) >> (16 - len);
        uint16_t entry = (uint16_t)((len << 9) | sym);
        for (uint32_t at = r; at < (1u << fast_bits); at += 1u << len) fast[at] = entry;
    }
    return true;
}

/* Decodes one symbol. False for a bit pattern no code owns, or when the
 * input ends inside the code. */
static inline bool decode(gz_t *z, const uint16_t *fast, unsigned fast_bits, const gz_counts_t *counts,
                          const uint16_t *symbol, unsigned *out) {
    refill(z);
    uint16_t entry = fast[z->bits & ((1u << fast_bits) - 1u)];
    if (entry) {
        unsigned len = entry >> 9;
        if (len > z->nbits) return false;
        z->bits >>= len;
        z->nbits -= len;
        *out = entry & 511u;
        return true;
    }
    /* A longer code (or none): walk the canonical code bit by bit. */
    uint32_t code = 0, first = 0, index = 0;
    for (unsigned len = 1; len <= 15; len++) {
        code |= (z->bits >> (len - 1)) & 1u;
        uint32_t count = counts->count[len];
        if (code - first < count) {
            if (len > z->nbits) return false;
            z->bits >>= len;
            z->nbits -= len;
            *out = symbol[index + (code - first)];
            return true;
        }
        index += count;
        first = (first + count) << 1;
        code <<= 1;
    }
    return false;
}

/* ---- output ---------------------------------------------------------------- */

static inline void flush_if_full(gz_t *z) {
    if (z->pos == GZ_WINDOW) {
        z->out(z->ctx, z->window.bytes, GZ_WINDOW);
        z->pos = 0;
    }
}

static inline bool put_literal(gz_t *z, uint8_t byte) {
    if (z->produced >= z->limit) return false;
    z->produced++;
    if (z->out) {
        z->window.bytes[z->pos++] = byte;
        flush_if_full(z);
    }
    return true;
}

static bool put_match(gz_t *z, uint32_t dist, uint32_t length) {
    if (dist > z->produced || dist > GZ_WINDOW) return false;
    if (length > z->limit - z->produced) return false;
    z->produced += length;
    if (!z->out) return true;
    uint8_t *w = z->window.bytes;
    uint32_t src = (z->pos - dist) & WINDOW_MASK;
    while (length) {
        uint32_t n = length;
        if (n > GZ_WINDOW - z->pos) n = GZ_WINDOW - z->pos;
        if (n > GZ_WINDOW - src) n = GZ_WINDOW - src;
        if (dist >= n && GZ_WINDOW - dist >= n) {
            memcpy(w + z->pos, w + src, n);
        } else {
            /* The match overlaps what it writes (a run): byte by byte. */
            for (uint32_t i = 0; i < n; i++) w[z->pos + i] = w[src + i];
        }
        z->pos += n;
        src = (src + n) & WINDOW_MASK;
        length -= n;
        flush_if_full(z);
    }
    return true;
}

/* ---- blocks ---------------------------------------------------------------- */

static bool stored_block(gz_t *z) {
    /* Skip to the byte boundary, then LEN and its complement. */
    uint32_t pad = z->nbits & 7u, len, nlen;
    z->bits >>= pad;
    z->nbits -= pad;
    if (!take(z, 16, &len) || !take(z, 16, &nlen)) return false;
    if ((len ^ 0xFFFFu) != nlen) return false;
    while (len--) {
        uint32_t byte;
        if (!take(z, 8, &byte) || !put_literal(z, (uint8_t)byte)) return false;
    }
    return true;
}

/* The fixed code is the same for every stream: built on first use, kept. */
static bool fixed_tables(gz_t *z) {
    if (z->fixed_built == GZ_FIXED_BUILT) return true;
    gz_tables_t *t = &z->fixed;
    unsigned i = 0;
    for (; i < 144; i++) z->lens[i] = 8;
    for (; i < 256; i++) z->lens[i] = 9;
    for (; i < 280; i++) z->lens[i] = 7;
    for (; i < 288; i++) z->lens[i] = 8;
    for (; i < 288 + 32; i++) z->lens[i] = 5;
    /* Symbols 286, 287 and distances 30, 31 take part in the code but are
     * errors when they occur (see coded_block). */
    if (!build(z->lens, 288, &t->lit_count, t->lit_symbol, t->lit_fast, GZ_LIT_FAST_BITS, LITERALS)) return false;
    if (!build(z->lens + 288, 32, &t->dist_count, t->dist_symbol, t->dist_fast, GZ_DIST_FAST_BITS, DISTANCES)) return false;
    z->fixed_built = GZ_FIXED_BUILT;
    return true;
}

static bool dynamic_tables(gz_t *z) {
    uint32_t nlit, ndist, nclen, v;
    gz_tables_t *t = &z->dynamic;
    if (!take(z, 5, &nlit) || !take(z, 5, &ndist) || !take(z, 4, &nclen)) return false;
    nlit += 257;
    ndist += 1;
    nclen += 4;
    if (nlit > 286 || ndist > 30) return false;
    /* The code length code, kept where the distance code will go. */
    uint8_t clens[19];
    memset(clens, 0, sizeof clens);
    for (uint32_t i = 0; i < nclen; i++) {
        if (!take(z, 3, &v)) return false;
        clens[clen_order[i]] = (uint8_t)v;
    }
    if (!build(clens, 19, &t->dist_count, t->dist_symbol, t->dist_fast, GZ_DIST_FAST_BITS, CODE_LENGTHS)) return false;
    uint32_t total = nlit + ndist, have = 0;
    while (have < total) {
        unsigned sym;
        if (!decode(z, t->dist_fast, GZ_DIST_FAST_BITS, &t->dist_count, t->dist_symbol, &sym)) return false;
        if (sym < 16) {
            z->lens[have++] = (uint8_t)sym;
            continue;
        }
        uint8_t value = 0;
        uint32_t repeat;
        if (sym == 16) {
            if (have == 0) return false; /* nothing to repeat */
            value = z->lens[have - 1];
            if (!take(z, 2, &repeat)) return false;
            repeat += 3;
        } else if (sym == 17) {
            if (!take(z, 3, &repeat)) return false;
            repeat += 3;
        } else {
            if (!take(z, 7, &repeat)) return false;
            repeat += 11;
        }
        if (repeat > total - have) return false;
        while (repeat--) z->lens[have++] = value;
    }
    if (z->lens[256] == 0) return false; /* no end-of-block code */
    if (!build(z->lens, nlit, &t->lit_count, t->lit_symbol, t->lit_fast, GZ_LIT_FAST_BITS, LITERALS)) return false;
    return build(z->lens + nlit, ndist, &t->dist_count, t->dist_symbol, t->dist_fast, GZ_DIST_FAST_BITS, DISTANCES);
}

static bool coded_block(gz_t *z, const gz_tables_t *t) {
    for (;;) {
        unsigned sym;
        if (!decode(z, t->lit_fast, GZ_LIT_FAST_BITS, &t->lit_count, t->lit_symbol, &sym)) return false;
        if (sym < 256) {
            if (!put_literal(z, (uint8_t)sym)) return false;
            continue;
        }
        if (sym == 256) return true;
        sym -= 257;
        if (sym >= 29) return false;
        uint32_t extra, length = length_base[sym];
        if (!take(z, length_extra[sym], &extra)) return false;
        length += extra;
        if (!decode(z, t->dist_fast, GZ_DIST_FAST_BITS, &t->dist_count, t->dist_symbol, &sym)) return false;
        if (sym >= 30) return false;
        if (!take(z, dist_extra[sym], &extra)) return false;
        if (!put_match(z, dist_base[sym] + extra, length)) return false;
    }
}

static bool run(gz_t *z, const uint8_t *data, size_t len, size_t out_len, gz_out_fn out, void *ctx) {
    if (out_len > 0xFFFFFFFFu) return false;
    z->in = data;
    z->end = data + len;
    z->bits = 0;
    z->nbits = 0;
    z->produced = 0;
    z->limit = (uint32_t)out_len;
    z->pos = 0;
    z->out = out;
    z->ctx = ctx;
    uint32_t last, type;
    do {
        if (!take(z, 1, &last) || !take(z, 2, &type)) return false;
        if (type == 0) {
            if (!stored_block(z)) return false;
        } else if (type == 1) {
            if (!fixed_tables(z) || !coded_block(z, &z->fixed)) return false;
        } else if (type == 2) {
            if (!dynamic_tables(z) || !coded_block(z, &z->dynamic)) return false;
        } else {
            return false;
        }
    } while (!last);
    /* The stream must end in the last byte of the data and give exactly
     * the bytes asked for. */
    if (z->in != z->end || z->nbits >= 8 || z->produced != z->limit) return false;
    if (z->out && z->pos) z->out(z->ctx, z->window.bytes, z->pos);
    return true;
}

void gz_init(gz_t *z) { z->fixed_built = 0; }

bool gz_check(gz_t *z, const uint8_t *data, size_t len, size_t out_len) {
    return run(z, data, len, out_len, NULL, NULL);
}

bool gz_inflate(gz_t *z, const uint8_t *data, size_t len, size_t out_len, gz_out_fn out, void *ctx) {
    if (!out) return false;
    return run(z, data, len, out_len, out, ctx);
}
