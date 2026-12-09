#include "touch.h"

#include <Arduino.h>
#include <Wire.h>

#include "display.h"

TouchKind touch_kind = TouchKind::none;

const char *touch_name(TouchKind k) {
    switch (k) {
    case TouchKind::xpt2046: return "XPT2046";
    case TouchKind::cst820: return "CST820";
    default: return "none";
    }
}

// ---- CST820 (CST816S register map) ----------------------------------------

#if GLANCE_HAS_CST820
static bool cst_read(uint8_t reg, uint8_t *buf, size_t n) {
    Wire.beginTransmission(pins::cst_addr);
    Wire.write(reg);
    if (Wire.endTransmission(false) != 0) return false;
    if (Wire.requestFrom((int)pins::cst_addr, (int)n) != (int)n) return false;
    for (size_t i = 0; i < n; i++) buf[i] = Wire.read();
    return true;
}

static bool cst_write(uint8_t reg, uint8_t value) {
    Wire.beginTransmission(pins::cst_addr);
    Wire.write(reg);
    Wire.write(value);
    return Wire.endTransmission() == 0;
}
#endif

uint8_t cst_chip_id = 0;

#if GLANCE_HAS_CST820
bool touch_probe_cst820() {
    pinMode(pins::cst_rst, OUTPUT);
    digitalWrite(pins::cst_rst, LOW);
    delay(10);
    digitalWrite(pins::cst_rst, HIGH);
    Wire.begin(pins::cst_sda, pins::cst_scl, 400000);
    // The chip boots in about 50 ms and may go to sleep (and stop answering)
    // soon after, so ask early and a few times.
    delay(40);
    for (int attempt = 0; attempt < 15; attempt++) {
        uint8_t id = 0;
        if (cst_read(0xA7, &id, 1)) {
            cst_chip_id = id;
            cst_write(0xFE, 0xFF);  // disable auto-sleep
            return true;
        }
        delay(10);
    }
    Wire.end();
    pinMode(pins::cst_sda, INPUT);
    pinMode(pins::cst_scl, INPUT);
    return false;
}
#else
// No capacitive variant of this board: its pins are the XPT2046's.
bool touch_probe_cst820() { return false; }
#endif

// ---- XPT2046 ----------------------------------------------------------------

static uint16_t xpt_read(uint8_t cmd) {
    uint8_t d[3] = {cmd, 0, 0};
    lgfx::spi::beginTransaction(GLANCE_XPT_HOST, 1000000, 0);
    lgfx::gpio_lo(pins::xpt_cs);
    lgfx::spi::readBytes(GLANCE_XPT_HOST, d, 3);
    lgfx::gpio_hi(pins::xpt_cs);
    lgfx::spi::endTransaction(GLANCE_XPT_HOST);
    return (uint16_t)(((d[1] << 8) | d[2]) >> 3);
}

uint16_t xpt_temp0 = 0, xpt_temp1 = 0;

bool touch_probe_xpt2046() {
    lgfx::gpio_hi(pins::lcd_cs);
    lgfx::pinMode(pins::lcd_cs, lgfx::pin_mode_t::output);
    lgfx::gpio_hi(pins::xpt_cs);
    lgfx::pinMode(pins::xpt_cs, lgfx::pin_mode_t::output);
    if (lgfx::spi::init(GLANCE_XPT_HOST, pins::xpt_sclk, pins::xpt_miso, pins::xpt_mosi).has_error()) return false;
    // The two temperature diodes give stable mid-range readings, TEMP1 a bit
    // above TEMP0. A floating or pulled MISO gives 0, 4095 or noise instead.
    xpt_read(0x87);  // TEMP0, reference on
    delay(2);
    uint16_t t0a = xpt_read(0x87);
    uint16_t t1 = xpt_read(0xF7);
    uint16_t t0b = xpt_read(0x87);
    xpt_read(0x80);  // power down
    lgfx::spi::release(GLANCE_XPT_HOST);
    xpt_temp0 = t0a;
    xpt_temp1 = t1;
    bool stable = abs((int)t0a - (int)t0b) < 60;
    bool sane = t0a > 300 && t0a < 2500 && t1 > t0a && t1 - t0a < 700;
    return stable && sane;
}

// ---- Mapping ------------------------------------------------------------------

Calibration touch_default_calibration() {
#if GLANCE_BOARD_ID == 1
    // ESP32-2432S028: raw Y (the XPT2046's 90h conversion, LovyanGFX's y)
    // runs along the long side and raw X (D0h) along the short one, both
    // growing with the picture's x and y. Two sources agree once their
    // names for the axes are lined up: LovyanGFX's entry for the board
    // (x 300..3900, y 3700..200, turned with the panel), and the touch
    // example in the community repository (XPT2046_Touchscreen, whose x is
    // the 90h conversion: 200..3700 across, 240..3800 down). The short
    // side takes the middle of the two. The BOOT pages calibrate a board
    // that differs.
    const int32_t sx = 320 * 65536 / 3500, sy = 240 * 65536 / 3580;
    return Calibration{0, sx, -200 * sx, sy, 0, -270 * sy};
#else
    // Unverified defaults: raw X along the long side, raw Y along the short
    // one, roughly 300..3800 on the resistive panel; panel pixels in
    // portrait on the capacitive one. Calibrate on the device (BOOT pages)
    // or from the host if touches land in the wrong place.
    if (touch_kind == TouchKind::cst820) {
        // Portrait panel (240 x 320) to landscape rotation 1.
        return Calibration{0, 65536, 0, -65536, 0, 239 * 65536};
    }
    const int32_t sx = 320 * 65536 / 3500, sy = 240 * 65536 / 3500;
    return Calibration{sx, 0, -300 * sx, 0, sy, -300 * sy};
#endif
}

Calibration touch_calibration() {
    return settings.has_calibration ? settings.calibration : touch_default_calibration();
}

void touch_map(uint16_t rx, uint16_t ry, int16_t *x, int16_t *y) {
    Calibration c = touch_calibration();
    int64_t lx = ((int64_t)c.ax * rx + (int64_t)c.bx * ry + c.cx) >> 16;
    int64_t ly = ((int64_t)c.ay * rx + (int64_t)c.by * ry + c.cy) >> 16;
    if (lx < 0) lx = 0;
    if (lx > 319) lx = 319;
    if (ly < 0) ly = 0;
    if (ly > 239) ly = 239;
    if (settings.flipped) {
        lx = 319 - lx;
        ly = 239 - ly;
    }
    *x = (int16_t)lx;
    *y = (int16_t)ly;
}

static double det3(const double m[3][3]) {
    return m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1]) - m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0]) +
           m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0]);
}

bool touch_fit(const int32_t *rx, const int32_t *ry, const int32_t *sx, const int32_t *sy, int n, Calibration *out) {
    if (n < 3) return false;
    double m[3][3] = {}, vx[3] = {}, vy[3] = {};
    for (int i = 0; i < n; i++) {
        double row[3] = {(double)rx[i], (double)ry[i], 1};
        for (int a = 0; a < 3; a++) {
            for (int b = 0; b < 3; b++) m[a][b] += row[a] * row[b];
            vx[a] += row[a] * sx[i];
            vy[a] += row[a] * sy[i];
        }
    }
    double d = det3(m);
    if (fabs(d) < 1e-6) return false;
    double solx[3], soly[3];
    for (int col = 0; col < 3; col++) {
        double mx[3][3], my[3][3];
        memcpy(mx, m, sizeof m);
        memcpy(my, m, sizeof m);
        for (int r = 0; r < 3; r++) {
            mx[r][col] = vx[r];
            my[r][col] = vy[r];
        }
        solx[col] = det3(mx) / d;
        soly[col] = det3(my) / d;
    }
    auto fixed = [](double v) { return (int32_t)lround(v * 65536.0); };
    *out = Calibration{fixed(solx[0]), fixed(solx[1]), fixed(solx[2] + 0.5), fixed(soly[0]), fixed(soly[1]), fixed(soly[2] + 0.5)};
    return true;
}

// ---- Polling ------------------------------------------------------------------

void touch_begin(TouchKind kind) { touch_kind = kind; }

static bool read_raw(uint16_t *rx, uint16_t *ry) {
#if GLANCE_HAS_CST820
    if (touch_kind == TouchKind::cst820) {
        uint8_t d[5];
        if (!cst_read(0x02, d, 5)) return false;
        if ((d[0] & 0x0F) == 0) return false;
        *rx = (uint16_t)(((d[1] & 0x0F) << 8) | d[2]);
        *ry = (uint16_t)(((d[3] & 0x0F) << 8) | d[4]);
        return true;
    }
#endif
    if (touch_kind == TouchKind::xpt2046) {
        lgfx::touch_point_t tp;
        if (lcd.getTouchRaw(&tp, 1) == 0) return false;
        *rx = (uint16_t)tp.x;
        *ry = (uint16_t)tp.y;
        return true;
    }
    return false;
}

static bool down = false;
static uint8_t hits = 0, misses = 0;
static int16_t last_x, last_y;
static uint16_t last_rx, last_ry;
static uint32_t last_poll = 0, last_report = 0;

bool touch_poll(TouchReport *out) {
    if (touch_kind == TouchKind::none) return false;
    uint32_t now = millis();
    if (now - last_poll < timing::touch_period_ms) return false;
    last_poll = now;

    uint16_t rx, ry;
    bool pressed = read_raw(&rx, &ry);
    // Resistive panels bounce: two samples to start a touch, three to end it.
    const uint8_t need_down = touch_kind == TouchKind::xpt2046 ? 2 : 1;
    const uint8_t need_up = touch_kind == TouchKind::xpt2046 ? 3 : 2;
    if (pressed) {
        misses = 0;
        int16_t x, y;
        touch_map(rx, ry, &x, &y);
        if (!down) {
            if (++hits < need_down) return false;
            down = true;
            last_x = x; last_y = y; last_rx = rx; last_ry = ry;
            last_report = now;
            *out = TouchReport{0, x, y, rx, ry};
            return true;
        }
        if ((x != last_x || y != last_y) && now - last_report >= timing::touch_move_min_ms) {
            last_x = x; last_y = y; last_rx = rx; last_ry = ry;
            last_report = now;
            *out = TouchReport{1, x, y, rx, ry};
            return true;
        }
        return false;
    }
    hits = 0;
    if (down && ++misses >= need_up) {
        down = false;
        misses = 0;
        *out = TouchReport{2, last_x, last_y, last_rx, last_ry};
        return true;
    }
    return false;
}
