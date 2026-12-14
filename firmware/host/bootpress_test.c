/* The splash's BOOT press (firmware/src/bootpress.h), driven the way
 * driver_window does: a poll every 10 ms with the button and whether a byte
 * has arrived. A person's click on a quiet line steps the driver; a program
 * that opens the port presses BOOT through DTR and writes, and must not.
 *
 *   bootpress_test        exits non-zero on the first failure */
#include <stdio.h>
#include <stdlib.h>

#include "bootpress.h"

#define WINDOW 2500u
#define NEVER (-1L)

typedef struct {
    long from, to; /* down for from <= t < to, ms after the window opens */
} span_t;

typedef struct {
    const char *name;
    bool down_at_open;   /* BOOT already down when the window opens */
    span_t down[8];      /* the button; ends at the first {0, 0} */
    long rx_from;        /* a byte is waiting from then on, or NEVER */
    long want_step;      /* when STEP comes, or NEVER */
    long want_close;     /* when CLOSE comes, or NEVER (after a STEP) */
    long want_busy;      /* when BUSY comes, or NEVER */
} case_t;

static bool is_down(const case_t *c, long t) {
    for (int i = 0; i < 8 && (c->down[i].from || c->down[i].to); i++)
        if (t >= c->down[i].from && t < c->down[i].to) return true;
    return false;
}

static int failures = 0;

static void run(const case_t *c, uint32_t base) {
    bootpress_t b;
    bootpress_open(&b, base, WINDOW, c->down_at_open || is_down(c, 0));
    long step = NEVER, close = NEVER, busy = NEVER;
    for (long t = 0; t <= 10000; t += 10) {
        bool rx = c->rx_from != NEVER && t >= c->rx_from;
        bootpress_event_t e = bootpress_poll(&b, base + (uint32_t)t, is_down(c, t), rx);
        if (e == BOOTPRESS_BUSY) {
            if (busy != NEVER) {
                fprintf(stderr, "%s: BUSY said twice\n", c->name);
                failures++;
            }
            busy = t;
        } else if (e == BOOTPRESS_STEP) {
            step = t;
            break;
        } else if (e == BOOTPRESS_CLOSE) {
            close = t;
            /* and it stays closed */
            if (bootpress_poll(&b, base + (uint32_t)t + 10, true, true) != BOOTPRESS_CLOSE) {
                fprintf(stderr, "%s: did not stay closed\n", c->name);
                failures++;
            }
            break;
        }
    }
    if (step != c->want_step || close != c->want_close || busy != c->want_busy) {
        fprintf(stderr, "%s (from %lu): step %ld close %ld busy %ld, want step %ld close %ld busy %ld\n", c->name,
                (unsigned long)base, step, close, busy, c->want_step, c->want_close, c->want_busy);
        failures++;
    }
}

int main(void) {
    /* Settle is 500 ms after the release; a click is 30 ms to 1000 ms. */
    static const case_t cases[] = {
        {"quiet line, no press", false, {{0, 0}}, NEVER, NEVER, WINDOW, NEVER},
        {"quiet click", false, {{600, 800}}, NEVER, 1300, NEVER, NEVER},
        {"quiet click, bouncing release", false, {{600, 800}, {810, 820}, {840, 850}}, NEVER, 1300, NEVER, NEVER},
        {"glitch shorter than the debounce", false, {{600, 620}}, NEVER, NEVER, WINDOW, NEVER},
        /* Windows sets DTR and RTS one call after the other: a 1 to 2 ms
         * dip on GPIO0 now and then is no press. */
        {"open/close dips", false, {{100, 101}, {700, 702}, {1500, 1501}}, NEVER, NEVER, WINDOW, NEVER},
        {"click at the end, decided after it", false, {{2400, 2600}}, NEVER, 3100, NEVER, NEVER},
        {"click just inside the end", false, {{2480, 2560}}, NEVER, 3060, NEVER, NEVER},
        {"press after the end", false, {{2500, 2700}}, NEVER, NEVER, WINDOW, NEVER},

        /* A program on the port: it holds BOOT down through DTR and writes. */
        {"byte waiting at the start, click", false, {{600, 800}}, 0, NEVER, WINDOW, 0},
        {"byte during the press", false, {{600, 800}}, 700, NEVER, WINDOW, 700},
        {"byte while settling", false, {{600, 800}}, 1200, NEVER, WINDOW, 1200},
        {"byte after the settle is too late to matter", false, {{600, 800}}, 1310, 1300, NEVER, NEVER},
        {"probe: 300 ms opens, each with a write", false,
         {{200, 500}, {700, 1000}, {1200, 1500}, {1700, 2000}, {2200, 2490}},
         260, NEVER, WINDOW, 260},
        {"byte with a press running over the end", false, {{2400, 2700}}, 2550, NEVER, 2560, 2550},

        /* Held, not clicked. */
        {"down at power-up, held through", true, {{0, 9000}}, NEVER, NEVER, WINDOW, NEVER},
        {"down at power-up, released, then a click", true, {{0, 300}, {600, 800}}, NEVER, 1300, NEVER, NEVER},
        {"held 1.2 s", false, {{300, 1500}}, NEVER, NEVER, WINDOW, NEVER},
        {"held 1.2 s, then a click", false, {{300, 1500}, {1600, 1700}}, NEVER, 2200, NEVER, NEVER},
        {"held from the end on", false, {{2400, 9000}}, NEVER, NEVER, 2400 + 1000 + 10, NEVER},
        {"click of exactly 1 s", false, {{300, 1300}}, NEVER, 1800, NEVER, NEVER},
        {"click of 1.03 s", false, {{300, 1330}}, NEVER, NEVER, WINDOW, NEVER},
    };
    const size_t n = sizeof cases / sizeof cases[0];
    const uint32_t bases[] = {0, 123457, 0xFFFFFFFFu - 1000u}; /* the last wraps inside the window */
    for (size_t i = 0; i < n; i++)
        for (size_t j = 0; j < sizeof bases / sizeof bases[0]; j++) run(&cases[i], bases[j]);
    if (failures) {
        fprintf(stderr, "bootpress: %d failure(s)\n", failures);
        return 1;
    }
    printf("bootpress: %zu cases passed\n", n);
    return 0;
}
