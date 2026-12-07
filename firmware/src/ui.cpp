#include "ui.h"

#include <Arduino.h>
#include <esp_mac.h>

#include "config.h"
#include "device.h"
#include "display.h"
#include "link.h"
#include "settings.h"

extern uint8_t cst_chip_id;
extern uint16_t xpt_temp0, xpt_temp1;
uint16_t light_level = 0;

enum Page { PAGE_CLOCK, PAGE_DIAG, PAGE_TOUCH, PAGE_CAL, PAGE_COUNT };
static Page page = PAGE_CLOCK;
static uint32_t last_draw_second = 0xFFFFFFFF;
static uint32_t last_draw_ms = 0;
static bool page_synced = false;  // which clock variant is on screen
static LGFX_Sprite sprite(&lcd);

static uint16_t c565(uint32_t rgb) { return lcd.color565(rgb >> 16, (rgb >> 8) & 0xFF, rgb & 0xFF); }

// ---- Shared chrome ------------------------------------------------------------

static void background() {
    lcd.fillScreen(c565(colors::background));
    // Faint scanlines.
    uint16_t line = c565(0x08111A);
    for (int y = 1; y < 240; y += 3) lcd.drawFastHLine(0, y, 320, line);
}

static void brackets(int x, int y, int w, int h, uint32_t color, int len = 12) {
    uint16_t c = c565(color);
    lcd.drawFastHLine(x, y, len, c);
    lcd.drawFastVLine(x, y, len, c);
    lcd.drawFastHLine(x + w - len, y, len, c);
    lcd.drawFastVLine(x + w - 1, y, len, c);
    lcd.drawFastHLine(x, y + h - 1, len, c);
    lcd.drawFastVLine(x, y + h - len, len, c);
    lcd.drawFastHLine(x + w - len, y + h - 1, len, c);
    lcd.drawFastVLine(x + w - 1, y + h - len, len, c);
}

static void header(const char *title, const char *right) {
    lcd.setFont(&fonts::Font2);
    lcd.setTextDatum(top_left);
    lcd.setTextColor(c565(colors::accent), c565(colors::background));
    lcd.drawString(title, 8, 6);
    if (right) {
        lcd.setTextDatum(top_right);
        lcd.setTextColor(c565(colors::dim), c565(colors::background));
        lcd.drawString(right, 312, 6);
    }
    lcd.drawFastHLine(8, 24, 304, c565(colors::edge));
    lcd.fillRect(8, 23, 40, 2, c565(colors::accent));
}

static void footer(const char *text) {
    lcd.setFont(&fonts::Font0);
    lcd.setTextDatum(bottom_center);
    lcd.setTextColor(c565(colors::dim), c565(colors::background));
    lcd.drawString(text, 160, 236);
}

static void kv(int x, int y, const char *key, const char *value, uint32_t color = colors::text) {
    lcd.setFont(&fonts::Font0);
    lcd.setTextDatum(top_left);
    lcd.setTextColor(c565(colors::dim), c565(colors::background));
    lcd.drawString(key, x, y);
    lcd.setFont(&fonts::Font2);
    lcd.setTextColor(c565(color), c565(colors::background));
    lcd.drawString(value, x + 64, y - 4);
}

static void uid_string(char *out, size_t n) {
    uint8_t mac[6];
    esp_efuse_mac_get_default(mac);
    snprintf(out, n, "%02X:%02X:%02X:%02X:%02X:%02X", mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);
}

// ---- Boot ---------------------------------------------------------------------

void ui_splash(const char *hint) {
    background();
    brackets(6, 6, 308, 228, colors::accent, 18);
    lcd.setTextDatum(middle_center);
    lcd.setFont(&fonts::Orbitron_Light_32);
    lcd.setTextColor(c565(colors::accent));
    lcd.drawString("GLANCE", 160, 62);
    lcd.setFont(&fonts::Font2);
    lcd.setTextColor(c565(colors::dim));
    lcd.drawString("firmware " GLANCE_FW_STRING, 160, 96);

    char line[64];
    snprintf(line, sizeof line, "DISPLAY  %s%s  id %06lX", panel_name(display_info.kind), display_info.forced ? " (set)" : "",
             (unsigned long)(display_info.id04 & 0xFFFFFF));
    lcd.setTextColor(c565(colors::text));
    lcd.drawString(line, 160, 128);
    snprintf(line, sizeof line, "TOUCH  %s", touch_name(touch_kind));
    lcd.drawString(line, 160, 148);
    // Colour check: these must read red, green, blue.
    const uint32_t bars[3] = {0xFF0000, 0x00FF00, 0x0000FF};
    const char *names[3] = {"R", "G", "B"};
    for (int i = 0; i < 3; i++) {
        lcd.fillRect(112 + i * 34, 166, 28, 14, c565(bars[i]));
        lcd.setFont(&fonts::Font0);
        lcd.setTextColor(c565(colors::background));
        lcd.drawString(names[i], 126 + i * 34, 173);
    }
    lcd.setFont(&fonts::Font0);
    lcd.setTextColor(c565(colors::warn));
    lcd.drawString(hint, 160, 206);
}

void ui_driver_choice(const char *name, uint32_t color) {
    lcd.fillScreen(c565(colors::background));
    lcd.setTextDatum(middle_center);
    lcd.setFont(&fonts::Font2);
    lcd.setTextColor(c565(colors::dim));
    lcd.drawString("DISPLAY DRIVER", 160, 80);
    lcd.setFont(&fonts::Orbitron_Light_32);
    lcd.setTextColor(c565(color));
    lcd.drawString(name, 160, 120);
    lcd.setFont(&fonts::Font2);
    lcd.setTextColor(c565(colors::dim));
    lcd.drawString("saved, restarting", 160, 160);
}

// ---- Clock --------------------------------------------------------------------

static const char *kDays[7] = {"THU", "FRI", "SAT", "SUN", "MON", "TUE", "WED"};  // 1970-01-01 was a Thursday
static const char *kMonths[12] = {"JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"};

static void civil_from_days(int32_t z, int *y, unsigned *m, unsigned *d) {
    // Howard Hinnant's algorithm.
    z += 719468;
    int32_t era = (z >= 0 ? z : z - 146096) / 146097;
    unsigned doe = (unsigned)(z - era * 146097);
    unsigned yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    int32_t yy = (int32_t)yoe + era * 400;
    unsigned doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    unsigned mp = (5 * doy + 2) / 153;
    *d = doy - (153 * mp + 2) / 5 + 1;
    *m = mp < 10 ? mp + 3 : mp - 9;
    *y = yy + (*m <= 2);
}

static void draw_clock_static() {
    background();
    brackets(4, 4, 312, 232, colors::accent, 16);
    lcd.setFont(&fonts::Font0);
    lcd.setTextDatum(top_left);
    lcd.setTextColor(c565(colors::dim), c565(colors::background));
    lcd.drawString("GLANCE // STANDBY", 14, 12);
    lcd.setTextDatum(top_right);
    lcd.drawString("LINK IDLE", 306, 12);
    lcd.drawFastHLine(40, 178, 240, c565(colors::edge));
    footer("BOOT: PAGES   HOLD BOOT: ROTATE");
}

static void draw_clock_dynamic(uint32_t local) {
    uint32_t secs = local % 86400;
    char hm[6];
    snprintf(hm, sizeof hm, "%02lu:%02lu", (unsigned long)(secs / 3600), (unsigned long)(secs / 60 % 60));

    // Digits with a soft glow, drawn off-screen so they do not flicker.
    const int sw = 300, sh = 104;
    bool have_sprite = sprite.getBuffer() != nullptr || sprite.createSprite(sw, sh) != nullptr;
    LovyanGFX *g = have_sprite ? (LovyanGFX *)&sprite : (LovyanGFX *)&lcd;
    int ox = have_sprite ? 0 : 10, oy = have_sprite ? 0 : 50;
    g->fillRect(ox, oy, sw, sh, c565(colors::background));
    g->setFont(&fonts::Font7);
    g->setTextSize(2);
    g->setTextDatum(middle_center);
    g->setTextColor(c565(0x003C48));
    for (int dx = -2; dx <= 2; dx += 2)
        for (int dy = -2; dy <= 2; dy += 2)
            if (dx || dy) g->drawString(hm, ox + sw / 2 + dx, oy + sh / 2 + dy);
    g->setTextColor(c565(colors::accent));
    g->drawString(hm, ox + sw / 2, oy + sh / 2);
    g->setTextSize(1);
    if (have_sprite) sprite.pushSprite(10, 50);

    // Seconds sweep.
    int filled = (int)(secs % 60) * 240 / 59;
    lcd.fillRect(40, 166, filled, 3, c565(colors::accent));
    lcd.fillRect(40 + filled, 166, 240 - filled, 3, c565(colors::panel));
    if (filled > 0) lcd.fillRect(40 + filled - 3, 165, 3, 5, c565(colors::accent2));

    int y;
    unsigned m, d;
    civil_from_days((int32_t)(local / 86400), &y, &m, &d);
    char date[24];
    snprintf(date, sizeof date, "%s  %02u %s %d", kDays[(local / 86400) % 7], d, kMonths[m - 1], y);
    lcd.setFont(&fonts::Orbitron_Light_24);
    lcd.setTextDatum(middle_center);
    lcd.setTextColor(c565(colors::text), c565(colors::background));
    lcd.fillRect(20, 186, 280, 30, c565(colors::background));
    lcd.drawString(date, 160, 200);
}

static void draw_waiting(bool full) {
    if (full) {
        background();
        brackets(4, 4, 312, 232, colors::warn, 16);
        lcd.setTextDatum(middle_center);
        lcd.setFont(&fonts::Orbitron_Light_24);
        lcd.setTextColor(c565(colors::accent));
        lcd.drawString("WAITING FOR GLANCE", 160, 34);
        lcd.setFont(&fonts::Font2);
        lcd.setTextColor(c565(colors::dim));
        lcd.drawString("Connect USB and open Glance on your Mac", 160, 60);
        footer("BOOT: PAGES   HOLD BOOT: ROTATE");
    }
    char buf[48];
    int x = 28, y = 84;
    kv(x, y, "FIRMWARE", GLANCE_FW_STRING);
    snprintf(buf, sizeof buf, "%s  %06lX", panel_name(display_info.kind), (unsigned long)(display_info.id04 & 0xFFFFFF));
    kv(x, y + 20, "DISPLAY", buf);
    kv(x, y + 40, "TOUCH", touch_name(touch_kind), touch_kind == TouchKind::none ? colors::warn : colors::text);
    uid_string(buf, sizeof buf);
    kv(x, y + 60, "BOARD ID", buf);
    uint32_t up = millis() / 1000;
    snprintf(buf, sizeof buf, "%lu:%02lu:%02lu   ", (unsigned long)(up / 3600), (unsigned long)(up / 60 % 60), (unsigned long)(up % 60));
    kv(x, y + 80, "UPTIME", buf);
    snprintf(buf, sizeof buf, "%lu ok  %lu bad   ", (unsigned long)dev.packets, (unsigned long)dev.errors);
    kv(x, y + 100, "LINK", buf, dev.errors ? colors::warn : colors::text);
    // Pulsing dot: the firmware is alive.
    uint16_t pulse = (millis() / 500) % 2 ? c565(colors::accent) : c565(colors::panel);
    lcd.fillCircle(296, 34, 4, pulse);
}

// ---- Diagnostics ---------------------------------------------------------------

static void draw_diag(bool full) {
    if (full) {
        background();
        header("DIAGNOSTICS", "2/4");
        lcd.drawRect(0, 0, 320, 240, c565(0xFF00FF));  // every edge pixel must be visible
        const uint32_t bars[5] = {0xFF0000, 0x00FF00, 0x0000FF, 0xFFFFFF, 0x00F0FF};
        const char *names[5] = {"RED", "GREEN", "BLUE", "WHITE", "CYAN"};
        lcd.setFont(&fonts::Font0);
        lcd.setTextDatum(top_center);
        for (int i = 0; i < 5; i++) {
            lcd.fillRect(12 + i * 60, 32, 56, 22, c565(bars[i]));
            lcd.setTextColor(c565(colors::text), c565(colors::background));
            lcd.drawString(names[i], 40 + i * 60, 58);
        }
        footer("BOOT: NEXT PAGE");
    }
    char buf[48];
    int x = 14, y = 78;
    snprintf(buf, sizeof buf, "%s %s", panel_name(display_info.kind), display_info.forced ? "(set)" : "(auto)");
    kv(x, y, "DRIVER", buf);
    snprintf(buf, sizeof buf, "04:%06lX 09:%06lX", (unsigned long)(display_info.id04 & 0xFFFFFF), (unsigned long)(display_info.id09 & 0xFFFFFF));
    kv(x, y + 18, "PANEL ID", buf);
    snprintf(buf, sizeof buf, "inv %d  bgr %d  spi %u MHz", settings.invert, settings.bgr, settings.spi_mhz);
    kv(x, y + 36, "PANEL CFG", buf);
    if (touch_kind == TouchKind::cst820) snprintf(buf, sizeof buf, "CST820 chip %02X", cst_chip_id);
    else snprintf(buf, sizeof buf, "%s  t0 %u t1 %u", touch_name(touch_kind), xpt_temp0, xpt_temp1);
    kv(x, y + 54, "TOUCH", buf);
    snprintf(buf, sizeof buf, "%s  %s", settings.has_calibration ? "stored" : "default", settings.flipped ? "flipped" : "normal");
    kv(x, y + 72, "CAL / ROT", buf);
    snprintf(buf, sizeof buf, "%u   ", light_level);
    kv(x, y + 90, "LIGHT", buf);
    snprintf(buf, sizeof buf, "%lu B  reset %d   ", (unsigned long)ESP.getFreeHeap(), (int)esp_reset_reason());
    kv(x, y + 108, "HEAP", buf);
    snprintf(buf, sizeof buf, "%lu pk %lu err %lu dr   ", (unsigned long)dev.packets, (unsigned long)dev.errors, (unsigned long)dev.draws);
    kv(x, y + 126, "LINK", buf);
}

// ---- Touch test and calibration --------------------------------------------------

static const int kCalPoints = 5;
static const int16_t kCalX[kCalPoints] = {30, 290, 290, 30, 160};
static const int16_t kCalY[kCalPoints] = {30, 30, 210, 210, 120};
static int cal_index = 0;
static int32_t cal_rx[kCalPoints], cal_ry[kCalPoints];
static int32_t cal_sum_x, cal_sum_y, cal_n;

static void draw_touch(bool full) {
    if (!full) return;
    background();
    header("TOUCH TEST", "3/4");
    uint16_t grid = c565(colors::panel);
    for (int x = 40; x < 320; x += 40) lcd.drawFastVLine(x, 26, 214, grid);
    for (int y = 40; y < 240; y += 40) lcd.drawFastHLine(0, y, 320, grid);
    lcd.drawRect(0, 0, 320, 240, c565(colors::edge));
    if (touch_kind == TouchKind::none) {
        lcd.setFont(&fonts::Font2);
        lcd.setTextDatum(middle_center);
        lcd.setTextColor(c565(colors::warn));
        lcd.drawString("NO TOUCH CONTROLLER FOUND", 160, 120);
    }
    footer("DRAW WITH A FINGER   BOOT: NEXT PAGE");
}

static void draw_cal_target() {
    background();
    header("CALIBRATE TOUCH", "4/4");
    lcd.setFont(&fonts::Font2);
    lcd.setTextDatum(middle_center);
    lcd.setTextColor(c565(colors::text));
    if (touch_kind == TouchKind::none) {
        lcd.setTextColor(c565(colors::warn));
        lcd.drawString("NO TOUCH CONTROLLER FOUND", 160, 120);
        return;
    }
    char buf[64];
    snprintf(buf, sizeof buf, "Tap the centre of the cross (%d/%d)", cal_index + 1, kCalPoints);
    lcd.drawString(buf, 160, 150);
    int x = kCalX[cal_index], y = kCalY[cal_index];
    uint16_t c = c565(colors::accent2);
    lcd.drawFastHLine(x - 12, y, 25, c);
    lcd.drawFastVLine(x, y - 12, 25, c);
    lcd.drawCircle(x, y, 6, c);
    footer("BOOT: SKIP");
}

static void cal_touch(const TouchReport &r) {
    if (r.phase == 0) {
        cal_sum_x = cal_sum_y = cal_n = 0;
    }
    cal_sum_x += r.raw_x;
    cal_sum_y += r.raw_y;
    cal_n++;
    if (r.phase != 2 || cal_n == 0) return;
    cal_rx[cal_index] = cal_sum_x / cal_n;
    cal_ry[cal_index] = cal_sum_y / cal_n;
    cal_index++;
    if (cal_index < kCalPoints) {
        draw_cal_target();
        return;
    }
    // Targets are where the user sees them; calibration maps to unflipped.
    int32_t sx[kCalPoints], sy[kCalPoints];
    for (int i = 0; i < kCalPoints; i++) {
        sx[i] = settings.flipped ? 319 - kCalX[i] : kCalX[i];
        sy[i] = settings.flipped ? 239 - kCalY[i] : kCalY[i];
    }
    Calibration c;
    bool ok = touch_fit(cal_rx, cal_ry, sx, sy, kCalPoints, &c);
    if (ok) {
        settings.calibration = c;
        settings.has_calibration = true;
        settings_save();
        link_log(0, "touch calibrated on device");
    }
    page = PAGE_TOUCH;
    draw_touch(true);
    lcd.setFont(&fonts::Font2);
    lcd.setTextDatum(middle_center);
    lcd.setTextColor(c565(ok ? colors::ok : colors::danger), c565(colors::background));
    lcd.drawString(ok ? "CALIBRATION SAVED" : "CALIBRATION FAILED, TRY AGAIN", 160, 120);
}

// ---- Pages ----------------------------------------------------------------------

static void draw_page(bool full) {
    switch (page) {
    case PAGE_CLOCK: {
        uint32_t local;
        bool synced = app_local_time(&local);
        if (full || synced != page_synced) {
            page_synced = synced;
            if (synced) draw_clock_static(); else draw_waiting(true);
            full = true;
        }
        if (synced) {
            if (full || local != last_draw_second) {
                last_draw_second = local;
                draw_clock_dynamic(local);
            }
        } else if (full || millis() - last_draw_ms >= 500) {
            last_draw_ms = millis();
            draw_waiting(false);
        }
        break;
    }
    case PAGE_DIAG:
        if (full || millis() - last_draw_ms >= 1000) {
            last_draw_ms = millis();
            draw_diag(full);
        }
        break;
    case PAGE_TOUCH:
        draw_touch(full);
        break;
    case PAGE_CAL:
        if (full) {
            cal_index = 0;
            draw_cal_target();
        }
        break;
    default:
        break;
    }
}

void ui_idle_enter() {
    page = PAGE_CLOCK;
    last_draw_second = 0xFFFFFFFF;
    draw_page(true);
}

void ui_idle_tick() { draw_page(false); }

void ui_idle_next_page() {
    page = (Page)((page + 1) % PAGE_COUNT);
    last_draw_second = 0xFFFFFFFF;
    draw_page(true);
}

void ui_idle_touch(const TouchReport &r) {
    if (page == PAGE_CAL) {
        if (touch_kind != TouchKind::none) cal_touch(r);
        return;
    }
    if (page != PAGE_TOUCH) return;
    uint16_t c = c565(r.phase == 0 ? colors::accent2 : colors::accent);
    lcd.fillCircle(r.x, r.y, r.phase == 1 ? 2 : 4, c);
    char buf[48];
    snprintf(buf, sizeof buf, "%3d,%3d  raw %4u,%4u ", r.x, r.y, r.raw_x, r.raw_y);
    lcd.setFont(&fonts::Font0);
    lcd.setTextDatum(top_left);
    lcd.setTextColor(c565(colors::text), c565(colors::background));
    lcd.drawString(buf, 120, 10);
}
