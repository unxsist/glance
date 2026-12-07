/*
 * Host-side harness for the firmware's JPEG decoder (lib/glance_proto),
 * built with the host compiler and, in scripts/test-protocol.sh, with
 * AddressSanitizer and UndefinedBehaviorSanitizer.
 *
 *   jpegtest jfif IN.jpg OUT.fb         decode a baseline JFIF file; OUT is
 *                                       "W H\n" then big-endian RGB565
 *   jpegtest wire IN.bin W H OUT.fb     decode the data of a JPEG DRAW
 *   jpegtest fuzz SEED ROUNDS [FILE...] mutate valid DRAW data (from FILEs,
 *                                       or built in) and decode; the
 *                                       sanitizers catch any stray access
 *
 * The fuzz corpus files are JPEG DRAW payloads (the bytes after the 9-byte
 * DRAW header) prefixed with "W H\n", as `glance-proto jpegcorpus` writes them.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../lib/glance_proto/src/glance_jpeg.h"

static uint8_t *read_file(const char *path, size_t *len) {
    FILE *f = fopen(path, "rb");
    if (!f) {
        perror(path);
        return NULL;
    }
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    uint8_t *buf = malloc(n > 0 ? (size_t)n : 1);
    if (!buf || fread(buf, 1, (size_t)n, f) != (size_t)n) {
        fclose(f);
        free(buf);
        return NULL;
    }
    fclose(f);
    *len = (size_t)n;
    return buf;
}

static int write_fb(const char *path, int w, int h, const uint8_t *px) {
    FILE *f = fopen(path, "wb");
    if (!f) {
        perror(path);
        return 2;
    }
    fprintf(f, "%d %d\n", w, h);
    fwrite(px, 2, (size_t)w * h, f);
    fclose(f);
    return 0;
}

static int cmd_jfif(const char *in, const char *out) {
    size_t len;
    uint8_t *file = read_file(in, &len);
    if (!file) return 2;
    static gj_huff_t tables[4];
    gj_image_t img;
    if (!gj_parse_jfif(file, len, &img, tables)) {
        fprintf(stderr, "%s: not a baseline JFIF this decoder takes\n", in);
        free(file);
        return 1;
    }
    uint8_t *px = malloc((size_t)img.width * img.height * 2);
    bool ok = px && gj_decode(&img, px);
    int rc = ok ? write_fb(out, img.width, img.height, px) : 1;
    if (!ok) fprintf(stderr, "%s: malformed scan\n", in);
    free(px);
    free(file);
    return rc;
}

static int cmd_wire(const char *in, int w, int h, const char *out) {
    size_t len;
    uint8_t *data = read_file(in, &len);
    if (!data) return 2;
    if (w <= 0 || h <= 0 || (long)w * h > GJ_MAX_PIXELS) {
        free(data);
        return 1;
    }
    uint8_t *px = malloc((size_t)w * h * 2);
    bool ok = px && gj_decode_wire(data, len, (uint16_t)w, (uint16_t)h, px);
    int rc = ok ? write_fb(out, w, h, px) : 1;
    if (!ok) printf("rejected\n");
    free(px);
    free(data);
    return rc;
}

/* xorshift64* */
static uint64_t rng_state;
static uint64_t rnd(void) {
    rng_state ^= rng_state >> 12;
    rng_state ^= rng_state << 25;
    rng_state ^= rng_state >> 27;
    return rng_state * 2685821657736338717ULL;
}

typedef struct {
    int w, h;
    uint8_t *data;
    size_t len;
} sample_t;

static int cmd_fuzz(uint64_t seed, long rounds, int nfiles, char **files) {
    rng_state = seed ? seed : 1;
    sample_t samples[64];
    int n = 0;
    for (int i = 0; i < nfiles && n < 64; i++) {
        size_t len;
        uint8_t *buf = read_file(files[i], &len);
        if (!buf) continue;
        int w = 0, h = 0, off = 0;
        if (sscanf((const char *)buf, "%d %d\n%n", &w, &h, &off) != 2 || off <= 0 || (size_t)off > len) {
            free(buf);
            continue;
        }
        samples[n].w = w;
        samples[n].h = h;
        samples[n].len = len - (size_t)off;
        samples[n].data = malloc(samples[n].len + 1);
        memcpy(samples[n].data, buf + off, samples[n].len);
        free(buf);
        n++;
    }
    if (n == 0) {
        /* A tiny built-in seed: an 8x8 grey block in 4:4:4. */
        static uint8_t grey[] = {1, 50, 50, 0xF8, 0xBE, 0x8F, 0xA2, 0x80};
        samples[0].w = 8;
        samples[0].h = 8;
        samples[0].data = grey;
        samples[0].len = sizeof grey;
        n = 1;
        files = NULL;
    }
    static uint8_t buf[8192];
    /* One byte more than the largest DRAW, so overruns hit a red zone. */
    uint8_t *out = malloc(GJ_MAX_PIXELS * 2);
    long accepted = 0;
    for (long r = 0; r < rounds; r++) {
        sample_t *s = &samples[rnd() % (uint64_t)n];
        size_t len = s->len < sizeof buf ? s->len : sizeof buf;
        memcpy(buf, s->data, len);
        int w = s->w, h = s->h;
        int edits = 1 + (int)(rnd() % 8);
        for (int e = 0; e < edits; e++) {
            uint64_t k = rnd();
            switch (k % 7) {
            case 0: if (len) buf[rnd() % len] ^= (uint8_t)(1u << (rnd() % 8)); break;
            case 1: if (len) buf[rnd() % len] = (uint8_t)rnd(); break;
            case 2: if (len) len = (size_t)(rnd() % len); break; /* truncate */
            case 3: if (len + 16 < sizeof buf) { for (int j = 0; j < 16; j++) buf[len++] = (uint8_t)rnd(); } break;
            case 4: if (len) buf[rnd() % len] = 0xFF; break;
            case 5: w = 1 + (int)(rnd() % 320); h = 1 + (int)(rnd() % 240); break;
            case 6: if (len > GJ_WIRE_HEADER) buf[rnd() % GJ_WIRE_HEADER] = (uint8_t)rnd(); break;
            }
        }
        /* The decoder's output is exactly w*h*2 bytes: use a buffer of that
         * size so ASan sees any write past it. */
        uint8_t *exact = malloc((size_t)w * h * 2 + (w * h == 0));
        uint8_t *in = malloc(len + 1);
        memcpy(in, buf, len);
        if ((long)w * h <= GJ_MAX_PIXELS && gj_decode_wire(in, len, (uint16_t)w, (uint16_t)h, exact)) accepted++;
        free(in);
        free(exact);
    }
    free(out);
    if (files) for (int i = 0; i < n; i++) free(samples[i].data);
    printf("fuzz: %ld rounds, %ld accepted, %d seeds\n", rounds, accepted, n);
    return 0;
}

int main(int argc, char **argv) {
    if (argc == 4 && strcmp(argv[1], "jfif") == 0) return cmd_jfif(argv[2], argv[3]);
    if (argc == 6 && strcmp(argv[1], "wire") == 0) return cmd_wire(argv[2], atoi(argv[3]), atoi(argv[4]), argv[5]);
    if (argc >= 4 && strcmp(argv[1], "fuzz") == 0)
        return cmd_fuzz(strtoull(argv[2], NULL, 10), atol(argv[3]), argc - 4, argv + 4);
    fprintf(stderr, "usage: jpegtest jfif IN.jpg OUT.fb | wire IN.bin W H OUT.fb | fuzz SEED ROUNDS [FILE...]\n");
    return 2;
}
