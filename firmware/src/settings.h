// Persistent settings in NVS. Written by the host (CONFIG, ROTATE,
// TOUCH_CAL), by the BOOT button (display driver, rotation) and by the
// on-device touch calibration.
#pragma once

#include <stdint.h>

struct Calibration {
    int32_t ax, bx, cx, ay, by, cy;  // 16.16 fixed point, raw -> unflipped logical
};

struct Settings {
    uint8_t panel_driver = 0;  // 0 auto, 1 ILI9341, 2 ST7789
    uint8_t touch = 0;         // 0 auto, 1 none, 2 XPT2046, 3 CST820
    int8_t invert = -1;        // -1 default for the panel, 0 off, 1 on
    int8_t bgr = -1;           // -1 default (BGR), 0 RGB, 1 BGR
    uint8_t led_pins = 0;      // 0 R4 G16 B17, 1 R4 G17 B16
    uint8_t spi_mhz = 40;
    uint16_t idle_seconds = 5;
    // Hardware scrolling the other way round: bit 0 in the normal rotation,
    // bit 1 when flipped (display.cpp, "Hardware scrolling").
    uint8_t scroll_reverse = 0;
    bool flipped = false;
    bool has_calibration = false;
    Calibration calibration = {};
};

extern Settings settings;

void settings_load();
void settings_save();
// Applies a CONFIG key/value (docs/protocol.md section 7). -1 restores the
// default. Returns false for unknown keys or out-of-range values.
bool settings_apply_config(uint8_t key, int32_t value);
