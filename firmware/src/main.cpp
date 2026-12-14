// Glance firmware: a thin client. The Mac renders every screen and streams
// it over USB serial (docs/protocol.md) or Wi-Fi (docs/wireless.md); this firmware draws what arrives,
// reports touches and buttons, and shows its own clock when no host talks.
//
// Blind bring-up aids, in boot order:
//   - plain-text boot log on serial (921600 baud) before the packet link;
//   - splash with firmware version, detected display and touch, R/G/B bars;
//   - click BOOT while the splash says so (first 2.5 s) to cycle the display
//     driver (auto, ILI9341, ST7789; on the 2.8" then the same three with the
//     colours inverted), saved in flash. Holding BOOT *through* power-up
//     does not work: the ESP32 then enters its flashing mode. Nothing may be
//     talking to the serial port meanwhile (bootpress.h says why);
//   - idle pages (short BOOT press): clock or "waiting for Glance" with
//     diagnostics, network (Wi-Fi state, forget), diagnostics, touch test,
//     touch calibration;
//   - long BOOT press (1.5 s) at any time turns the picture 180 degrees,
//     except on the network page, where it forgets the network; not while
//     a program other than Glance is sending to the port.
#include <Arduino.h>

#include "bootpress.h"
#include "config.h"
#include "device.h"
#include "display.h"
#include "glance_proto.h"
#include "link.h"
#include "settings.h"
#include "touch.h"
#include "ui.h"

DeviceState dev;
extern uint16_t light_level;

// ---- LED (common anode) ------------------------------------------------------

static int led_pins[3];

static void led_begin() {
    led_pins[0] = pins::led_r;
    led_pins[1] = settings.led_pins ? pins::led_b_default : pins::led_g_default;
    led_pins[2] = settings.led_pins ? pins::led_g_default : pins::led_b_default;
    for (int i = 0; i < 3; i++) {
        ledcSetup(i, 5000, 8);
        ledcAttachPin(led_pins[i], i);
        ledcWrite(i, 255);  // off
    }
}

void app_set_led(uint8_t r, uint8_t g, uint8_t b) {
    dev.led[0] = r;
    dev.led[1] = g;
    dev.led[2] = b;
    ledcWrite(0, 255 - r);
    ledcWrite(1, 255 - g);
    ledcWrite(2, 255 - b);
}

// ---- State changes ------------------------------------------------------------

void app_apply_backlight() {
    uint8_t level = dev.host_backlight;
    if (dev.idle) level = level / 4 < 12 ? 12 : level / 4;
    display_set_backlight(level);
}

void app_enter_idle() {
    dev.idle = true;
    display_set_scroll(0);  // the firmware's own screens are not scrolled
    app_apply_backlight();
    ui_idle_enter();
}

void app_leave_idle() {
    dev.idle = false;
    display_set_scroll(0);
    lcd.fillScreen(TFT_BLACK);
    app_apply_backlight();
    link_send_info(GP_INFO_IDLE);  // the host must repaint everything
}

void app_set_flipped(bool flipped) {
    if (flipped == settings.flipped) return;
    settings.flipped = flipped;
    settings_save();
    display_set_flipped(flipped);
    if (dev.idle) {
        ui_idle_enter();
    } else {
        // GRAM is now addressed the other way round: ask for a full frame.
        lcd.fillScreen(TFT_BLACK);
        link_send_info(GP_INFO_IDLE);
    }
}

bool app_local_time(uint32_t *local) {
    if (!dev.time_synced) return false;
    *local = (uint32_t)((int64_t)dev.sync_unix + dev.sync_tz * 60 + (millis() - dev.sync_millis) / 1000);
    return true;
}

// ---- BOOT button ----------------------------------------------------------------

static bool button_down() { return digitalRead(pins::boot_button) == LOW; }

static void send_button(uint8_t event) {
    uint8_t p[2] = {0, event};
    link_send(GP_BUTTON, p, sizeof p);
}

static void poll_button() {
    static bool stable = false, last_raw = false, long_fired = false, foreign = false;
    static uint32_t changed_at = 0, pressed_at = 0;
    uint32_t now = millis();
    bool raw = button_down();
    if (raw != last_raw) {
        last_raw = raw;
        changed_at = now;
    }
    if (raw != stable && now - changed_at >= 30) {
        stable = raw;
        if (stable) {
            pressed_at = now;
            long_fired = false;
            foreign = link_foreign_bytes();
            send_button(0);
        } else {
            send_button(1);
            if (!long_fired) {
                send_button(2);
                if (dev.idle) ui_idle_next_page();
            }
        }
    }
    if (stable && !long_fired) foreign = foreign || link_foreign_bytes();
    if (stable && !long_fired && now - pressed_at >= timing::long_press_ms) {
        long_fired = true;
        send_button(3);
        // A program probing the port holds BOOT down through DTR as long as
        // it keeps the port open (bootpress.h), long enough to turn the
        // picture or forget the network. One that sends bytes Glance cannot
        // read is not a person at the board.
        if (foreign) {
            link_log(1, "BOOT long press ignored: something other than Glance is sending to the serial port");
        } else if (!(dev.idle && ui_idle_long_press())) {
            app_set_flipped(!settings.flipped);
            link_log(0, "rotation %s by BOOT long press", settings.flipped ? "flipped" : "normal");
        }
    }
}

// ---- Boot ---------------------------------------------------------------------

// Steps the display driver (and on the 2.8" the colours), saves it and
// restarts with it. The LED shows the choice in case the panel shows nothing
// usable: white auto, red ILI9341, green ST7789.
[[noreturn]] static void step_display_driver() {
#if GLANCE_BOARD_ID == 1
    // The 2.8" goes on through the same three with the colours inverted
    // (yellow, magenta, cyan): rzeldent's Rv2 board definition drives its
    // ILI9341 that way, and a negative picture is the first thing a batch
    // like that would show.
    const uint8_t step = (uint8_t)((settings.panel_driver + (settings.invert == 1 ? 3 : 0) + 1) % 6);
    settings.panel_driver = step % 3;
    settings.invert = step >= 3 ? 1 : -1;
    settings_save();
    static const char *names[3] = {"AUTO", "ILI9341", "ST7789"};
    static const uint32_t rgb[6] = {0xFFFFFF, 0xFF0000, 0x00FF00, 0xFFFF00, 0xFF00FF, 0x00FFFF};
    uint32_t c = rgb[step];
    app_set_led(c >> 16, (c >> 8) & 0xFF, c & 0xFF);
    link_log(0, "display driver set to %s, colours %s, by BOOT; restarting", names[step % 3],
             step >= 3 ? "inverted" : "normal");
    ui_display_choice(names[step % 3], step >= 3 ? "COLOURS INVERTED" : "COLOURS NORMAL", colors::accent);
#else
    settings.panel_driver = (settings.panel_driver + 1) % 3;
    settings_save();
    static const char *names[3] = {"AUTO", "ILI9341", "ST7789"};
    static const uint32_t rgb[3] = {0xFFFFFF, 0xFF0000, 0x00FF00};
    uint32_t c = rgb[settings.panel_driver];
    app_set_led(c >> 16, (c >> 8) & 0xFF, c & 0xFF);
    link_log(0, "display driver set to %s by BOOT; restarting", names[settings.panel_driver]);
    ui_driver_choice(names[settings.panel_driver], colors::accent);
#endif
    delay(1500);
    Serial.flush();
    ESP.restart();
    for (;;) {
    }
}

// The splash, and a click of BOOT meanwhile steps the display driver. The
// LED is blue while a click counts. A program talking to the serial port can
// press BOOT through DTR, so once anything arrives on the port the LED goes
// out and BOOT is ignored until the splash is over (bootpress.h).
static void driver_window() {
#if GLANCE_BOARD_ID == 1
    ui_splash("PRESS BOOT NOW: DISPLAY DRIVER / COLOURS");
#else
    ui_splash("PRESS BOOT NOW TO CHANGE THE DISPLAY DRIVER");
#endif
    app_set_led(0, 0, 80);
    bootpress_t press;
    bootpress_open(&press, millis(), timing::driver_window_ms, button_down());
    for (;;) {
        // Nothing reads the port before link_begin, so whatever arrived
        // since link_open is still waiting there.
        bootpress_event_t e = bootpress_poll(&press, millis(), button_down(), Serial.available() > 0);
        if (e == BOOTPRESS_CLOSE) break;
        if (e == BOOTPRESS_STEP) step_display_driver();
        if (e == BOOTPRESS_BUSY) {
            app_set_led(0, 0, 0);
            link_log(0, "serial port in use: BOOT does not change the display driver now");
            ui_splash("SERIAL PORT IN USE: BOOT IGNORED");
        }
        delay(10);
    }
    app_set_led(0, 0, 0);
}

void setup() {
    pinMode(pins::boot_button, INPUT_PULLUP);
    link_open();
    delay(20);
    link_log(0, "Glance firmware %s" GLANCE_BOARD_TAG ", protocol %d", GLANCE_FW_STRING, GP_PROTOCOL_VERSION);
    link_log(0, "reset reason %d, heap %lu", (int)esp_reset_reason(), (unsigned long)ESP.getFreeHeap());

    settings_load();
    link_log(0, "settings: panel %u touch %u invert %d bgr %d led %u spi %u MHz idle %u s flipped %d cal %d scroll %u",
             settings.panel_driver, settings.touch, settings.invert, settings.bgr, settings.led_pins, settings.spi_mhz,
             settings.idle_seconds, settings.flipped, settings.has_calibration, settings.scroll_reverse);
    led_begin();

    // Touch first: the capacitive controller only answers right after reset.
    TouchKind touch = TouchKind::none;
    bool want_cst = settings.touch == 0 || settings.touch == 3;
    bool want_xpt = settings.touch == 0 || settings.touch == 2;
    if (want_cst && touch_probe_cst820()) touch = TouchKind::cst820;
    else if (settings.touch == 3) link_log(1, "CST820 forced by setting but not answering");

    PanelKind detected = display_detect();
    link_log(0, "display: RDDID %06lX RDDST %06lX ID4 %08lX -> %s", (unsigned long)(display_info.id04 & 0xFFFFFF),
             (unsigned long)(display_info.id09 & 0xFFFFFF), (unsigned long)display_info.idd3, panel_name(detected));

    if (touch == TouchKind::none && want_xpt) {
        bool found = touch_probe_xpt2046();
        extern uint16_t xpt_temp0, xpt_temp1;
        link_log(0, "XPT2046 probe: temp0 %u temp1 %u -> %s", xpt_temp0, xpt_temp1, found ? "found" : "absent");
        if (found || settings.touch == 2) touch = TouchKind::xpt2046;
    }
    display_begin(touch == TouchKind::xpt2046);
    touch_begin(touch);
    display_set_backlight(255);
    link_log(0, "display %s%s, touch %s", panel_name(display_info.kind), display_info.forced ? " (set)" : "", touch_name(touch));

    driver_window();

    link_begin();
    link_net_begin();
    dev.idle = true;
    dev.last_valid_ms = millis();
    app_enter_idle();
}

void loop() {
    link_poll();

    TouchReport r;
    if (touch_poll(&r)) {
        uint8_t p[9];
        p[0] = r.phase;
        gp_wr16(p + 1, (uint16_t)r.x);
        gp_wr16(p + 3, (uint16_t)r.y);
        gp_wr16(p + 5, r.raw_x);
        gp_wr16(p + 7, r.raw_y);
        link_send(GP_TOUCH, p, sizeof p);
        if (dev.idle) ui_idle_touch(r);
    }

    poll_button();

    static uint32_t last_light = 0;
    uint32_t now = millis();
    if (now - last_light >= timing::light_period_ms) {
        last_light = now;
        light_level = (uint16_t)analogRead(pins::light_sensor);
        uint8_t p[2];
        gp_wr16(p, light_level);
        link_send(GP_LIGHT, p, sizeof p);
    }

    if (!dev.idle && now - dev.last_valid_ms >= (uint32_t)settings.idle_seconds * 1000u) {
        link_log(0, "no host for %u s: idle", settings.idle_seconds);
        app_enter_idle();
    }
    if (dev.idle) ui_idle_tick();
}
