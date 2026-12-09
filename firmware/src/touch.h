// Touch: detection (CST820 on I2C, else XPT2046 on the display bus, else
// none; on the 2.8" only the XPT2046, on its own bus), reading, calibration
// and the down/move/up state machine.
#pragma once

#include <stdint.h>

#include "config.h"
#include "settings.h"

extern TouchKind touch_kind;

// Probe the capacitive controller right after reset, before anything else
// touches GPIO 33 (it is SDA here and XPT2046 CS on the resistive variant).
bool touch_probe_cst820();
// Probe a resistive controller (on the display bus on the 2.4"). Call after
// display_detect and before display_begin.
bool touch_probe_xpt2046();
// Starts polling the given controller.
void touch_begin(TouchKind kind);

struct TouchReport {
    uint8_t phase;  // 0 down, 1 move, 2 up
    int16_t x, y;   // logical, as the user sees the screen
    uint16_t raw_x, raw_y;
};

// Call every loop. Returns true and fills *out when a report is due.
bool touch_poll(TouchReport *out);

// The mapping in use (stored host/on-device calibration, or the default).
Calibration touch_calibration();
Calibration touch_default_calibration();
// Raw reading to logical point with the current calibration and rotation.
void touch_map(uint16_t raw_x, uint16_t raw_y, int16_t *x, int16_t *y);

// Least-squares fit of raw -> unflipped logical from n >= 3 point pairs.
bool touch_fit(const int32_t *raw_x, const int32_t *raw_y, const int32_t *sx, const int32_t *sy, int n, Calibration *out);
