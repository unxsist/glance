// The panel: driver detection, LovyanGFX setup, rotation and backlight.
#pragma once

#define LGFX_USE_V1
#include <LovyanGFX.hpp>

#include "config.h"

// The SPI controller the XPT2046 hangs on: the display's own on the 2.4",
// a second one on the 2.8", where the touch controller has its own pins.
#if defined(GLANCE_BOARD_2432S028)
#define GLANCE_XPT_HOST VSPI_HOST
#else
#define GLANCE_XPT_HOST HSPI_HOST
#endif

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
// XPT2046 (on the same bus on the 2.4", on its own on the 2.8"). Applies
// rotation from settings.
void display_begin(bool with_xpt2046);

// Landscape, turned 180 degrees when flipped. Puts the scroll offset back
// to 0 first: frame memory is addressed the other way round afterwards.
void display_set_flipped(bool flipped);

// Hardware scrolling (SCROLL, docs/protocol.md section 5.1): display column
// x shows frame memory column (x + offset) mod 320. Drawing goes on
// addressing frame memory. 0 is the normal picture; everything the firmware
// draws by itself needs 0.
void display_set_scroll(uint16_t offset);
uint16_t display_scroll();

// The SPI write clock, at once (CONFIG key 6). The ESP32 divides 80 MHz by
// whole numbers: 80, 40, 26.7, 20, ...; anything between is rounded down.
void display_set_spi_mhz(uint8_t mhz);

// 0..255. The firmware's own dimming (idle) is applied on top.
void display_set_backlight(uint8_t level);
