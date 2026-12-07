// State shared between the link, the idle UI and the main loop.
#pragma once

#include <stdint.h>

struct DeviceState {
    bool idle = true;            // showing the firmware's own screens
    bool boot_flag = true;       // next INFO carries the boot flag
    bool incompatible_host = false;
    uint8_t host_backlight = 255;
    uint8_t led[3] = {0, 0, 0};
    bool time_synced = false;
    uint32_t sync_unix = 0;
    int16_t sync_tz = 0;
    uint32_t sync_millis = 0;
    uint32_t last_valid_ms = 0;
    uint16_t errors_since_ack = 0;
    // Diagnostics, shown on the idle screens.
    uint32_t packets = 0, errors = 0, draws = 0, bad_draws = 0, frames = 0;
    uint32_t host_seen_ms = 0;  // last HELLO
};

extern DeviceState dev;

// Implemented in main.cpp.
void app_enter_idle();
void app_leave_idle();
void app_apply_backlight();
void app_set_led(uint8_t r, uint8_t g, uint8_t b);
void app_set_flipped(bool flipped);

// Local time as seconds since midnight and day count, or false if never synced.
bool app_local_time(uint32_t *unix_local);
