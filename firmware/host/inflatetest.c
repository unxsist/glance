/*
 * Host-side harness for the firmware's DEFLATE decoder (lib/glance_proto,
 * glance_inflate.c), built with the host compiler and, in
 * scripts/test-protocol.sh, with AddressSanitizer and
 * UndefinedBehaviorSanitizer. zlib is the reference: it compresses the test
 * data and its inflate is the second opinion on every stream.
 *
 *   inflatetest selftest                 hand-made streams of every block
 *                                        type, matches across the ring's
 *                                        end, malformed streams, and round
 *                                        trips of generated data through
 *                                        zlib at many settings
 *   inflatetest fuzz SEED ROUNDS [FILE...]
 *                                        mutate valid streams (from FILEs,
 *                                        or built in) and decode; the
 *                                        sanitizers catch any stray access,
 *                                        and whatever is accepted must be
 *                                        what zlib makes of it
 *   inflatetest bench [FILE...]          decoding speed, MB of pixels per second
 *
 * FILEs are DEFLATE565 DRAW data prefixed with "W H\n", as
 * `glance-proto conformance` writes them (corpus/deflate-*).
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <zlib.h>

#include "../lib/glance_proto/src/glance_inflate.h"

static gz_t z;

/* xorshift64* */
static uint64_t rng_state = 1;
static uint64_t rnd(void) {
    rng_state ^= rng_state >> 12;
    rng_state ^= rng_state << 25;
    rng_state ^= rng_state >> 27;
    return rng_state * 2685821657736338717ULL;
}

static int failures = 0;
#define CHECK(cond)                                                              \
    do {                                                                         \
        if (!(cond)) {                                                           \
            fprintf(stderr, "inflatetest: %s:%d: %s\n", __FILE__, __LINE__, #cond); \
            failures++;                                                          \
        }                                                                        \
    } while (0)

/* Collects the output in a buffer of exactly the expected size, so the
 * sanitizer sees one byte too many, and checks the chunking promise. */
typedef struct {
    uint8_t *buf;
    size_t cap, len;
    int short_chunks; /* chunks that were not GZ_WINDOW bytes */
    int bad;          /* more than asked for, or a chunk after a short one */
} collect_t;

static void collect(void *ctx, const uint8_t *bytes, size_t n) {
    collect_t *c = ctx;
    if (c->short_chunks || n == 0 || n > GZ_WINDOW || ((uintptr_t)bytes & 3) != 0) c->bad = 1;
    if (n != GZ_WINDOW) c->short_chunks++;
    if (c->len + n > c->cap) {
        c->bad = 1;
        return;
    }
    memcpy(c->buf + c->len, bytes, n);
    c->len += n;
}

/* Runs the check and the real decode; they must agree. Returns 1 if the
 * stream was accepted; *out (malloc'd, out_len bytes) then holds the data. */
static int decode(const uint8_t *data, size_t len, size_t out_len, uint8_t **out) {
    /* A copy of exactly len bytes: reading past the stream is caught. */
    uint8_t *in = malloc(len ? len : 1);
    memcpy(in, data, len);
    collect_t c = {malloc(out_len ? out_len : 1), out_len, 0, 0, 0};
    bool checked = gz_check(&z, in, len, out_len);
    bool ok = gz_inflate(&z, in, len, out_len, collect, &c);
    CHECK(checked == ok);
    CHECK(!c.bad);
    if (ok) CHECK(c.len == out_len);
    /* The device draws in one pass: a bad stream has handed out whole
     * windows only, and never more than was asked for. */
    if (!ok) CHECK(c.len % GZ_WINDOW == 0 && c.len <= out_len);
    free(in);
    if (ok && out) {
        *out = c.buf;
    } else {
        free(c.buf);
        if (out) *out = NULL;
    }
    return ok;
}

/* zlib's opinion: 1 if `data` is exactly one raw stream of out_len bytes. */
static int reference(const uint8_t *data, size_t len, size_t out_len, uint8_t *out) {
    z_stream s;
    memset(&s, 0, sizeof s);
    if (inflateInit2(&s, -15) != Z_OK) return 0;
    uint8_t spare;
    s.next_in = (Bytef *)data;
    s.avail_in = (uInt)len;
    s.next_out = out_len ? out : &spare;
    s.avail_out = (uInt)out_len;
    int rc = inflate(&s, Z_FINISH);
    int ok = rc == Z_STREAM_END && s.avail_in == 0 && s.total_out == out_len;
    inflateEnd(&s);
    return ok;
}

/* Raw DEFLATE with the settings the host uses, or others. */
static size_t compress_raw(const uint8_t *data, size_t len, int level, int window_bits, int strategy, uint8_t **out) {
    z_stream s;
    memset(&s, 0, sizeof s);
    if (deflateInit2(&s, level, Z_DEFLATED, -window_bits, 8, strategy) != Z_OK) abort();
    size_t cap = deflateBound(&s, (uLong)len) + 64;
    *out = malloc(cap);
    s.next_in = (Bytef *)data;
    s.avail_in = (uInt)len;
    s.next_out = *out;
    s.avail_out = (uInt)cap;
    if (deflate(&s, Z_FINISH) != Z_STREAM_END) abort();
    size_t n = s.total_out;
    deflateEnd(&s);
    return n;
}

/* Test data in the flavours a screen has: flat runs, repeating rows,
 * gradients, text-like detail and noise. Always an even number of bytes. */
static void generate(uint8_t *buf, size_t len, int kind) {
    switch (kind % 6) {
    case 0: /* flat with a few steps */
        for (size_t i = 0; i < len; i++) buf[i] = (uint8_t)(i / 3000 * 37);
        break;
    case 1: /* noise */
        for (size_t i = 0; i < len; i++) buf[i] = (uint8_t)rnd();
        break;
    case 2: { /* rows that repeat one screen row (640 bytes) back, with edits */
        for (size_t i = 0; i < len; i++) buf[i] = i < 640 ? (uint8_t)(rnd() % 7 * 31) : (rnd() % 97 == 0 ? (uint8_t)rnd() : buf[i - 640]);
        break;
    }
    case 3: /* few colours, short runs: text */
        for (size_t i = 0; i < len;) {
            uint8_t a = (uint8_t)(rnd() % 4 * 0x55), b = (uint8_t)(rnd() % 3 * 0x3C);
            size_t run = 2 * (1 + rnd() % 9);
            for (size_t k = 0; k < run && i < len; k++, i++) buf[i] = (k & 1) ? b : a;
        }
        break;
    case 4: /* gradient */
        for (size_t i = 0; i < len; i++) buf[i] = (uint8_t)((i & 1) ? i / 64 : i / 640);
        break;
    default: /* long-distance repeats: matches near the window's limit */
        for (size_t i = 0; i < len; i++) buf[i] = i < 4000 ? (uint8_t)rnd() : buf[i - 4000 + (i / 4000) % 90];
        break;
    }
}

/* ---- self-test ------------------------------------------------------------- */

static void expect(const char *what, const uint8_t *stream, size_t len, const uint8_t *want, size_t want_len) {
    uint8_t *got = NULL;
    int ok = decode(stream, len, want_len, &got);
    if (!ok || memcmp(got, want, want_len) != 0) {
        fprintf(stderr, "inflatetest: %s: %s\n", what, ok ? "wrong bytes" : "refused");
        failures++;
    }
    free(got);
}

static void refuse(const char *what, const uint8_t *stream, size_t len, size_t out_len) {
    if (decode(stream, len, out_len, NULL)) {
        fprintf(stderr, "inflatetest: %s: accepted\n", what);
        failures++;
    }
}

/* Writes bits least significant first, as DEFLATE packs them. */
typedef struct {
    uint8_t buf[512];
    size_t len;
    unsigned bit;
} bitwriter_t;

static void put_bits(bitwriter_t *w, uint32_t value, unsigned n) {
    for (unsigned i = 0; i < n; i++) {
        if (w->bit == 0) w->buf[w->len++] = 0;
        w->buf[w->len - 1] |= (uint8_t)(((value >> i) & 1u) << w->bit);
        w->bit = (w->bit + 1) & 7;
    }
}

/* A Huffman code goes most significant bit first. */
static void put_code(bitwriter_t *w, uint32_t code, unsigned n) {
    for (unsigned i = 0; i < n; i++) put_bits(w, (code >> (n - 1 - i)) & 1u, 1);
}

static int selftest(void) {
    /* Stored: "abc". */
    {
        static const uint8_t s[] = {0x01, 0x03, 0x00, 0xFC, 0xFF, 'a', 'b', 'c'};
        expect("stored", s, sizeof s, (const uint8_t *)"abc", 3);
        refuse("stored, one byte short", s, sizeof s - 1, 3);
        refuse("stored, wrong size asked", s, sizeof s, 2);
        refuse("stored, wrong size asked", s, sizeof s, 4);
        uint8_t t[sizeof s + 1];
        memcpy(t, s, sizeof s);
        t[sizeof s] = 0;
        refuse("a byte after the stream", t, sizeof t, 3);
        memcpy(t, s, sizeof s);
        t[3] = 0xFD;
        refuse("stored, length check", t, sizeof s, 3);
        /* Two stored blocks, the first empty and not final. */
        static const uint8_t two[] = {0x00, 0x00, 0x00, 0xFF, 0xFF, 0x01, 0x01, 0x00, 0xFE, 0xFF, 'x'};
        expect("two stored blocks", two, sizeof two, (const uint8_t *)"x", 1);
    }
    /* Fixed: 'a', then a match of length 5 at distance 1, end of block. */
    {
        bitwriter_t w = {{0}, 0, 0};
        put_bits(&w, 1, 1);
        put_bits(&w, 1, 2);
        put_code(&w, 0x30 + 'a', 8);
        put_code(&w, 259 - 256, 7); /* length 5 */
        put_code(&w, 0, 5);         /* distance 1 */
        put_code(&w, 0, 7);         /* end of block */
        expect("fixed", w.buf, w.len, (const uint8_t *)"aaaaaa", 6);
        refuse("fixed, wrong size asked", w.buf, w.len, 5);
        refuse("fixed, cut short", w.buf, w.len - 1, 6);
    }
    /* Fixed, malformed: a distance before the start, the two length symbols
     * and the two distance symbols that are not allowed, block type 3. */
    {
        bitwriter_t w = {{0}, 0, 0};
        put_bits(&w, 1, 1); put_bits(&w, 1, 2);
        put_code(&w, 0x30 + 'a', 8);
        put_code(&w, 259 - 256, 7);
        put_code(&w, 1, 5); /* distance 2, one byte produced */
        put_code(&w, 0, 7);
        refuse("distance before the start", w.buf, w.len, 6);
        bitwriter_t l = {{0}, 0, 0};
        put_bits(&l, 1, 1); put_bits(&l, 1, 2);
        put_code(&l, 0x30 + 'a', 8);
        put_code(&l, 0xC0 + 286 - 280, 8);
        put_code(&l, 0, 5);
        put_code(&l, 0, 7);
        refuse("length symbol 286", l.buf, l.len, 4);
        bitwriter_t d = {{0}, 0, 0};
        put_bits(&d, 1, 1); put_bits(&d, 1, 2);
        put_code(&d, 0x30 + 'a', 8);
        put_code(&d, 257 - 256, 7);
        put_code(&d, 30, 5);
        put_code(&d, 0, 7);
        refuse("distance symbol 30", d.buf, d.len, 4);
        static const uint8_t type3[] = {0x07, 0x00};
        refuse("block type 3", type3, sizeof type3, 1);
        refuse("no data", type3, 0, 1);
    }
    /* A match whose distance is the whole window, one that is a byte more,
     * and matches that cross the ring's end, as a stored block followed by
     * a fixed one. */
    {
        size_t n = GZ_WINDOW + 300;
        uint8_t *plain = malloc(2 * n);
        for (size_t i = 0; i < n; i++) plain[i] = (uint8_t)(i * 7 + i / 251);
        for (int extra = 0; extra <= 1; extra++) {
            size_t stored = GZ_WINDOW + (size_t)extra;
            bitwriter_t w = {{0}, 0, 0};
            put_bits(&w, 1, 1); put_bits(&w, 1, 2);
            put_code(&w, 285 - 280 + 0xC0, 8); /* length 258 */
            put_code(&w, 23 + (unsigned)extra, 5);  /* 23: 3073 + 10 bits; 24: 4097 + 11 bits */
            if (extra) put_bits(&w, 0, 11); else put_bits(&w, 1023, 10);
            put_code(&w, 0, 7);
            uint8_t *s = malloc(5 + stored + w.len);
            s[0] = 0x00;
            s[1] = (uint8_t)stored; s[2] = (uint8_t)(stored >> 8);
            s[3] = (uint8_t)~s[1]; s[4] = (uint8_t)~s[2];
            memcpy(s + 5, plain, stored);
            memcpy(s + 5 + stored, w.buf, w.len);
            memcpy(plain + stored, plain, 258);
            if (extra) {
                refuse("distance one past the window", s, 5 + stored + w.len, stored + 258);
            } else {
                expect("distance of the whole window", s, 5 + stored + w.len, plain, stored + 258);
            }
            free(s);
        }
        free(plain);
    }
    /* Dynamic, hand-made: the only literal/length code is end-of-block, one
     * bit long (an incomplete code that is allowed), no distance codes. An
     * empty stream, so it cannot be a DRAW, but the header path is taken. */
    {
        bitwriter_t w = {{0}, 0, 0};
        put_bits(&w, 1, 1); put_bits(&w, 2, 2);
        put_bits(&w, 0, 5);  /* 257 literal/length codes */
        put_bits(&w, 0, 5);  /* 1 distance code */
        put_bits(&w, 14, 4); /* 18 code length codes: up to symbol 1 */
        /* Lengths for 16 17 18 0 8 7 9 6 10 5 11 4 12 3 13 2 14 1: symbols
         * 18 and 1 get one bit each, a complete code. */
        static const uint8_t cl[18] = {0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1};
        for (int i = 0; i < 18; i++) put_bits(&w, cl[i], 3);
        /* Code 0 is symbol 1 (length 1), code 1 is symbol 18 (zeros). */
        put_code(&w, 1, 1); put_bits(&w, 138 - 11, 7); /* 138 zeros */
        put_code(&w, 1, 1); put_bits(&w, 118 - 11, 7); /* 118 zeros: 256 */
        put_code(&w, 0, 1);                             /* symbol 256: length 1 */
        put_code(&w, 1, 1); put_bits(&w, 0, 7);         /* 11 zeros: one too many */
        refuse("dynamic, lengths run over", w.buf, w.len, 0);
        w.len = 0; w.bit = 0;
        put_bits(&w, 1, 1); put_bits(&w, 2, 2);
        put_bits(&w, 0, 5); put_bits(&w, 0, 5); put_bits(&w, 14, 4);
        for (int i = 0; i < 18; i++) put_bits(&w, cl[i], 3);
        put_code(&w, 1, 1); put_bits(&w, 138 - 11, 7);
        put_code(&w, 1, 1); put_bits(&w, 118 - 11, 7);
        put_code(&w, 0, 1); /* symbol 256 */
        put_code(&w, 0, 1); /* the distance code: one code of one bit */
        put_code(&w, 0, 1); /* end of block */
        expect("dynamic, end-of-block only", w.buf, w.len, (const uint8_t *)"", 0);
        w.buf[w.len - 1] |= (uint8_t)(1u << ((w.bit + 7) & 7)); /* the unused code instead */
        refuse("dynamic, a code nobody owns", w.buf, w.len, 0);
    }
    /* Dynamic headers that must be refused. */
    {
        bitwriter_t w = {{0}, 0, 0};
        put_bits(&w, 1, 1); put_bits(&w, 2, 2);
        put_bits(&w, 30, 5); put_bits(&w, 0, 5); put_bits(&w, 0, 4); /* 287 literal/length codes */
        for (int i = 0; i < 40; i++) put_bits(&w, 0xFF, 8);
        refuse("dynamic, 287 length codes", w.buf, w.len, 10);
        w.len = 0; w.bit = 0;
        put_bits(&w, 1, 1); put_bits(&w, 2, 2);
        put_bits(&w, 0, 5); put_bits(&w, 30, 5); put_bits(&w, 0, 4); /* 31 distance codes */
        for (int i = 0; i < 40; i++) put_bits(&w, 0xFF, 8);
        refuse("dynamic, 31 distance codes", w.buf, w.len, 10);
        w.len = 0; w.bit = 0;
        put_bits(&w, 1, 1); put_bits(&w, 2, 2);
        put_bits(&w, 0, 5); put_bits(&w, 0, 5); put_bits(&w, 0, 4);
        for (int i = 0; i < 4; i++) put_bits(&w, 1, 3); /* four codes of one bit: over-subscribed */
        for (int i = 0; i < 40; i++) put_bits(&w, 0, 8);
        refuse("dynamic, over-subscribed", w.buf, w.len, 10);
        w.len = 0; w.bit = 0;
        put_bits(&w, 1, 1); put_bits(&w, 2, 2);
        put_bits(&w, 0, 5); put_bits(&w, 0, 5); put_bits(&w, 0, 4);
        put_bits(&w, 1, 3); put_bits(&w, 0, 3); put_bits(&w, 0, 3); put_bits(&w, 1, 3); /* 16 and 0, one bit each */
        put_code(&w, 1, 1); /* symbol 16 first: nothing to repeat */
        for (int i = 0; i < 40; i++) put_bits(&w, 0, 8);
        refuse("dynamic, repeat with nothing before it", w.buf, w.len, 10);
        w.len = 0; w.bit = 0;
        put_bits(&w, 1, 1); put_bits(&w, 2, 2);
        put_bits(&w, 0, 5); put_bits(&w, 0, 5); put_bits(&w, 0, 4);
        put_bits(&w, 0, 3); put_bits(&w, 0, 3); put_bits(&w, 0, 3); put_bits(&w, 1, 3); /* only symbol 0: incomplete */
        for (int i = 0; i < 40; i++) put_bits(&w, 0, 8);
        refuse("dynamic, incomplete code length code", w.buf, w.len, 10);
    }
    /* Round trips through zlib: every kind of data, sizes around the
     * window, levels and strategies that give stored, fixed and dynamic
     * blocks, with the window the host uses. */
    {
        static const size_t sizes[] = {2, 4, 64, 258, 640, 4094, 4096, 4098, 8192, 12288, 20000, 153600};
        static const int levels[] = {0, 1, 6, 9};
        static const int strategies[] = {Z_DEFAULT_STRATEGY, Z_FIXED, Z_HUFFMAN_ONLY, Z_RLE, Z_FILTERED};
        long streams = 0;
        for (int kind = 0; kind < 6; kind++) {
            for (size_t si = 0; si < sizeof sizes / sizeof sizes[0]; si++) {
                size_t len = sizes[si];
                uint8_t *plain = malloc(len);
                generate(plain, len, kind);
                for (size_t li = 0; li < sizeof levels / sizeof levels[0]; li++) {
                    for (size_t st = 0; st < sizeof strategies / sizeof strategies[0]; st++) {
                        if (len > 20000 && levels[li] != 9 && st != 0) continue;
                        uint8_t *packed, *got = NULL;
                        size_t n = compress_raw(plain, len, levels[li], 12, strategies[st], &packed);
                        int ok = decode(packed, n, len, &got);
                        if (!ok || memcmp(got, plain, len) != 0) {
                            fprintf(stderr, "inflatetest: round trip kind %d size %zu level %d strategy %d: %s\n", kind, len,
                                    levels[li], strategies[st], ok ? "wrong bytes" : "refused");
                            failures++;
                        }
                        free(got);
                        /* One byte less or more is never the same stream. */
                        if (decode(packed, n - 1, len, NULL)) { failures++; fprintf(stderr, "inflatetest: truncated stream accepted\n"); }
                        free(packed);
                        streams++;
                    }
                }
                /* A 32 KB window reaches further back than the board keeps:
                 * refused unless no match happens to go that far. */
                if (kind == 5 && len >= 12288) {
                    uint8_t *far, *packed;
                    far = malloc(len);
                    for (size_t i = 0; i < len; i++) far[i] = i < 6000 ? (uint8_t)rnd() : far[i - 6000];
                    size_t n = compress_raw(far, len, 9, 15, Z_DEFAULT_STRATEGY, &packed);
                    refuse("matches beyond the window", packed, n, len);
                    uint8_t *ref = malloc(len);
                    CHECK(reference(packed, n, len, ref) && memcmp(ref, far, len) == 0);
                    free(ref);
                    free(packed);
                    free(far);
                }
                free(plain);
            }
        }
        printf("selftest: %ld zlib streams round-tripped\n", streams);
    }
    printf("selftest: decoder state and window %zu bytes\n", sizeof(gz_t));
    if (failures) {
        fprintf(stderr, "inflatetest: %d failures\n", failures);
        return 1;
    }
    printf("selftest ok\n");
    return 0;
}

/* ---- samples --------------------------------------------------------------- */

typedef struct {
    size_t out_len;
    uint8_t *data;
    size_t len;
} sample_t;

static uint8_t *read_file(const char *path, size_t *len) {
    FILE *f = fopen(path, "rb");
    if (!f) {
        perror(path);
        return NULL;
    }
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    uint8_t *buf = malloc(n > 0 ? (size_t)n + 1 : 1);
    if (!buf || fread(buf, 1, (size_t)n, f) != (size_t)n) {
        fclose(f);
        free(buf);
        return NULL;
    }
    fclose(f);
    buf[n] = 0;
    *len = (size_t)n;
    return buf;
}

#define MAX_SAMPLES 4096

static int load_samples(int nfiles, char **files, sample_t *samples) {
    int n = 0;
    for (int i = 0; i < nfiles && n < MAX_SAMPLES; i++) {
        size_t len;
        uint8_t *buf = read_file(files[i], &len);
        if (!buf) continue;
        int w = 0, h = 0, off = 0;
        if (sscanf((const char *)buf, "%d %d\n%n", &w, &h, &off) != 2 || off <= 0 || (size_t)off > len || w <= 0 || h <= 0 ||
            w > 320 || h > 240) {
            free(buf);
            continue;
        }
        samples[n].out_len = (size_t)w * h * 2;
        samples[n].len = len - (size_t)off;
        samples[n].data = malloc(samples[n].len + 1);
        memcpy(samples[n].data, buf + off, samples[n].len);
        free(buf);
        n++;
    }
    if (n == 0) {
        /* Built in: one stream of each flavour, as the host compresses. */
        for (int kind = 0; kind < 12; kind++) {
            size_t len = kind < 6 ? 6400 : 640 * (size_t)(1 + rnd() % 60);
            uint8_t *plain = malloc(len);
            generate(plain, len, kind);
            samples[n].out_len = len;
            samples[n].len = compress_raw(plain, len, kind == 7 ? 0 : 9, 12, kind == 8 ? Z_FIXED : Z_DEFAULT_STRATEGY, &samples[n].data);
            free(plain);
            n++;
        }
    }
    return n;
}

/* ---- fuzz ------------------------------------------------------------------ */

static int cmd_fuzz(uint64_t seed, long rounds, int nfiles, char **files) {
    rng_state = seed ? seed : 1;
    static sample_t samples[MAX_SAMPLES];
    int n = load_samples(nfiles, files, samples);
    static uint8_t buf[8192];
    long accepted = 0, zlib_only = 0;
    for (long r = 0; r < rounds; r++) {
        sample_t *s = &samples[rnd() % (uint64_t)n];
        size_t len = s->len < sizeof buf - 64 ? s->len : sizeof buf - 64;
        memcpy(buf, s->data, len);
        size_t out_len = s->out_len;
        int edits = 1 + (int)(rnd() % 6);
        for (int e = 0; e < edits; e++) {
            uint64_t k = rnd();
            switch (k % 8) {
            case 0: if (len) buf[rnd() % len] ^= (uint8_t)(1u << (rnd() % 8)); break;
            case 1: if (len) buf[rnd() % len] = (uint8_t)rnd(); break;
            case 2: if (len) len = (size_t)(rnd() % len); break; /* truncate */
            case 3: for (int j = 0; j < 16; j++) buf[len++] = (uint8_t)rnd(); len -= 16 * (len > sizeof buf - 64); break;
            /* The header is where the tables are: aim there more often. */
            case 4: if (len) buf[rnd() % (len < 24 ? len : 24)] ^= (uint8_t)(1u << (rnd() % 8)); break;
            case 5: if (len) buf[rnd() % (len < 24 ? len : 24)] = (uint8_t)rnd(); break;
            case 6: out_len = 2 * (size_t)(1 + rnd() % 76800); break;
            case 7: if (len > 2) { size_t a = rnd() % (len - 1); memmove(buf + a, buf + a + 1, len - a - 1); len--; } break;
            }
        }
        uint8_t *got = NULL;
        int ok = decode(buf, len, out_len, &got);
        uint8_t *ref = malloc(out_len ? out_len : 1);
        int zok = reference(buf, len, out_len, ref);
        if (ok) {
            accepted++;
            /* Whatever this decoder takes, zlib takes, with the same bytes. */
            if (!zok || memcmp(got, ref, out_len) != 0) {
                fprintf(stderr, "inflatetest: round %ld: accepted a stream zlib %s\n", r, zok ? "decodes differently" : "refuses");
                failures++;
            }
        } else if (zok) {
            /* The reference keeps 32 KB of history, the board 4 KB: a
             * mutation that makes a match reach further back is taken by
             * zlib alone. Counted and reported, not an error. */
            zlib_only++;
        }
        free(ref);
        free(got);
        if (failures > 10) break;
    }
    if (files) for (int i = 0; i < n; i++) free(samples[i].data);
    printf("fuzz: %ld rounds, %ld accepted, %ld taken by zlib only (its window is larger), %d seeds\n", rounds, accepted,
           zlib_only, n);
    return failures ? 1 : 0;
}

/* ---- bench ----------------------------------------------------------------- */

static size_t sunk;
static void sink(void *ctx, const uint8_t *bytes, size_t n) {
    (void)ctx;
    sunk += n + bytes[0];
}

static double now(void) { return (double)clock() / CLOCKS_PER_SEC; }

static int cmd_bench(int nfiles, char **files) {
    static sample_t samples[MAX_SAMPLES];
    int n = load_samples(nfiles, files, samples);
    size_t in_bytes = 0, out_bytes = 0;
    for (int i = 0; i < n; i++) {
        in_bytes += samples[i].len;
        out_bytes += samples[i].out_len;
    }
    /* Enough passes for about a second of work. */
    int passes = (int)(400e6 / (double)(out_bytes ? out_bytes : 1)) + 1;
    double t0 = now();
    int bad = 0;
    for (int p = 0; p < passes; p++)
        for (int i = 0; i < n; i++) bad += !gz_check(&z, samples[i].data, samples[i].len, samples[i].out_len);
    double t1 = now();
    for (int p = 0; p < passes; p++)
        for (int i = 0; i < n; i++) bad += !gz_inflate(&z, samples[i].data, samples[i].len, samples[i].out_len, sink, NULL);
    double t2 = now();
    double mb = (double)out_bytes * passes / 1e6;
    printf("bench: %d streams, %zu bytes in, %zu bytes out (%.1fx), %d passes\n", n, in_bytes, out_bytes,
           (double)out_bytes / (double)(in_bytes ? in_bytes : 1), passes);
    printf("bench: check   %.0f MB/s of output (%.1f MB/s of input)\n", mb / (t1 - t0), (double)in_bytes * passes / 1e6 / (t1 - t0));
    printf("bench: inflate %.0f MB/s of output (%.1f MB/s of input)\n", mb / (t2 - t1), (double)in_bytes * passes / 1e6 / (t2 - t1));
    printf("bench: check + inflate, as the board did up to firmware 0.4: %.0f MB/s of output\n", mb / (t2 - t0));
    /* What a stream costs before its first byte: a DRAW of four pixels, one
     * fixed block (the tables of the fixed code are built once and kept). */
    static const uint8_t tiny[] = {0xFB, 0xFF, 0x1F, 0x02, 0x00};
    const int rounds = 2000000;
    double t3 = now();
    for (int i = 0; i < rounds; i++) bad += !gz_inflate(&z, tiny, sizeof tiny, 8, sink, NULL);
    double t4 = now();
    printf("bench: a four-pixel DRAW (fixed block) %.3f us\n", (t4 - t3) * 1e6 / rounds);
    if (bad) printf("bench: %d streams were refused\n", bad);
    return bad ? 1 : 0;
}

int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "selftest") == 0) return selftest();
    if (argc >= 4 && strcmp(argv[1], "fuzz") == 0)
        return cmd_fuzz(strtoull(argv[2], NULL, 10), atol(argv[3]), argc - 4, argv + 4);
    if (argc >= 2 && strcmp(argv[1], "bench") == 0) return cmd_bench(argc - 2, argv + 2);
    fprintf(stderr, "usage: inflatetest selftest | fuzz SEED ROUNDS [FILE...] | bench [FILE...]\n");
    return 2;
}
