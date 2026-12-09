#include "settings.h"

#include <Preferences.h>

#include "config.h"

Settings settings;

static const char *kNamespace = "glance";

void settings_load() {
    Preferences p;
    if (!p.begin(kNamespace, true)) return;  // first boot: nothing stored yet
    settings.panel_driver = p.getUChar("panel", 0);
    settings.touch = p.getUChar("touch", 0);
    settings.invert = p.getChar("invert", -1);
    settings.bgr = p.getChar("bgr", -1);
    settings.led_pins = p.getUChar("ledpins", 0);
    settings.spi_mhz = p.getUChar("spimhz", 40);
    settings.idle_seconds = p.getUShort("idle", 5);
    settings.scroll_reverse = p.getUChar("scrollrev", 0) & 3;
    settings.flipped = p.getBool("flipped", false);
    settings.has_calibration = p.getBytes("cal", &settings.calibration, sizeof(Calibration)) == sizeof(Calibration);
    p.end();
    if (settings.panel_driver > 2) settings.panel_driver = 0;
    if (settings.touch > GLANCE_TOUCH_SETTING_MAX) settings.touch = 0;
    if (settings.spi_mhz < 10 || settings.spi_mhz > 80) settings.spi_mhz = 40;
    if (settings.idle_seconds < 2 || settings.idle_seconds > 600) settings.idle_seconds = 5;
}

void settings_save() {
    Preferences p;
    if (!p.begin(kNamespace, false)) return;
    p.putUChar("panel", settings.panel_driver);
    p.putUChar("touch", settings.touch);
    p.putChar("invert", settings.invert);
    p.putChar("bgr", settings.bgr);
    p.putUChar("ledpins", settings.led_pins);
    p.putUChar("spimhz", settings.spi_mhz);
    p.putUShort("idle", settings.idle_seconds);
    p.putUChar("scrollrev", settings.scroll_reverse);
    p.putBool("flipped", settings.flipped);
    if (settings.has_calibration) {
        p.putBytes("cal", &settings.calibration, sizeof(Calibration));
    } else {
        p.remove("cal");
    }
    p.end();
}

bool settings_apply_config(uint8_t key, int32_t v) {
    bool reset = v == -1;
    switch (key) {
    case 1:
        if (!reset && (v < 0 || v > 2)) return false;
        settings.panel_driver = reset ? 0 : (uint8_t)v;
        break;
    case 2:
        if (!reset && (v < 0 || v > GLANCE_TOUCH_SETTING_MAX)) return false;
        settings.touch = reset ? 0 : (uint8_t)v;
        break;
    case 3:
        if (!reset && (v < 0 || v > 1)) return false;
        settings.invert = reset ? -1 : (int8_t)v;
        break;
    case 4:
        if (!reset && (v < 0 || v > 1)) return false;
        settings.bgr = reset ? -1 : (int8_t)v;
        break;
    case 5:
        if (!reset && (v < 0 || v > 1)) return false;
        settings.led_pins = reset ? 0 : (uint8_t)v;
        break;
    case 6:
        if (!reset && (v < 10 || v > 80)) return false;
        settings.spi_mhz = reset ? 40 : (uint8_t)v;
        break;
    case 7:
        if (!reset && (v < 2 || v > 600)) return false;
        settings.idle_seconds = reset ? 5 : (uint16_t)v;
        break;
    case 8:
        if (!reset && (v < 0 || v > 3)) return false;
        settings.scroll_reverse = reset ? 0 : (uint8_t)v;
        break;
    default:
        return false;
    }
    settings_save();
    return true;
}
