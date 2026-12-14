#include "link.h"

#include <Arduino.h>
#include <esp_mac.h>
#include <soc/rtc_wdt.h>
#include <stdarg.h>

#include "config.h"
#include "device.h"
#include "display.h"
#include "glance_jpeg.h"
#include "glance_proto.h"
#include "net.h"
#include "settings.h"
#include "touch.h"
#include "ui.h"

static gp_framer_t framer;      // USB serial
static gp_framer_t net_framer;  // the Wi-Fi link (net.cpp)
static bool started = false;
// A host counts as talking over USB while valid packets arrive on serial
// (and it has not said BYE). Meanwhile the Wi-Fi link stays closed: a board
// has one host at a time, and USB wins (docs/wireless.md).
static const uint32_t kUsbActiveMs = 5000;
static uint32_t usb_heard_ms = 0;
static bool usb_heard = false;
static bool forget_pending = false;
static uint8_t tx[GP_MAX_ENCODED + 1];
// Pixels are copied here before going to the panel: runs inside a packet can
// start at odd addresses, and LovyanGFX reads them 16 bits at a time.
static uint16_t aligned[GP_MAX_PAYLOAD / 2];
// A JPEG DRAW is decoded whole into this before anything reaches the panel
// (a bad one is refused without drawing). 32 KB.
static uint16_t jpeg_pixels[GJ_MAX_PIXELS];
// The DEFLATE565 decoder: Huffman tables and a 4 KB window, 11 KB. Static,
// so zeroed, which is how a gz_t has to start.
static gz_t inflater;
static gp_speed_t speed;
// The base rate moved and no packet has been valid at the new one yet.
static bool hunted = false;
static bool settled_pending = false;
static bool announce_boot = false;
static bool heard_since_boot = false;
// For link_foreign_bytes: when bytes last arrived on serial, and when the
// last valid packet did. 0 is "never" (millis() is past it by then).
static uint32_t serial_rx_ms = 0, serial_packet_ms = 0;
static const uint32_t kForeignMs = 1500;

void link_open() {
    Serial.setRxBufferSize(16384);
    Serial.setTxBufferSize(1024);
    Serial.begin(LINK_BAUD);
    gp_framer_init(&framer);
    gp_framer_init(&net_framer);
    gp_speed_init(&speed, LINK_MAX_BAUD);
}

// Changes the line rate. Whatever half-packet the framer holds is from the
// old rate, so it is dropped.
static void set_baud(uint32_t baud) {
    Serial.flush();
    Serial.updateBaudRate(baud);
    gp_framer_init(&framer);
}

bool link_started() { return started; }

bool link_foreign_bytes() {
    uint32_t now = millis();
    // A host sends at least once a second (or the board goes idle), and a
    // frame that takes several polls to arrive ends in a packet within that.
    bool recent_bytes = serial_rx_ms != 0 && now - serial_rx_ms < kForeignMs;
    bool recent_packet = serial_packet_ms != 0 && now - serial_packet_ms < kForeignMs;
    return recent_bytes && !recent_packet;
}

// Output goes to the host that is talking: over Wi-Fi when that link is up
// (it never is while a host talks over USB), else over serial.
void link_send(uint8_t type, const uint8_t *payload, size_t len) {
    if (!started) return;
    size_t n = gp_encode_packet(type, payload, len, tx);
    if (!n) return;
    // The same COBS stream either way.
    if (net_online() && net_send(tx, n)) return;
    Serial.write(tx, n);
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
    uint8_t flags = extra_flags | GP_INFO_WIRELESS;
    if (net_configured()) flags |= GP_INFO_WIRELESS_CONFIGURED;
    if (dev.idle) flags |= GP_INFO_IDLE;
    if (dev.boot_flag) flags |= GP_INFO_BOOT;
    if (dev.time_synced) flags |= GP_INFO_TIME_SYNCED;
    if (settings.has_calibration) flags |= GP_INFO_TOUCH_CALIBRATED;
    if (settings.flipped) flags |= GP_INFO_FLIPPED;
    info.flags = flags;
    info.encodings = (1 << GP_ENC_RAW565) | (1 << GP_ENC_RLE565) | (1 << GP_ENC_JPEG) | (1 << GP_ENC_DEFLATE565);
    info.features = GP_FEATURE_SCROLL;
    info.max_baud = LINK_MAX_BAUD;
    info.panel_id = display_info.id04;
    info.reset_reason = (uint8_t)esp_reset_reason();
    info.uptime_ms = millis();
    info.free_heap = ESP.getFreeHeap();
    static_assert(GLANCE_BOARD_ID == GP_BOARD_2432S024 || GLANCE_BOARD_ID == GP_BOARD_2432S028, "INFO board byte");
    // The board byte goes only where it says something: a 2.4" image sends
    // the 38 bytes it always has (absent means GP_BOARD_2432S024).
    uint8_t payload[GLANCE_BOARD_ID ? GP_INFO_BOARD_SIZE : GP_INFO_SIZE];
    gp_write_info(&info, payload);
    if (GLANCE_BOARD_ID) payload[GP_INFO_SIZE] = GLANCE_BOARD_ID;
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

// What drawing costs, summed over every DRAW since boot (the counters wrap,
// differences do not): pixels, microseconds spent decoding and microseconds
// spent clocking pixels into the panel. The JPEG, DEFLATE and slide logs are
// differences of these.
static uint32_t total_px = 0, total_decode_us = 0, total_panel_us = 0;

static void sink_pixels(void *, const uint8_t *be, size_t n) {
    memcpy(aligned, be, n * 2);
    lcd.writePixels((const lgfx::swap565_t *)aligned, (int32_t)n);
}

static void sink_fill(void *, uint16_t rgb565, size_t n) { lcd.writeColor(rgb565, (uint32_t)n); }

// The JPEG buffer and the inflater's window are aligned already.
static void sink_jpeg(void *, const uint8_t *be, size_t n) {
    lcd.writePixels((const lgfx::swap565_t *)be, (int32_t)n);
}

// A DEFLATE565 DRAW goes to the panel as it inflates, a window (2048
// pixels) at a time. The panel is only touched once the first window is
// there, so a stream that is bad from the start (and any bad stream of up
// to 2048 pixels) changes nothing, not even the idle screen.
struct DeflateJob {
    const gp_draw_t *draw;
    bool begun;
};

static void deflate_to_panel(void *ctx, const uint8_t *be, size_t bytes) {
    uint32_t t = micros();
    DeflateJob *job = (DeflateJob *)ctx;
    if (!job->begun) {
        job->begun = true;
        if (dev.idle) app_leave_idle();
        const gp_draw_t &d = *job->draw;
        lcd.startWrite();
        lcd.setWindow(d.x, d.y, d.x + d.w - 1, d.y + d.h - 1);
    }
    lcd.writePixels((const lgfx::swap565_t *)be, (int32_t)(bytes / 2));
    total_panel_us += micros() - t;
}

static void bad_draw() {
    dev.bad_draws++;
    dev.errors_since_ack++;
}

static void handle_draw(const gp_packet_t &p) {
    gp_draw_t d;
    if (dev.incompatible_host || !gp_parse_draw(p.payload, p.len, &d)) {
        bad_draw();
        return;
    }
    uint32_t pixels = (uint32_t)d.w * d.h;
    if (d.encoding == GP_ENC_JPEG) {
        // Decode first; only a DRAW that decoded completely is drawn.
        // Decode and panel time are logged every 100 JPEG DRAWs, for
        // measuring a real board (glance-proto monitor shows LOG lines).
        static uint32_t n_draws = 0, px0 = 0, decode0 = 0, panel0 = 0;
        uint8_t *buf = (uint8_t *)jpeg_pixels;
        uint32_t t0 = micros();
        if (!gj_decode_wire(d.data, d.len, d.w, d.h, buf)) {
            bad_draw();
            return;
        }
        uint32_t t1 = micros();
        if (dev.idle) app_leave_idle();
        lcd.startWrite();
        lcd.setWindow(d.x, d.y, d.x + d.w - 1, d.y + d.h - 1);
        sink_jpeg(nullptr, buf, (size_t)pixels);
        lcd.endWrite();
        dev.draws++;
        total_decode_us += t1 - t0;
        total_panel_us += micros() - t1;
        total_px += pixels;
        if (++n_draws == 100) {
            link_log(0, "jpeg: 100 draws, %lu px, decode %lu us, panel %lu us", (unsigned long)(total_px - px0),
                     (unsigned long)(total_decode_us - decode0), (unsigned long)(total_panel_us - panel0));
            n_draws = 0;
        }
        if (n_draws == 0) {
            px0 = total_px;
            decode0 = total_decode_us;
            panel0 = total_panel_us;
        }
        return;
    }
    if (d.encoding == GP_ENC_DEFLATE565) {
        // One pass: inflated straight to the panel. A stream that turns out
        // bad on the way has drawn the windows before the fault; it is
        // counted, the ACK says so and the host repaints. (Up to firmware
        // 0.4 every stream was first checked from end to end, which cost
        // 0.35 ms a DRAW and 8 ms a full screen on a real board.) The times
        // are logged every 100 DEFLATE DRAWs, as for JPEG.
        static uint32_t n_draws = 0, px0 = 0, decode0 = 0, panel0 = 0;
        DeflateJob job = {&d, false};
        uint32_t t0 = micros();
        uint32_t panel_before = total_panel_us;
        bool ok = gz_inflate(&inflater, d.data, d.len, (size_t)pixels * 2, deflate_to_panel, &job);
        if (job.begun) lcd.endWrite();
        // What is left of the pass once the panel's share is taken out.
        total_decode_us += (micros() - t0) - (total_panel_us - panel_before);
        if (!ok) {
            bad_draw();
            return;
        }
        dev.draws++;
        total_px += pixels;
        if (++n_draws == 100) {
            link_log(0, "deflate: 100 draws, %lu px, inflate %lu us, panel %lu us", (unsigned long)(total_px - px0),
                     (unsigned long)(total_decode_us - decode0), (unsigned long)(total_panel_us - panel0));
            n_draws = 0;
        }
        if (n_draws == 0) {
            px0 = total_px;
            decode0 = total_decode_us;
            panel0 = total_panel_us;
        }
        return;
    }
    if (dev.idle) {
        app_leave_idle();  // clears the screen and sends INFO with the idle flag
    }
    static const gp_sink_t sink = {nullptr, sink_pixels, sink_fill};
    uint32_t t0 = micros();
    lcd.startWrite();
    lcd.setWindow(d.x, d.y, d.x + d.w - 1, d.y + d.h - 1);
    gp_decode_draw(&d, &sink);
    lcd.endWrite();
    dev.draws++;
    total_panel_us += micros() - t0;
    total_px += pixels;
}

// ---- SCROLL -----------------------------------------------------------------

// A page slide is a run of frames that each move the scroll offset, from 0
// until it is back at 0 (docs/protocol.md, section 5.1). Its timing is
// logged when it ends, so a host's log shows what the board made of it:
//   slide: 28 steps in 214 ms (longest 13 ms), 76800 px, decode 14300 us, panel 31900 us
// "decode" and "panel" are sums over the slide's DRAWs; divide by the steps.
static struct {
    bool active, finished;
    uint16_t steps;
    uint32_t start_us, last_us, longest_us;
    uint32_t px0, decode0, panel0;
} slide;
// The frame being received: when its first DRAW or SCROLL arrived, and the
// drawing totals then (a slide's first step starts with its DRAWs).
static bool frame_open = false;
static uint32_t frame_us = 0, frame_px0 = 0, frame_decode0 = 0, frame_panel0 = 0;

static void note_frame_packet() {
    if (frame_open) return;
    frame_open = true;
    frame_us = micros();
    frame_px0 = total_px;
    frame_decode0 = total_decode_us;
    frame_panel0 = total_panel_us;
}

static void handle_scroll(const gp_packet_t &p) {
    uint16_t offset;
    if (dev.incompatible_host || !gp_parse_scroll(p.payload, p.len, &offset)) {
        dev.errors_since_ack++;
        return;
    }
    // The firmware's own screens are never scrolled; the host repaints
    // (and sends SCROLL 0 first) once its DRAW has ended the idle screen.
    if (dev.idle) return;
    if (slide.active && display_scroll() == 0) {
        // Something else put the offset back (HELLO, a rotation).
        link_log(1, "slide: abandoned after %u steps", slide.steps);
        slide.active = false;
    }
    if (!slide.active && offset != 0) {
        slide.active = true;
        slide.finished = false;
        slide.steps = 0;
        slide.start_us = slide.last_us = frame_us;
        slide.longest_us = 0;
        slide.px0 = frame_px0;
        slide.decode0 = frame_decode0;
        slide.panel0 = frame_panel0;
    }
    display_set_scroll(offset);
    if (!slide.active) return;
    uint32_t now = micros();
    slide.steps++;
    if (now - slide.last_us > slide.longest_us) slide.longest_us = now - slide.last_us;
    slide.last_us = now;
    if (offset == 0) slide.finished = true;
}

// After the ACK is out, so the log line never delays a frame.
static void log_finished_slide() {
    if (!slide.active || !slide.finished) return;
    slide.active = false;
    link_log(0, "slide: %u steps in %lu ms (longest %lu ms), %lu px, decode %lu us, panel %lu us", slide.steps,
             (unsigned long)((slide.last_us - slide.start_us + 500) / 1000), (unsigned long)((slide.longest_us + 500) / 1000),
             (unsigned long)(total_px - slide.px0), (unsigned long)(total_decode_us - slide.decode0),
             (unsigned long)(total_panel_us - slide.panel0));
}

// ---- Dispatch ---------------------------------------------------------------

static void send_net_status() {
    uint8_t st[GN_STATUS_MAX];
    link_send(GP_NET_STATUS, st, net_status(st));
}

// `from_net`: the packet came over Wi-Fi. Everything behaves the same
// either way except line speed (serial only) and NET_JOIN (USB only: the
// network settings are changed by whoever holds the board).
static void handle(const gp_packet_t &p, bool from_net) {
    dev.last_valid_ms = millis();
    if (!from_net) gp_speed_valid_packet(&speed, dev.last_valid_ms);
    const uint8_t *b = p.payload;
    switch (p.type) {
    case GP_HELLO:
        if (p.len < 1) { dev.errors_since_ack++; break; }
        dev.incompatible_host = b[0] != GP_PROTOCOL_VERSION;
        dev.errors_since_ack = 0;
        dev.host_seen_ms = millis();
        // A host that starts afresh knows nothing of a slide under way.
        display_set_scroll(0);
        link_send_info(0);
        if (dev.incompatible_host) link_log(2, "host speaks protocol %u, firmware %u", b[0], GP_PROTOCOL_VERSION);
        break;
    case GP_DRAW:
        note_frame_packet();
        handle_draw(p);
        break;
    case GP_SCROLL:
        note_frame_packet();
        handle_scroll(p);
        break;
    case GP_FRAME_END: {
        if (p.len < 2) { dev.errors_since_ack++; break; }
        dev.frames++;
        uint8_t ack[4];
        gp_wr16(ack, gp_rd16(b));
        gp_wr16(ack + 2, dev.errors_since_ack);
        dev.errors_since_ack = 0;
        link_send(GP_ACK, ack, sizeof ack);
        frame_open = false;
        log_finished_slide();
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
            // The idle timeout, the SPI clock and the scroll direction apply
            // at once; the rest is read when the panel is set up.
            bool now = b[0] == 6 || b[0] == 7 || b[0] == 8;
            if (b[0] == 6) display_set_spi_mhz(settings.spi_mhz);
            link_log(0, "config %u=%ld saved%s", b[0], (long)value, now ? "" : "; send REBOOT to apply");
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
        if (!from_net) {
            usb_heard = false;  // the USB host left: Wi-Fi may dial
            if (uint32_t to = gp_speed_bye(&speed)) set_baud(to);
        }
        break;
    case GP_SPEED: {
        if (p.len < GP_SPEED_SIZE) { dev.errors_since_ack++; break; }
        uint32_t baud = gp_rd32(b);
        uint8_t reply[GP_SPEED_REPLY_SIZE];
        gp_wr32(reply, baud);
        if (from_net) {
            reply[4] = GP_SPEED_UNSUPPORTED;
            link_send(GP_SPEED_REPLY, reply, sizeof reply);
            break;
        }
        reply[4] = gp_speed_request(&speed, baud);
        link_send(GP_SPEED_REPLY, reply, sizeof reply);
        // The reply goes out at the old rate; then switch (set_baud flushes).
        uint32_t to = gp_speed_take_switch(&speed, millis());
        if (to) set_baud(to);
        break;
    }
    case GP_NET_JOIN:
        if (from_net) {
            link_log(1, "network settings can only be changed over USB");
        } else if (net_join(b, p.len)) {
            link_log(0, "network saved; joining %s", net_machine().cfg.ssid);
            send_net_status();
        } else {
            link_log(2, "NET_JOIN rejected: malformed");
        }
        break;
    case GP_NET_FORGET:
        // Not from inside the Wi-Fi receive path: link_poll does it.
        forget_pending = true;
        break;
    case GP_NET_QUERY:
        send_net_status();
        break;
    default:
        break;  // unknown types are ignored
    }
}

// Protocol bytes from the Wi-Fi link (called from inside net_poll).
static void net_bytes(const uint8_t *data, size_t len) {
    for (size_t i = 0; i < len; i++) {
        gp_packet_t p;
        gp_result_t r = gp_framer_push(&net_framer, data[i], &p);
        if (r == GP_PACKET) {
            dev.packets++;
            handle(p, true);
        } else if (r == GP_ERROR) {
            dev.errors++;
            dev.errors_since_ack++;
        }
    }
}

void link_net_begin() { net_begin(net_bytes); }

// Wi-Fi first, then serial: a host that starts talking over USB closes the
// wireless link before anything is answered (net_set_usb_active).
static void poll_net() {
    bool was_online = net_online();
    net_set_usb_active(usb_heard && millis() - usb_heard_ms < kUsbActiveMs);
    net_poll();
    if (forget_pending) {
        forget_pending = false;
        // Told before the radio goes, so a host on Wi-Fi hears it too: the
        // all-zero report is "off, not set up".
        link_log(0, "network forgotten; Wi-Fi off");
        uint8_t off[GN_STATUS_MAX - GN_SSID_MAX] = {};
        link_send(GP_NET_STATUS, off, sizeof off);
        net_forget();
    }
    if (was_online && !net_online()) gp_framer_init(&net_framer);  // a half packet from the old link
    if (net_take_changed()) {
        send_net_status();
        ui_net_changed();
    }
}

void link_net_forget() { forget_pending = true; }

void link_poll() {
    poll_net();
    // A faster line that stopped carrying valid packets falls back.
    if (uint32_t to = gp_speed_poll(&speed, millis())) set_baud(to);
    // Bounded so touches and buttons still get a turn under a full frame.
    uint8_t chunk[256];
    size_t budget = 16384;
    bool got_bytes = false, got_packet = false;
    while (budget > 0) {
        int avail = Serial.available();
        if (avail <= 0) break;
        size_t n = Serial.read(chunk, (size_t)avail < sizeof chunk ? (size_t)avail : sizeof chunk);
        if (n == 0) break;
        budget = n > budget ? 0 : budget - n;
        got_bytes = true;
        for (size_t i = 0; i < n; i++) {
            gp_packet_t p;
            gp_result_t r = gp_framer_push(&framer, chunk[i], &p);
            if (r == GP_PACKET) {
                dev.packets++;
                got_packet = true;
                if (hunted) {
                    // The host is at this rate; say so once it can read it.
                    // A host that never heard this board's boot INFO (sent
                    // at another rate) is told now, unless it is asking.
                    hunted = false;
                    settled_pending = true;
                    announce_boot = !heard_since_boot && p.type != GP_HELLO;
                }
                heard_since_boot = true;
                if (p.type != GP_BYE) {
                    usb_heard = true;
                    usb_heard_ms = millis();
                    net_set_usb_active(true);  // before any answer goes out
                }
                handle(p, false);
            } else if (r == GP_ERROR) {
                dev.errors++;
                dev.errors_since_ack++;
            }
        }
    }
    if (got_bytes) serial_rx_ms = millis();
    if (got_packet) serial_packet_ms = millis();
    if (settled_pending) {
        settled_pending = false;
        if (announce_boot) link_send_info(GP_INFO_BOOT);
        announce_boot = false;
        link_log(0, "serial line settled at %u baud", (unsigned)speed.base);
    }
    // Bytes that never make a packet: the host is sending at another rate.
    // Follow it through the base rates (glance_proto.h, "Base rate").
    if (got_bytes && !got_packet) {
        if (uint32_t to = gp_speed_undecoded(&speed, millis())) {
            set_baud(to);
            hunted = true;
        }
    }
}
