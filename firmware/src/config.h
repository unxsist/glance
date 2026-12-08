// Board facts for the ESP32-2432S024 (R, C and N variants). Collected from
// the Sunton/CYD community configs and NOT verified on hardware: anything
// that differed between sources is a runtime setting (see settings.h and the
// CONFIG message in docs/protocol.md).
#pragma once

#include <stdint.h>

#ifndef GLANCE_FW_MAJOR
#define GLANCE_FW_MAJOR 0
#define GLANCE_FW_MINOR 4
#define GLANCE_FW_PATCH 0
#endif

#define GLANCE_STR2(x) #x
#define GLANCE_STR(x) GLANCE_STR2(x)
#define GLANCE_FW_STRING GLANCE_STR(GLANCE_FW_MAJOR) "." GLANCE_STR(GLANCE_FW_MINOR) "." GLANCE_STR(GLANCE_FW_PATCH)

namespace pins {
// Display on HSPI. No reset line (tied to EN).
constexpr int lcd_mosi = 13, lcd_miso = 12, lcd_sclk = 14, lcd_cs = 15, lcd_dc = 2, lcd_bl = 27;
// Resistive XPT2046 shares the display bus.
constexpr int xpt_cs = 33, xpt_irq = 36;
// Capacitive CST820 (CST816S registers) on I2C. SDA is the same pin as XPT_CS.
constexpr int cst_sda = 33, cst_scl = 32, cst_rst = 25, cst_int = 21;
constexpr uint8_t cst_addr = 0x15;
// RGB LED, common anode (low = on). G and B differ between sources: setting.
constexpr int led_r = 4, led_g_default = 16, led_b_default = 17;
constexpr int light_sensor = 34;
constexpr int boot_button = 0;
}  // namespace pins

namespace timing {
constexpr uint32_t idle_timeout_ms = 5000;
constexpr uint32_t light_period_ms = 2000;
constexpr uint32_t touch_period_ms = 10;
constexpr uint32_t touch_move_min_ms = 20;
constexpr uint32_t long_press_ms = 1500;
constexpr uint32_t driver_window_ms = 2500;
}  // namespace timing

// Neon HUD palette for the firmware's own screens (RGB888).
namespace colors {
constexpr uint32_t background = 0x05080C;
constexpr uint32_t panel = 0x0B141C;
constexpr uint32_t edge = 0x163040;
constexpr uint32_t accent = 0x00F0FF;
constexpr uint32_t accent2 = 0xFF2BD6;
constexpr uint32_t text = 0xD8F6FF;
constexpr uint32_t dim = 0x5A7A8A;
constexpr uint32_t warn = 0xFFB020;
constexpr uint32_t danger = 0xFF3355;
constexpr uint32_t ok = 0x3DFF8A;
}  // namespace colors

enum class PanelKind : uint8_t { unknown = 0, ili9341 = 1, st7789 = 2 };
enum class TouchKind : uint8_t { none = 0, xpt2046 = 1, cst820 = 2 };

const char *panel_name(PanelKind k);
const char *touch_name(TouchKind k);
