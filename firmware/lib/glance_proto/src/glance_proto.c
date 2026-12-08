/* Glance wire protocol, version 1. See glance_proto.h and docs/protocol.md. */
#include "glance_proto.h"
#include "glance_jpeg.h"

#include <string.h>

uint16_t gp_crc16(const uint8_t *data, size_t len, uint16_t crc) {
    for (size_t i = 0; i < len; i++) {
        crc ^= (uint16_t)data[i] << 8;
        for (int b = 0; b < 8; b++) crc = (crc & 0x8000) ? (uint16_t)((crc << 1) ^ 0x1021) : (uint16_t)(crc << 1);
    }
    return crc;
}

size_t gp_cobs_encode(const uint8_t *in, size_t len, uint8_t *out) {
    size_t code_at = 0, o = 1;
    uint8_t code = 1;
    for (size_t i = 0; i < len; i++) {
        if (in[i] == 0) {
            out[code_at] = code;
            code_at = o++;
            code = 1;
        } else {
            out[o++] = in[i];
            if (++code == 0xFF) {
                out[code_at] = code;
                code_at = o++;
                code = 1;
            }
        }
    }
    out[code_at] = code;
    return o;
}

size_t gp_cobs_decode(const uint8_t *in, size_t len, uint8_t *out) {
    size_t i = 0, o = 0;
    while (i < len) {
        uint8_t code = in[i++];
        if (code == 0) return (size_t)-1;
        size_t n = (size_t)code - 1;
        if (i + n > len) return (size_t)-1;
        for (size_t k = 0; k < n; k++) {
            if (in[i] == 0) return (size_t)-1;
            out[o++] = in[i++];
        }
        if (code != 0xFF && i < len) out[o++] = 0;
    }
    return o;
}

void gp_framer_init(gp_framer_t *f) { memset(f, 0, sizeof *f); }

gp_result_t gp_framer_push(gp_framer_t *f, uint8_t byte, gp_packet_t *out) {
    if (byte != 0) {
        if (f->overflow) return GP_NONE;
        if (f->len >= GP_MAX_ENCODED) {
            f->overflow = true;
            f->len = 0;
            return GP_NONE;
        }
        f->buf[f->len++] = byte;
        return GP_NONE;
    }
    /* Delimiter. */
    if (f->overflow) {
        f->overflow = false;
        f->errors++;
        return GP_ERROR;
    }
    size_t enc = f->len;
    f->len = 0;
    if (enc == 0) return GP_NONE;
    size_t n = gp_cobs_decode(f->buf, enc, f->buf);
    if (n == (size_t)-1 || n < 3) {
        f->errors++;
        return GP_ERROR;
    }
    uint16_t want = (uint16_t)((f->buf[n - 2] << 8) | f->buf[n - 1]);
    if (gp_crc16(f->buf, n - 2, 0xFFFF) != want) {
        f->errors++;
        return GP_ERROR;
    }
    f->packets++;
    out->type = f->buf[0];
    out->payload = f->buf + 1;
    out->len = n - 3;
    return GP_PACKET;
}

bool gp_parse_draw(const uint8_t *p, size_t len, gp_draw_t *d) {
    if (len < 9) return false;
    d->x = gp_rd16(p);
    d->y = gp_rd16(p + 2);
    d->w = gp_rd16(p + 4);
    d->h = gp_rd16(p + 6);
    d->encoding = p[8];
    d->data = p + 9;
    d->len = len - 9;
    if (d->w == 0 || d->h == 0) return false;
    if ((uint32_t)d->x + d->w > GP_WIDTH || (uint32_t)d->y + d->h > GP_HEIGHT) return false;
    uint32_t total = (uint32_t)d->w * d->h;
    switch (d->encoding) {
    case GP_ENC_RAW565:
        return d->len == (size_t)total * 2;
    case GP_ENC_RLE565: {
        uint32_t count = 0;
        size_t i = 0;
        while (i < d->len) {
            uint8_t c = d->data[i++];
            uint32_t n;
            size_t bytes;
            if (c < 0x80) {
                n = (uint32_t)c + 1;
                bytes = (size_t)n * 2;
            } else {
                n = (uint32_t)(c & 0x7F) + 2;
                bytes = 2;
            }
            if (i + bytes > d->len || count + n > total) return false;
            i += bytes;
            count += n;
        }
        return count == total;
    }
    case GP_ENC_JPEG:
        return gj_wire_check(d->data, d->len, d->w, d->h);
    case GP_ENC_DEFLATE565:
        /* gp_decode_deflate_draw checks the stream itself. */
        return d->len > 0;
    default:
        return false;
    }
}

bool gp_decode_jpeg_draw(const gp_draw_t *d, uint8_t *buf, const gp_sink_t *s) {
    if (d->encoding != GP_ENC_JPEG || !gj_decode_wire(d->data, d->len, d->w, d->h, buf)) return false;
    s->pixels(s->ctx, buf, (size_t)d->w * d->h);
    return true;
}

static void deflate_pixels(void *ctx, const uint8_t *bytes, size_t n) {
    const gp_sink_t *s = ctx;
    s->pixels(s->ctx, bytes, n / 2);
}

bool gp_decode_deflate_draw(const gp_draw_t *d, gz_t *z, const gp_sink_t *s) {
    size_t bytes = (size_t)d->w * d->h * 2;
    if (d->encoding != GP_ENC_DEFLATE565) return false;
    /* One pass. The total is even and so is every chunk, so no pixel is
     * split; a stream that turns out bad has drawn its full windows. */
    return gz_inflate(z, d->data, d->len, bytes, deflate_pixels, (void *)(uintptr_t)s);
}

bool gp_parse_scroll(const uint8_t *p, size_t len, uint16_t *offset) {
    if (len < GP_SCROLL_SIZE) return false;
    uint16_t v = gp_rd16(p);
    if (v >= GP_WIDTH) return false;
    *offset = v;
    return true;
}

void gp_decode_draw(const gp_draw_t *d, const gp_sink_t *s) {
    if (d->encoding == GP_ENC_RAW565) {
        s->pixels(s->ctx, d->data, (size_t)d->w * d->h);
        return;
    }
    if (d->encoding != GP_ENC_RLE565) return;
    size_t i = 0;
    while (i < d->len) {
        uint8_t c = d->data[i++];
        if (c < 0x80) {
            size_t n = (size_t)c + 1;
            s->pixels(s->ctx, d->data + i, n);
            i += n * 2;
        } else {
            uint16_t v = (uint16_t)((d->data[i] << 8) | d->data[i + 1]);
            s->fill(s->ctx, v, (size_t)(c & 0x7F) + 2);
            i += 2;
        }
    }
}

size_t gp_encode_packet(uint8_t type, const uint8_t *payload, size_t len, uint8_t *out) {
    if (len > GP_MAX_PAYLOAD) return 0;
    /* Build the raw packet at the tail of out, then COBS-encode it to the
     * front. Encoding never writes past the read position plus one, and the
     * gap we leave is the maximum overhead, so this is safe in place. */
    size_t raw = len + 3;
    size_t overhead = raw / 254 + 1;
    uint8_t *tmp = out + overhead;
    tmp[0] = type;
    if (len) memmove(tmp + 1, payload, len);
    uint16_t crc = gp_crc16(tmp, len + 1, 0xFFFF);
    tmp[len + 1] = (uint8_t)(crc >> 8);
    tmp[len + 2] = (uint8_t)crc;
    size_t n = gp_cobs_encode(tmp, raw, out);
    out[n] = 0;
    return n + 1;
}

void gp_write_info(const gp_info_t *in, uint8_t *o) {
    memset(o, 0, GP_INFO_SIZE);
    o[0] = in->protocol;
    o[1] = in->fw_major;
    o[2] = in->fw_minor;
    o[3] = in->fw_patch;
    gp_wr16(o + 4, in->width);
    gp_wr16(o + 6, in->height);
    o[8] = in->panel;
    o[9] = in->touch;
    memcpy(o + 10, in->uid, 6);
    gp_wr16(o + 16, in->max_payload);
    o[18] = in->flags;
    o[19] = in->encodings;
    gp_wr32(o + 20, in->panel_id);
    o[24] = in->reset_reason;
    o[25] = in->features;
    gp_wr32(o + 26, in->uptime_ms);
    gp_wr32(o + 30, in->free_heap);
    gp_wr32(o + 34, in->max_baud);
}

/* ---- line speed ---------------------------------------------------------- */

static const uint32_t gp_rates[] = {GP_DEFAULT_BAUD, 1500000u, 2000000u};
const uint32_t gp_base_rates[GP_BASE_RATE_COUNT] = {GP_DEFAULT_BAUD, 460800u, 230400u, 115200u};

bool gp_speed_supported(const gp_speed_t *s, uint32_t baud) {
    for (size_t i = 0; i < sizeof gp_rates / sizeof gp_rates[0]; i++)
        if (gp_rates[i] == baud && baud <= s->max_baud) return true;
    return baud == s->base;
}

void gp_speed_init(gp_speed_t *s, uint32_t max_baud) {
    memset(s, 0, sizeof *s);
    s->max_baud = max_baud < GP_DEFAULT_BAUD ? GP_DEFAULT_BAUD : max_baud;
    s->base = GP_DEFAULT_BAUD;
    s->baud = GP_DEFAULT_BAUD;
}

uint8_t gp_speed_request(gp_speed_t *s, uint32_t baud) {
    if (!gp_speed_supported(s, baud)) return GP_SPEED_UNSUPPORTED;
    s->pending = baud;
    return GP_SPEED_OK;
}

uint32_t gp_speed_take_switch(gp_speed_t *s, uint32_t now_ms) {
    uint32_t to = s->pending;
    if (!to) return 0;
    s->pending = 0;
    s->baud = to;
    s->switched_ms = now_ms;
    s->last_valid_ms = now_ms;
    s->on_probation = to != s->base;
    s->noisy = false;
    return to;
}

void gp_speed_valid_packet(gp_speed_t *s, uint32_t now_ms) {
    s->last_valid_ms = now_ms;
    s->on_probation = false;
    s->noisy = false;
    if (s->baud == s->base) s->locked = true;
}

uint32_t gp_speed_undecoded(gp_speed_t *s, uint32_t now_ms) {
    /* At a negotiated faster rate the probation and silence rules decide. */
    if (s->baud != s->base) return 0;
    if (!s->noisy || now_ms - s->noise_last_ms > GP_HUNT_STALE_MS) {
        s->noisy = true;
        s->noise_since_ms = now_ms;
    }
    s->noise_last_ms = now_ms;
    if (now_ms - s->noise_since_ms < (s->locked ? GP_HUNT_LOCKED_MS : GP_HUNT_DWELL_MS)) return 0;
    size_t i = 0;
    while (i < GP_BASE_RATE_COUNT && gp_base_rates[i] != s->base) i++;
    s->base = gp_base_rates[(i + 1) % GP_BASE_RATE_COUNT];
    s->baud = s->base;
    s->pending = 0;
    s->locked = false;
    s->noisy = false;
    return s->base;
}

uint32_t gp_speed_bye(gp_speed_t *s) {
    s->pending = 0;
    s->on_probation = false;
    /* The next host may be another one: follow it at once. */
    s->locked = false;
    s->noisy = false;
    if (s->baud == s->base) return 0;
    s->baud = s->base;
    return s->base;
}

uint32_t gp_speed_poll(gp_speed_t *s, uint32_t now_ms) {
    if (s->baud == s->base) return 0;
    uint32_t limit = s->on_probation ? GP_SPEED_PROBATION_MS : GP_SPEED_SILENCE_MS;
    uint32_t since = s->on_probation ? now_ms - s->switched_ms : now_ms - s->last_valid_ms;
    if (since < limit) return 0;
    s->baud = s->base;
    s->pending = 0;
    s->on_probation = false;
    return s->base;
}
