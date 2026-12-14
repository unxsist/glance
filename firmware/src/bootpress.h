// Whether a BOOT press on the splash is a person asking for the next display
// driver (main.cpp, driver_window). Plain C without Arduino, so
// firmware/host/bootpress_test.c can drive it.
//
// BOOT is GPIO0, and the USB bridge pulls GPIO0 low as well: the auto-reset
// transistors do while the host has DTR on and RTS off. So a program that
// opens the port can press BOOT with nobody near the board. On Windows,
// SignalRGB looking for LED strips on every COM port stepped a board with an
// ST7789 panel to the ILI9341 driver that way, and the choice stayed in flash
// (docs/serial.md, "BOOT pressed by a program").
//
// A person fixing a blank screen has nothing talking to the port, while a
// program that opens a port to find out what is on it writes to it. So a
// press steps the driver only when
//   - BOOT was up first, after the window opened (already down is someone
//     holding it to flash the board, or a port held open with DTR on);
//   - it is a click: down at least BOOTPRESS_DEBOUNCE_MS, up again within
//     BOOTPRESS_MAX_MS;
//   - nothing arrived on the serial line since the board started, up to
//     BOOTPRESS_SETTLE_MS after the release.
// Once a byte has arrived, presses are ignored until the window closes. A
// click begun before the window ends is still decided after it.
#pragma once

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define BOOTPRESS_DEBOUNCE_MS 30u
#define BOOTPRESS_MAX_MS 1000u
#define BOOTPRESS_SETTLE_MS 500u

typedef enum {
    BOOTPRESS_WAIT = 0,  // nothing to do yet
    BOOTPRESS_BUSY,      // bytes arrived: presses are ignored from now on (said once)
    BOOTPRESS_STEP,      // a person pressed BOOT: step the driver
    BOOTPRESS_CLOSE,     // the window is over (said on every poll from then on)
} bootpress_event_t;

typedef struct {
    uint32_t opened_ms;
    uint32_t window_ms;
    uint32_t down_ms;
    uint32_t up_ms;
    uint8_t state;
    bool busy;
} bootpress_t;

// Opens the window. down: BOOT is pressed right now.
void bootpress_open(bootpress_t *b, uint32_t now_ms, uint32_t window_ms, bool down);
// Call every few milliseconds. down: BOOT is pressed now; rx: a byte has
// arrived on the serial line (since the board started: nothing reads it
// during the window).
bootpress_event_t bootpress_poll(bootpress_t *b, uint32_t now_ms, bool down, bool rx);

#ifdef __cplusplus
}
#endif
