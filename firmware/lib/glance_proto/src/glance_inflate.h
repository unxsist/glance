/*
 * Raw DEFLATE (RFC 1951) decoding for the Glance board: the DEFLATE565 pixel
 * encoding of a DRAW (docs/protocol.md, section 4.2). Stored, fixed and
 * dynamic Huffman blocks. Portable C99, no allocation, no platform
 * dependencies and no ROM miniz: the firmware, the host conformance harness
 * (firmware/host/replay.c) and the fuzzer (firmware/host/inflatetest.c)
 * compile this same file.
 *
 * What it accepts is part of the protocol: the Swift VirtualBoard
 * (GlanceProtocol `Inflate`) is this decoder line for line, and the
 * conformance test checks that both take and refuse the same streams.
 */
#ifndef GLANCE_INFLATE_H
#define GLANCE_INFLATE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The history a match may reach back into, in bytes. A host compresses with
 * a window of at most this (zlib windowBits 12); a distance beyond it, or
 * beyond what the stream has produced so far, is an error. Must be a power
 * of two and even. */
#define GZ_WINDOW 4096u

/* Codes up to this many bits are decoded with one table lookup. */
#define GZ_LIT_FAST_BITS 10
#define GZ_DIST_FAST_BITS 8

/* A Huffman code: a lookup table for the short codes and the canonical
 * form (codes per length, symbols in code order) for the long ones. */
typedef struct {
    uint16_t count[16];
} gz_counts_t;

/* One pair of decoding tables: the literal/length code and the distance
 * code. Fast entry: (length << 9) | symbol, 0 = longer code or none. */
typedef struct {
    uint16_t lit_fast[1 << GZ_LIT_FAST_BITS];
    gz_counts_t lit_count;
    uint16_t lit_symbol[288];
    uint16_t dist_fast[1 << GZ_DIST_FAST_BITS];
    gz_counts_t dist_count;
    uint16_t dist_symbol[32];
} gz_tables_t;

/* Decoder state and window: about 11 KB, see sizeof(gz_t). One instance
 * serves every DRAW. It must start zeroed (static storage does) or be
 * passed to gz_init once: the tables of the fixed Huffman code are built
 * the first time a stream uses them and kept, because most small DRAWs are
 * one fixed block and building the tables cost more than decoding them
 * (measured on a board: 0.35 ms of every stream). Nothing else survives
 * between calls. */
typedef struct {
    /* Input: the whole stream is in memory (a DRAW is one packet). */
    const uint8_t *in, *end;
    uint32_t bits;      /* bit buffer, next bit in bit 0 */
    uint32_t nbits;     /* valid bits in it */
    /* Output. */
    uint32_t produced;  /* bytes so far */
    uint32_t limit;     /* bytes the stream must produce, exactly */
    uint32_t pos;       /* write position in the window */
    void (*out)(void *ctx, const uint8_t *bytes, size_t n); /* NULL: only check */
    void *ctx;
    uint8_t fixed_built; /* GZ_FIXED_BUILT once `fixed` holds the fixed code */
    /* The code of the dynamic block being read. Its distance half also
     * holds the code length code while the block's header is read. */
    gz_tables_t dynamic;
    /* The fixed code (RFC 1951, 3.2.6), kept between streams. */
    gz_tables_t fixed;
    uint8_t lens[288 + 32];
    /* History ring and output buffer in one: bytes are written here and
     * handed to `out` each time it is full. Aligned for the panel driver,
     * which reads pixels 16 bits at a time. */
    union {
        uint8_t bytes[GZ_WINDOW];
        uint32_t align;
    } window;
} gz_t;

#define GZ_FIXED_BUILT 0xA5

/* Prepares a gz_t that does not come from zeroed storage. */
void gz_init(gz_t *z);

/* Receives the inflated bytes in order: every call but the last brings
 * exactly GZ_WINDOW bytes (so an even total is never split inside a 16-bit
 * pixel), the last one what is left. `bytes` is 4-byte aligned and only
 * valid during the call. */
typedef void (*gz_out_fn)(void *ctx, const uint8_t *bytes, size_t n);

/* True if `data` is one complete raw DEFLATE stream that inflates to exactly
 * out_len bytes: every block well formed, every distance inside the window
 * and inside what was produced, the final block ending in the last byte of
 * `data` (bits left in that byte are padding; whole bytes after it are an
 * error). Decodes every symbol but copies nothing, so it costs a fraction
 * of gz_inflate. */
bool gz_check(gz_t *z, const uint8_t *data, size_t len, size_t out_len);

/* Inflates into `out`. Returns false under exactly the conditions gz_check
 * does. A fault is found where it is in the stream, so by then every full
 * window (GZ_WINDOW bytes) before it has been handed out; what was in the
 * window when the fault was found is not. A stream of at most GZ_WINDOW
 * bytes of output is therefore handed out whole or not at all. The device
 * draws in this one pass (firmware 0.5) and reports the fault, and the host
 * repaints; a caller that must not act on any byte of a bad stream runs
 * gz_check first. Never reads outside `data` or writes outside `z`,
 * whatever the input. */
bool gz_inflate(gz_t *z, const uint8_t *data, size_t len, size_t out_len, gz_out_fn out, void *ctx);

#ifdef __cplusplus
}
#endif

#endif
