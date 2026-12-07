// The firmware's own screens: boot splash, idle clock / "waiting for
// Glance", diagnostics, touch test and on-device touch calibration. Short
// presses of BOOT step through the idle pages.
#pragma once

#include "touch.h"

void ui_splash(const char *hint);
void ui_driver_choice(const char *name, uint32_t color);

void ui_idle_enter();       // draw the current idle page from scratch
void ui_idle_tick();        // call every loop while idle
void ui_idle_next_page();   // BOOT short press
void ui_idle_touch(const TouchReport &r);
