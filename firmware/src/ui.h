// The firmware's own screens: boot splash, idle clock / "waiting for
// Glance" (with the Wi-Fi state once set up), network, diagnostics, touch test and on-device touch calibration. Short
// presses of BOOT step through the idle pages.
#pragma once

#include "touch.h"

void ui_splash(const char *hint);
void ui_driver_choice(const char *name, uint32_t color);
#if GLANCE_BOARD_ID == 1
// The 2.8"'s BOOT step: the driver and whether the colours are inverted.
void ui_display_choice(const char *driver, const char *colours, uint32_t color);
#endif

void ui_idle_enter();       // draw the current idle page from scratch
void ui_idle_tick();        // call every loop while idle
void ui_idle_next_page();   // BOOT short press
void ui_idle_touch(const TouchReport &r);
// BOOT long press while idle: true when the page used it (the network page
// forgets the network), false to rotate as usual.
bool ui_idle_long_press();
// Wi-Fi state changed: redraw what shows it.
void ui_net_changed();
