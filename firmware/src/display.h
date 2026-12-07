// The panel: driver detection, LovyanGFX setup, rotation and backlight.
#pragma once

#define LGFX_USE_V1
#include <LovyanGFX.hpp>

#include "config.h"

class GlanceDisplay : public lgfx::LGFX_Device {
public:
    lgfx::Bus_SPI bus;
    lgfx::Panel_ILI9341 ili9341;
    lgfx::Panel_ST7789 st7789;
    lgfx::Light_PWM light;
    lgfx::Touch_XPT2046 xpt;
};

extern GlanceDisplay lcd;

struct DisplayInfo {
    PanelKind kind = PanelKind::unknown;   // what is driving the panel now
    PanelKind detected = PanelKind::unknown;
    uint32_t id04 = 0;    // RDDID, bytes as read (ID1 in the low byte)
    uint32_t id09 = 0;    // RDDST
    uint32_t idd3 = 0;    // ILI9341 ID4, for the log only
    bool forced = false;  // driver chosen by setting, not detection
};

extern DisplayInfo display_info;

// Reads the controller ID registers over the shared SPI bus. Safe to call
// before the panel is initialised.
PanelKind display_detect();

// Brings the panel up with the given driver (or the detected one), optional
// XPT2046 on the same bus. Applies rotation from settings.
void display_begin(bool with_xpt2046);

// Landscape, turned 180 degrees when flipped.
void display_set_flipped(bool flipped);

// 0..255. The firmware's own dimming (idle) is applied on top.
void display_set_backlight(uint8_t level);
