#include "bootpress.h"

enum {
    S_DISARMED,  // BOOT is down from before: wait for it to come up
    S_ARMED,     // waiting for a press
    S_DEBOUNCE,  // down, not yet for BOOTPRESS_DEBOUNCE_MS
    S_HELD,      // a press, waiting for the release
    S_SETTLE,    // released, waiting to see that the line stays quiet
    S_DONE,
};

void bootpress_open(bootpress_t *b, uint32_t now_ms, uint32_t window_ms, bool down) {
    b->opened_ms = now_ms;
    b->window_ms = window_ms;
    b->down_ms = b->up_ms = now_ms;
    b->state = down ? S_DISARMED : S_ARMED;
    b->busy = false;
}

bootpress_event_t bootpress_poll(bootpress_t *b, uint32_t now_ms, bool down, bool rx) {
    if (b->state == S_DONE) return BOOTPRESS_CLOSE;
    const bool over = now_ms - b->opened_ms >= b->window_ms;
    if (rx && !b->busy) {
        b->busy = true;
        return BOOTPRESS_BUSY;
    }
    if (b->busy) {
        if (!over) return BOOTPRESS_WAIT;
        b->state = S_DONE;
        return BOOTPRESS_CLOSE;
    }
    switch (b->state) {
    case S_DISARMED:
        if (!down) b->state = S_ARMED;
        break;
    case S_ARMED:
        if (down && !over) {
            b->state = S_DEBOUNCE;
            b->down_ms = now_ms;
        }
        break;
    case S_DEBOUNCE:
        if (!down) b->state = S_ARMED;
        else if (now_ms - b->down_ms >= BOOTPRESS_DEBOUNCE_MS) b->state = S_HELD;
        break;
    case S_HELD:
        if (!down) {
            b->state = S_SETTLE;
            b->up_ms = now_ms;
        } else if (now_ms - b->down_ms > BOOTPRESS_MAX_MS) {
            b->state = S_DISARMED;  // held, not clicked: wait for the release
        }
        break;
    case S_SETTLE:
        // The button is not looked at: a bouncing release is still one click.
        if (now_ms - b->up_ms >= BOOTPRESS_SETTLE_MS) {
            b->state = S_DONE;
            return BOOTPRESS_STEP;
        }
        break;
    }
    if (over && (b->state == S_DISARMED || b->state == S_ARMED)) {
        b->state = S_DONE;
        return BOOTPRESS_CLOSE;
    }
    return BOOTPRESS_WAIT;
}
