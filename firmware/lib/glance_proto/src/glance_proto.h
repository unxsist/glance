/*
 * Glance wire protocol, version 1: framing, CRC, packet parsing and pixel
 * decoding. Portable C99 with no platform dependencies: the firmware and the
 * host-side conformance test (firmware/host/replay.c) compile this same code.
 *
 * docs/protocol.md is the specification; keep this file in step with it.
 */
#ifndef GLANCE_PROTO_H
#define GLANCE_PROTO_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "glance_inflate.h"

#ifdef __cplusplus
extern "C" {
#endif

#define GP_PROTOCOL_VERSION 1
#define GP_WIDTH 320
#define GP_HEIGHT 240
#define GP_MAX_PAYLOAD 4096
/* type + payload + crc */
#define GP_MAX_DECODED (1 + GP_MAX_PAYLOAD + 2)
/* COBS adds one byte per started block of 254 bytes. */
#define GP_MAX_ENCODED (GP_MAX_DECODED + (GP_MAX_DECODED + 253) / 254)

/* Host to device. */
enum {
    GP_HELLO = 0x01,
    GP_DRAW = 0x02,
    GP_FRAME_END = 0x03,
    GP_BACKLIGHT = 0x04,
    GP_LED = 0x05,
    GP_TIME = 0x06,
    GP_ROTATE = 0x07,
    GP_TOUCH_CAL = 0x08,
    GP_CONFIG = 0x09,
    GP_REBOOT = 0x0A,
    GP_BYE = 0x0B,
    GP_SPEED = 0x0C,
    /* Wireless setup (firmware 0.3, docs/wireless.md). NET_JOIN is only
     * accepted over USB; its payload is parsed by gn_parse_join. */
    GP_NET_JOIN = 0x0D,
    GP_NET_FORGET = 0x0E,
    GP_NET_QUERY = 0x0F,
    /* Firmware 0.5: the panel shows its frame memory shifted sideways
     * (docs/protocol.md, section 5.1). Payload: offset u16. */
    GP_SCROLL = 0x10,
};

/* Device to host. */
enum {
    GP_INFO = 0x81,
    GP_ACK = 0x82,
    GP_TOUCH = 0x83,
    GP_BUTTON = 0x84,
    GP_LIGHT = 0x85,
    GP_LOG = 0x86,
    GP_SPEED_REPLY = 0x87,
    GP_NET_STATUS = 0x88, /* payload: gn_net_write_status */
};

/* A device lists the encodings it decodes in INFO, one bit per id.
 * DEFLATE565 is firmware 0.4+. */
enum { GP_ENC_RAW565 = 0, GP_ENC_RLE565 = 1, GP_ENC_JPEG = 2, GP_ENC_DEFLATE565 = 3 };

enum {
    GP_INFO_IDLE = 1 << 0,
    GP_INFO_BOOT = 1 << 1,
    GP_INFO_TIME_SYNCED = 1 << 2,
    GP_INFO_TOUCH_CALIBRATED = 1 << 3,
    GP_INFO_FLIPPED = 1 << 4,
    GP_INFO_WIRELESS = 1 << 5,            /* firmware has Wi-Fi (0.3+) */
    GP_INFO_WIRELESS_CONFIGURED = 1 << 6, /* a network and pairing key are stored */
};

/* INFO's `features` byte (offset 25, zero before firmware 0.5): what the
 * device does beyond the first version of the protocol. */
enum {
    GP_FEATURE_SCROLL = 1 << 0, /* takes SCROLL */
};

/* INFO is 34 bytes up to firmware 0.1; 0.2 appends max_baud (u32). */
#define GP_INFO_SIZE 38

/* Images for any board but the ESP32-2432S024 append one more byte, the
 * board (docs/protocol.md, section 3), making INFO GP_INFO_BOARD_SIZE
 * bytes. Absent reads as GP_BOARD_2432S024. */
#define GP_INFO_BOARD_SIZE 39
enum {
    GP_BOARD_2432S024 = 0, /* 2.4" */
    GP_BOARD_2432S028 = 1, /* 2.8" ("Cheap Yellow Display") */
};

/* ---- primitives ---------------------------------------------------------- */

/* CRC-16/CCITT-FALSE. Pass 0xFFFF as crc to start. */
uint16_t gp_crc16(const uint8_t *data, size_t len, uint16_t crc);

/* Returns the encoded length (no delimiter). out must hold len + len/254 + 1. */
size_t gp_cobs_encode(const uint8_t *in, size_t len, uint8_t *out);

/* Decodes in place or into out (out may equal in). Returns the decoded
 * length, or (size_t)-1 if the input is not valid COBS (contains 0x00 or a
 * code byte that points past the end). */
size_t gp_cobs_decode(const uint8_t *in, size_t len, uint8_t *out);

static inline uint16_t gp_rd16(const uint8_t *p) { return (uint16_t)(p[0] | (p[1] << 8)); }
static inline uint32_t gp_rd32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}
static inline void gp_wr16(uint8_t *p, uint16_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }
static inline void gp_wr32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); p[2] = (uint8_t)(v >> 16); p[3] = (uint8_t)(v >> 24);
}

/* ---- receiving ------------------------------------------------------------ */

typedef struct {
    uint8_t type;
    const uint8_t *payload; /* points into the framer's buffer */
    size_t len;
} gp_packet_t;

typedef struct {
    uint8_t buf[GP_MAX_ENCODED];
    size_t len;
    bool overflow;      /* current frame is too long; skip to the next 0x00 */
    uint32_t packets;   /* valid packets */
    uint32_t errors;    /* dropped frames */
} gp_framer_t;

void gp_framer_init(gp_framer_t *f);

typedef enum { GP_NONE = 0, GP_PACKET = 1, GP_ERROR = -1 } gp_result_t;

/* Feeds one byte. On GP_PACKET, *out is valid until the next call. */
gp_result_t gp_framer_push(gp_framer_t *f, uint8_t byte, gp_packet_t *out);

/* ---- DRAW --------------------------------------------------------------- */

typedef struct {
    uint16_t x, y, w, h;
    uint8_t encoding;
    const uint8_t *data;
    size_t len;
} gp_draw_t;

/* Pixel sink. Pixels arrive in row-major order for the DRAW's rectangle.
 * `pixels` receives n pixels as big-endian RGB565 bytes (2n bytes) that can
 * go to the panel as they are; `fill` receives one pixel value (host order,
 * 0xRRRRRGGGGGGBBBBB) repeated n times. */
typedef struct {
    void *ctx;
    void (*pixels)(void *ctx, const uint8_t *be565, size_t n);
    void (*fill)(void *ctx, uint16_t rgb565, size_t n);
} gp_sink_t;

/* Parses and fully validates a DRAW payload (bounds, encoding, exact pixel
 * count). Returns false for anything that must not be drawn. For JPEG and
 * DEFLATE565 it checks what can be known without decoding; their decode
 * functions below find the rest, still before anything is drawn. */
bool gp_parse_draw(const uint8_t *payload, size_t len, gp_draw_t *out);

/* Streams a RAW565 or RLE565 DRAW validated by gp_parse_draw into the sink.
 * (JPEG and DEFLATE565 have their own functions; this one ignores them.) */
void gp_decode_draw(const gp_draw_t *d, const gp_sink_t *sink);

/* A JPEG DRAW (validated by gp_parse_draw, which checks only its header and
 * size) is decoded in full into `buf` (GJ_MAX_PIXELS * 2 bytes, see
 * glance_jpeg.h) and handed to the sink's `pixels` only if every byte of it
 * was valid. Returns false, with nothing sent to the sink, otherwise: the
 * device then counts a bad DRAW and leaves the screen alone. */
bool gp_decode_jpeg_draw(const gp_draw_t *d, uint8_t *buf, const gp_sink_t *sink);

/* A DEFLATE565 DRAW (docs/protocol.md, section 4.2): one raw DEFLATE stream
 * of the rectangle's pixels as RAW565 would send them, inflated into the
 * sink's `pixels` in one pass, GZ_WINDOW / 2 pixels at a time, from memory
 * that is 4-byte aligned. Returns false for a stream that is not well
 * formed, does not give exactly w * h pixels or reaches back more than
 * GZ_WINDOW bytes: the device then counts a bad DRAW, and the host repaints.
 * The fault is found where it is in the stream, so the pixels of every full
 * window before it have gone to the sink by then (none at all for a DRAW of
 * at most GZ_WINDOW / 2 pixels). `z` is working memory (about 11 KB) that
 * starts zeroed or goes through gz_init once. */
bool gp_decode_deflate_draw(const gp_draw_t *d, gz_t *z, const gp_sink_t *sink);

/* ---- SCROLL -------------------------------------------------------------- */

#define GP_SCROLL_SIZE 2

/* SCROLL payload: offset u16, 0 to GP_WIDTH - 1. Display column x then
 * shows frame memory column (x + offset) mod GP_WIDTH; DRAW goes on
 * addressing frame memory. False for a short payload or an offset that is
 * not on the screen (an error, counted in the next ACK). */
bool gp_parse_scroll(const uint8_t *payload, size_t len, uint16_t *offset);

/* ---- sending -------------------------------------------------------------- */

/* Frames a packet: COBS(type, payload, crc) followed by 0x00. out must hold
 * GP_MAX_ENCODED + 1 bytes. Returns the number of bytes written, 0 if the
 * payload is too long. */
size_t gp_encode_packet(uint8_t type, const uint8_t *payload, size_t len, uint8_t *out);

/* ---- small helpers for the device ---------------------------------------- */

typedef struct {
    uint8_t protocol, fw_major, fw_minor, fw_patch;
    uint16_t width, height;
    uint8_t panel, touch;
    uint8_t uid[6];
    uint16_t max_payload;
    uint8_t flags, encodings;
    uint32_t panel_id;
    uint8_t reset_reason;
    uint8_t features; /* GP_FEATURE_ bits */
    uint32_t uptime_ms, free_heap;
    uint32_t max_baud; /* fastest line rate SPEED may ask for, 0: none */
} gp_info_t;

/* Writes GP_INFO_SIZE bytes. */
void gp_write_info(const gp_info_t *info, uint8_t *out);

/* ---- line speed (docs/protocol.md, section 9) ---------------------------- */

/* A device has a base rate, where it listens for a host, and may be asked
 * to go faster from there.
 *
 * Base rate. It starts at GP_DEFAULT_BAUD after a reset. Some USB bridges
 * and drivers cannot do that rate (a CH340 under macOS: fine at 460800,
 * nothing at 921600), so the device follows the host: bytes that keep
 * arriving without ever making a valid packet mean the host is sending at
 * another rate, and the device moves to the next one of gp_base_rates, round
 * and round until a packet passes its CRC. It moves
 *   - after GP_HUNT_DWELL_MS of such bytes while no packet has been valid at
 *     this rate yet (a host looking for the device says HELLO every 100 ms);
 *   - after GP_HUNT_LOCKED_MS of them once a packet has been (a link that
 *     worked is not dropped for a burst of noise).
 * Bytes that stop arriving move nothing: a silent line stays where it is.
 *
 * Faster. A host may ask for a faster rate with SPEED; the device answers at
 * the old rate, switches, and keeps the new rate only while valid packets
 * keep arriving:
 *   - none within GP_SPEED_PROBATION_MS of the switch: back to the base rate;
 *   - later, none for GP_SPEED_SILENCE_MS: back to the base rate;
 *   - BYE: back to the base rate. A reset: back to GP_DEFAULT_BAUD (no rate
 *     is ever stored).
 * So a failed attempt, a vanished host or a host that gave up costs at most
 * a few seconds; the board is always reachable at its base rate, and a host
 * that sends HELLO at any base rate gets it there. */
#define GP_DEFAULT_BAUD 921600u
#define GP_SPEED_PROBATION_MS 1500u
#define GP_SPEED_SILENCE_MS 2500u
#define GP_BASE_RATE_COUNT 4
extern const uint32_t gp_base_rates[GP_BASE_RATE_COUNT]; /* 921600, 460800, 230400, 115200 */
#define GP_HUNT_DWELL_MS 150u
#define GP_HUNT_LOCKED_MS 1000u
/* Undecodable bytes further apart than this are separate incidents (more
 * than a host's 1 s heartbeat, so an idle host is followed too). */
#define GP_HUNT_STALE_MS 1500u

enum { GP_SPEED_OK = 0, GP_SPEED_UNSUPPORTED = 1 };

typedef struct {
    uint32_t max_baud;   /* fastest rate offered, GP_DEFAULT_BAUD for none */
    uint32_t base;       /* rate the device listens for a host at */
    uint32_t baud;       /* rate the port runs at */
    uint32_t pending;    /* rate to switch to once the reply is out, 0 none */
    uint32_t switched_ms;
    uint32_t last_valid_ms;
    uint32_t noise_since_ms; /* first undecodable byte of this incident */
    uint32_t noise_last_ms;  /* latest one */
    bool on_probation;   /* switched, no valid packet at the new rate yet */
    bool locked;         /* a packet has been valid at this base rate */
    bool noisy;          /* undecodable bytes since the last valid packet */
} gp_speed_t;

/* Rates a device may offer: its base rate and the faster ones up to max_baud. */
bool gp_speed_supported(const gp_speed_t *s, uint32_t baud);
void gp_speed_init(gp_speed_t *s, uint32_t max_baud);
/* A SPEED request: returns the status to reply with (in a SPEED_REPLY,
 * sent at the current rate). On GP_SPEED_OK, call gp_speed_take_switch
 * once the reply has left the UART. */
uint8_t gp_speed_request(gp_speed_t *s, uint32_t baud);
/* The rate to switch the port to now, or 0. Starts probation. */
uint32_t gp_speed_take_switch(gp_speed_t *s, uint32_t now_ms);
/* Every packet that passed its CRC, of any type. */
void gp_speed_valid_packet(gp_speed_t *s, uint32_t now_ms);
/* Bytes arrived and no packet among them passed its CRC. Returns the base
 * rate to move the port to now, or 0. */
uint32_t gp_speed_undecoded(gp_speed_t *s, uint32_t now_ms);
/* BYE: the host is leaving. Returns the rate to switch to, or 0. */
uint32_t gp_speed_bye(gp_speed_t *s);
/* Call often. Returns the base rate when the port must fall back now, else 0. */
uint32_t gp_speed_poll(gp_speed_t *s, uint32_t now_ms);

/* SPEED payload (host to device): baud u32. SPEED_REPLY: baud u32, status u8. */
#define GP_SPEED_SIZE 4
#define GP_SPEED_REPLY_SIZE 5

#ifdef __cplusplus
}
#endif

#endif
