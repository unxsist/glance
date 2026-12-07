#include "link.h"

#include <Arduino.h>
#include <esp_mac.h>
#include <soc/rtc_wdt.h>
#include <stdarg.h>

#include "config.h"
#include "device.h"
#include "display.h"
#include "glance_proto.h"
#include "settings.h"
#include "touch.h"

static gp_framer_t framer;
static bool started = false;
static uint8_t tx[GP_MAX_ENCODED + 1];
// Pixels are copied here before going to the panel: runs inside a packet can
// start at odd addresses, and LovyanGFX reads them 16 bits at a time.
static uint16_t aligned[GP_MAX_PAYLOAD / 2];

void link_open() {
    Serial.setRxBufferSize(16384);
    Serial.setTxBufferSize(1024);
    Serial.begin(LINK_BAUD);
    gp_framer_init(&framer);
}

bool link_started() { return started; }

void link_send(uint8_t type, const uint8_t *payload, size_t len) {
    if (!started) return;
    size_t n = gp_encode_packet(type, payload, len, tx);
    if (n) Serial.write(tx, n);
}

void link_log(uint8_t level, const char *fmt, ...) {
    char buf[200];
    buf[0] = (char)level;
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf + 1, sizeof buf - 1, fmt, ap);
    va_end(ap);
    if (n < 0) return;
    size_t len = (size_t)n < sizeof buf - 2 ? (size_t)n : sizeof buf - 2;
    if (started) {
        link_send(GP_LOG, (const uint8_t *)buf, len + 1);
    } else {
        Serial.print("glance: ");
        Serial.write((const uint8_t *)buf + 1, len);
        Serial.print("\r\n");
    }
}

void link_send_info(uint8_t extra_flags) {
    gp_info_t info = {};
    info.protocol = GP_PROTOCOL_VERSION;
    info.fw_major = GLANCE_FW_MAJOR;
    info.fw_minor = GLANCE_FW_MINOR;
    info.fw_patch = GLANCE_FW_PATCH;
    info.width = GP_WIDTH;
    info.height = GP_HEIGHT;
    info.panel = (uint8_t)display_info.kind;
    info.touch = (uint8_t)touch_kind;
    esp_efuse_mac_get_default(info.uid);
    info.max_payload = GP_MAX_PAYLOAD;
    uint8_t flags = extra_flags;
    if (dev.idle) flags |= GP_INFO_IDLE;
    if (dev.boot_flag) flags |= GP_INFO_BOOT;
    if (dev.time_synced) flags |= GP_INFO_TIME_SYNCED;
    if (settings.has_calibration) flags |= GP_INFO_TOUCH_CALIBRATED;
    if (settings.flipped) flags |= GP_INFO_FLIPPED;
    info.flags = flags;
    info.encodings = (1 << GP_ENC_RAW565) | (1 << GP_ENC_RLE565);
    info.panel_id = display_info.id04;
    info.reset_reason = (uint8_t)esp_reset_reason();
    info.uptime_ms = millis();
    info.free_heap = ESP.getFreeHeap();
    uint8_t payload[GP_INFO_SIZE];
    gp_write_info(&info, payload);
    dev.boot_flag = false;
    link_send(GP_INFO, payload, sizeof payload);
}

void link_begin() {
    link_log(0, "link starting at %d baud; packets follow", LINK_BAUD);
    Serial.flush();
    started = true;
    const uint8_t delimiters[4] = {0, 0, 0, 0};
    Serial.write(delimiters, sizeof delimiters);
    link_send_info(0);
}

// ---- DRAW -----------------------------------------------------------------

static void sink_pixels(void *, const uint8_t *be, size_t n) {
    memcpy(aligned, be, n * 2);
    lcd.writePixels((const lgfx::swap565_t *)aligned, (int32_t)n);
}

static void sink_fill(void *, uint16_t rgb565, size_t n) { lcd.writeColor(rgb565, (uint32_t)n); }

static void handle_draw(const gp_packet_t &p) {
    gp_draw_t d;
    if (dev.incompatible_host || !gp_parse_draw(p.payload, p.len, &d)) {
        dev.bad_draws++;
        dev.errors_since_ack++;
        return;
    }
    if (dev.idle) {
        app_leave_idle();  // clears the screen and sends INFO with the idle flag
    }
    static const gp_sink_t sink = {nullptr, sink_pixels, sink_fill};
    lcd.startWrite();
    lcd.setWindow(d.x, d.y, d.x + d.w - 1, d.y + d.h - 1);
    gp_decode_draw(&d, &sink);
    lcd.endWrite();
    dev.draws++;
}

// ---- Dispatch ---------------------------------------------------------------

static void handle(const gp_packet_t &p) {
    dev.last_valid_ms = millis();
    const uint8_t *b = p.payload;
    switch (p.type) {
    case GP_HELLO:
        if (p.len < 1) { dev.errors_since_ack++; break; }
        dev.incompatible_host = b[0] != GP_PROTOCOL_VERSION;
        dev.errors_since_ack = 0;
        dev.host_seen_ms = millis();
        link_send_info(0);
        if (dev.incompatible_host) link_log(2, "host speaks protocol %u, firmware %u", b[0], GP_PROTOCOL_VERSION);
        break;
    case GP_DRAW:
        handle_draw(p);
        break;
    case GP_FRAME_END: {
        if (p.len < 2) { dev.errors_since_ack++; break; }
        dev.frames++;
        uint8_t ack[4];
        gp_wr16(ack, gp_rd16(b));
        gp_wr16(ack + 2, dev.errors_since_ack);
        dev.errors_since_ack = 0;
        link_send(GP_ACK, ack, sizeof ack);
        break;
    }
    case GP_BACKLIGHT:
        if (p.len < 1) { dev.errors_since_ack++; break; }
        dev.host_backlight = b[0];
        app_apply_backlight();
        break;
    case GP_LED:
        if (p.len < 3) { dev.errors_since_ack++; break; }
        app_set_led(b[0], b[1], b[2]);
        break;
    case GP_TIME:
        if (p.len < 6) { dev.errors_since_ack++; break; }
        dev.sync_unix = gp_rd32(b);
        dev.sync_tz = (int16_t)gp_rd16(b + 4);
        dev.sync_millis = millis();
        dev.time_synced = true;
        break;
    case GP_ROTATE:
        if (p.len < 1) { dev.errors_since_ack++; break; }
        app_set_flipped(b[0] != 0);
        break;
    case GP_TOUCH_CAL: {
        if (p.len < 24) { dev.errors_since_ack++; break; }
        Calibration c;
        c.ax = (int32_t)gp_rd32(b);
        c.bx = (int32_t)gp_rd32(b + 4);
        c.cx = (int32_t)gp_rd32(b + 8);
        c.ay = (int32_t)gp_rd32(b + 12);
        c.by = (int32_t)gp_rd32(b + 16);
        c.cy = (int32_t)gp_rd32(b + 20);
        bool reset = !c.ax && !c.bx && !c.cx && !c.ay && !c.by && !c.cy;
        settings.has_calibration = !reset;
        settings.calibration = c;
        settings_save();
        link_log(0, reset ? "touch calibration reset to default" : "touch calibration saved");
        break;
    }
    case GP_CONFIG: {
        if (p.len < 5) { dev.errors_since_ack++; break; }
        int32_t value = (int32_t)gp_rd32(b + 1);
        if (settings_apply_config(b[0], value)) {
            link_log(0, "config %u=%ld saved%s", b[0], (long)value, b[0] == 7 ? "" : "; send REBOOT to apply");
        } else {
            link_log(1, "config %u=%ld rejected", b[0], (long)value);
        }
        break;
    }
    case GP_REBOOT:
        if (p.len >= 1 && b[0] == 1) {
            // Full chip reset through the RTC watchdog. Unlike a software
            // restart it re-reads the boot pins, so a host that holds GPIO0
            // low (DTR asserted, RTS not) lands in the ROM's download mode
            // without having to time the two reset lines against each other.
            link_log(0, "full reset");
            Serial.flush();
            delay(20);
            rtc_wdt_protect_off();
            rtc_wdt_disable();
            rtc_wdt_set_stage(RTC_WDT_STAGE0, RTC_WDT_STAGE_ACTION_RESET_RTC);
            rtc_wdt_set_time(RTC_WDT_STAGE0, 30);
            rtc_wdt_enable();
            rtc_wdt_protect_on();
            for (;;) {
            }
        }
        link_log(0, "rebooting");
        Serial.flush();
        delay(20);
        ESP.restart();
        break;
    case GP_BYE:
        app_enter_idle();
        break;
    default:
        break;  // unknown types are ignored
    }
}

void link_poll() {
    // Bounded so touches and buttons still get a turn under a full frame.
    uint8_t chunk[256];
    size_t budget = 16384;
    while (budget > 0) {
        int avail = Serial.available();
        if (avail <= 0) break;
        size_t n = Serial.read(chunk, (size_t)avail < sizeof chunk ? (size_t)avail : sizeof chunk);
        if (n == 0) break;
        budget = n > budget ? 0 : budget - n;
        for (size_t i = 0; i < n; i++) {
            gp_packet_t p;
            gp_result_t r = gp_framer_push(&framer, chunk[i], &p);
            if (r == GP_PACKET) {
                dev.packets++;
                handle(p);
            } else if (r == GP_ERROR) {
                dev.errors++;
                dev.errors_since_ack++;
            }
        }
    }
}
