#include "display.h"

#include "settings.h"

GlanceDisplay lcd;
DisplayInfo display_info;

const char *panel_name(PanelKind k) {
    switch (k) {
    case PanelKind::ili9341: return "ILI9341";
    case PanelKind::st7789: return "ST7789";
    default: return "unknown";
    }
}

static void configure_bus(uint32_t write_hz) {
    auto cfg = lcd.bus.config();
    cfg.spi_host = HSPI_HOST;
    cfg.spi_mode = 0;
    cfg.freq_write = write_hz;
    cfg.freq_read = 8000000;
    cfg.spi_3wire = false;  // MISO is wired, so the ID registers can be read
    cfg.use_lock = true;
    cfg.dma_channel = SPI_DMA_CH_AUTO;
    cfg.pin_sclk = pins::lcd_sclk;
    cfg.pin_mosi = pins::lcd_mosi;
    cfg.pin_miso = pins::lcd_miso;
    cfg.pin_dc = pins::lcd_dc;
    lcd.bus.config(cfg);
}

// Same sequence LovyanGFX's autodetect uses: command, one dummy bit, then
// four bytes, first byte in the low bits.
static uint32_t read_id(uint8_t cmd) {
    lgfx::IBus *bus = &lcd.bus;
    bus->beginTransaction();
    lgfx::gpio_hi(pins::lcd_cs);
    bus->writeCommand(0, 8);  // NOP with CS high flushes the controller's state
    bus->wait();
    lgfx::gpio_lo(pins::lcd_cs);
    bus->writeCommand(cmd, 8);
    bus->beginRead(1);
    uint32_t res = 0;
    for (int i = 0; i < 4; ++i) res |= (bus->readData(8) & 0xFF) << (i * 8);
    bus->endRead();
    bus->endTransaction();
    lgfx::gpio_hi(pins::lcd_cs);
    return res;
}

PanelKind display_detect() {
    lgfx::pinMode(pins::lcd_cs, lgfx::pin_mode_t::output);
    lgfx::gpio_hi(pins::lcd_cs);
    configure_bus(10000000);
    lcd.bus.init();
    // Software reset: there is no reset line, and the controller may still be
    // in whatever state the previous firmware left it.
    lcd.bus.beginTransaction();
    lgfx::gpio_lo(pins::lcd_cs);
    lcd.bus.writeCommand(0x01, 8);
    lcd.bus.wait();
    lgfx::gpio_hi(pins::lcd_cs);
    lcd.bus.endTransaction();
    delay(130);

    display_info.id04 = read_id(0x04);
    display_info.id09 = read_id(0x09);
    lcd.bus.release();

    uint8_t id1 = display_info.id04 & 0xFF;
    PanelKind kind;
    if (id1 == 0x85) {
        kind = PanelKind::st7789;  // ST7789V answers 85 85 52
    } else if ((display_info.id04 & 0xFFFFFF) != 0xFFFFFF && (display_info.id09 & 0xFFFFFF) != 0) {
        // ILI9341 answers 00 00 00 to RDDID but has a non-zero status.
        kind = PanelKind::ili9341;
    } else {
        kind = PanelKind::unknown;  // nothing answered (MISO not wired?)
    }
    display_info.detected = kind;
    return kind;
}

void display_begin(bool with_xpt2046) {
    PanelKind kind = display_info.detected;
    display_info.forced = settings.panel_driver != 0;
    if (settings.panel_driver == 1) kind = PanelKind::ili9341;
    if (settings.panel_driver == 2) kind = PanelKind::st7789;
    if (kind == PanelKind::unknown) kind = PanelKind::ili9341;  // the more common batch
    display_info.kind = kind;

    configure_bus((uint32_t)settings.spi_mhz * 1000000u);

    lgfx::Panel_Device *panel = kind == PanelKind::st7789 ? (lgfx::Panel_Device *)&lcd.st7789 : (lgfx::Panel_Device *)&lcd.ili9341;
    {
        auto cfg = panel->config();
        cfg.pin_cs = pins::lcd_cs;
        cfg.pin_rst = -1;
        cfg.pin_busy = -1;
        cfg.panel_width = 240;
        cfg.panel_height = 320;
        cfg.memory_width = 240;
        cfg.memory_height = 320;
        cfg.offset_x = 0;
        cfg.offset_y = 0;
        cfg.offset_rotation = 0;
        cfg.dummy_read_pixel = 8;
        cfg.dummy_read_bits = 1;
        cfg.readable = true;
        // Both batches reportedly want BGR and no inversion (unverified;
        // CONFIG keys 3 and 4 override).
        cfg.invert = settings.invert == 1;
        cfg.rgb_order = settings.bgr == 0;  // LovyanGFX: false = BGR
        cfg.dlen_16bit = false;
        cfg.bus_shared = true;  // the XPT2046 uses the same bus
        panel->config(cfg);
    }
    panel->setBus(&lcd.bus);
    {
        auto cfg = lcd.light.config();
        cfg.pin_bl = pins::lcd_bl;
        cfg.invert = false;
        cfg.freq = 12000;
        cfg.pwm_channel = 7;
        lcd.light.config(cfg);
    }
    panel->setLight(&lcd.light);
    if (with_xpt2046) {
        auto cfg = lcd.xpt.config();
        cfg.spi_host = HSPI_HOST;
        cfg.freq = 1000000;
        cfg.pin_sclk = pins::lcd_sclk;
        cfg.pin_mosi = pins::lcd_mosi;
        cfg.pin_miso = pins::lcd_miso;
        cfg.pin_cs = pins::xpt_cs;
        cfg.pin_int = -1;  // IRQ (36) is not needed; polling is cheap
        cfg.bus_shared = true;
        cfg.offset_rotation = 0;
        lcd.xpt.config(cfg);
        panel->setTouch(&lcd.xpt);
    }
    lcd.setPanel(panel);
    lcd.init();
    display_set_flipped(settings.flipped);
    lcd.fillScreen(TFT_BLACK);
}

void display_set_flipped(bool flipped) {
    // Rotation 1 is landscape; 3 is the same turned 180 degrees.
    lcd.setRotation(flipped ? 3 : 1);
}

void display_set_backlight(uint8_t level) { lcd.setBrightness(level); }
