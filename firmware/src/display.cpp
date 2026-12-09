#include "display.h"

#include "settings.h"

GlanceDisplay lcd;
DisplayInfo display_info;

static uint16_t scroll_offset = 0;
static void write_scroll_start(uint16_t offset);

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
    display_info.idd3 = read_id(0xD3);
    lcd.bus.release();

    // RDDID (04h) as three bytes, ID1 first. An ILI9341 answers 00 00 00 there
    // (its own ID is in D3h, read only for the log). The ST7789 family answers RDDID with
    // its real ID: 85 85 52 (ST7789V) or 81 81 B3 (the batch on the
    // ESP32-2432S024R that was first tested on hardware, 2026-12).
    uint32_t id = display_info.id04 & 0xFFFFFF;
    PanelKind kind;
    if (id != 0 && id != 0xFFFFFF) {
        // Driving an ST7789 as an ILI9341 half works, which is worse than not
        // at all: the ILI9341's power command C0h is the ST7789's LCMCTRL and
        // flips its mirror, row/column and scan bits.
        kind = PanelKind::st7789;
    } else if (id == 0 && (display_info.id09 & 0xFFFFFF) != 0) {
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
        // On the 2.8" the ILI9341 batch needs LovyanGFX's rotation turned
        // half a turn to show what the ST7789 batch shows unturned, as in
        // LovyanGFX's own autodetect entries for the board (ILI9341: 2,
        // ST7789: 0); TFT_eSPI, which the board's examples use, gets the
        // same picture from both with one rotation. LovyanGFX's ILI9341
        // init scans the gates the other way (DFUNCTR GS) and its rotation
        // table mirrors x where TFT_eSPI's does not: half a turn.
        cfg.offset_rotation = GLANCE_BOARD_ID == 1 && kind == PanelKind::ili9341 ? 2 : 0;
        cfg.dummy_read_pixel = 8;
        cfg.dummy_read_bits = 1;
        cfg.readable = true;
        // BGR and no inversion. Confirmed on the 81 81 B3 (ST7789) panel with
        // a test card; for the ILI9341 batch it is what the community configs
        // say. CONFIG keys 3 and 4 override.
        // The 2.8" the same, for both controllers: LovyanGFX's entries for
        // the board set exactly this, and inversion is off in the community
        // repository's CYD (ILI9341) and CYD2USB (ST7789, TFT_INVERSION_OFF)
        // setups and in rzeldent's R and Rv3. rzeldent's Rv2 drives an
        // ILI9341 with inversion on; the 2.8" image's BOOT step on the
        // splash reaches that setting too.
        cfg.invert = settings.invert == 1;
        cfg.rgb_order = settings.bgr == 0;  // LovyanGFX: false = BGR
        cfg.dlen_16bit = false;
        // The XPT2046 uses the same bus on the 2.4". The 2.8" keeps the same
        // setting: nothing else is on its bus, and this is the path that
        // has run on hardware.
        cfg.bus_shared = true;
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
        cfg.spi_host = GLANCE_XPT_HOST;
        cfg.freq = 1000000;  // the XPT2046 takes up to 2.5 MHz
        cfg.pin_sclk = pins::xpt_sclk;
        cfg.pin_mosi = pins::xpt_mosi;
        cfg.pin_miso = pins::xpt_miso;
        cfg.pin_cs = pins::xpt_cs;
        cfg.pin_int = -1;  // IRQ (36) is not needed; polling is cheap
        cfg.bus_shared = GLANCE_BOARD_ID == 0;
        cfg.offset_rotation = 0;
        lcd.xpt.config(cfg);
        panel->setTouch(&lcd.xpt);
    }
    lcd.setPanel(panel);
    lcd.init();
    // The whole panel scrolls: no fixed areas. (VSCRDEF 33h: top fixed
    // area, scrolling area, bottom fixed area, 16 bits each. It is the
    // reset value of both controllers; said anyway.)
    lcd.startWrite();
    lcd.writeCommand(0x33);
    lcd.writeData16(0);
    lcd.writeData16(320);
    lcd.writeData16(0);
    lcd.endWrite();
    scroll_offset = 0;
    write_scroll_start(0);
    display_set_flipped(settings.flipped);
    lcd.fillScreen(TFT_BLACK);
}

// ---- Hardware scrolling -------------------------------------------------------
//
// Both controllers (ILI9341 and ST7789, the same MIPI DCS commands) can show
// their frame memory starting at another line: VSCRSADD (37h) takes the
// "vertical scrolling start address" VSP, and the panel's first line then
// shows memory line VSP, the next one VSP + 1, and so on round the 320 lines
// (ILI9341 data sheet 8.2.29, ST7789V data sheet 9.1.31; with VSCRDEF's
// fixed areas at 0, as set in display_begin). "Vertical" is the panel's own
// 320-line axis, the direction its gate lines are scanned in. The board is
// used in landscape, so that axis is the viewer's x: the picture scrolls
// sideways. Not verified on hardware; the derivation follows.
//
// 1. Which memory line is which display column. MADCTL's MV bit exchanges
//    the two address counters, so the x a DRAW addresses (CASET) is the
//    memory *line*, and MY reverses the line address, MX the address along
//    a line, whatever MV is. LovyanGFX (Panel_LCD::getMadCtl) sends
//      rotation 1:  MV | MX | MH        so memory line = x
//      rotation 3:  MV | MY | ML        so memory line = 319 - x
//    and its own bookkeeping agrees: for rotation 3 Panel_LCD::setRotation
//    computes _colstart = memory_width - panel_width - offset, the offset of
//    an x that counts from the far end, and for rotation 1 the plain offset.
//
// 2. Which way VSP moves the picture. With ML = 0 (rotation 1) the panel
//    scans line 0 first and shows there memory line VSP: display line g
//    shows memory line (g + VSP) mod 320. In landscape g = x and memory
//    line = x, so display column x shows memory column (x + VSP) mod 320:
//    VSP is the offset. With ML = 1 (rotation 3; LovyanGFX sets ML together
//    with MY) the data sheets draw the mirror image: scanning starts at
//    line 319 and the line pointer counts from that end too, so display
//    line g shows memory line (g - VSP) mod 320. (It has to: with VSP = 0
//    the picture must be the unscrolled one.) There g = 319 - x and memory
//    line 319 - c holds column c, which gives c = (x + VSP) mod 320 again.
//
// So VSP = offset in both rotations and for both controllers. Step 2 for
// ML = 1 is the part most likely to differ on a given controller or clone:
// if a board scrolls the wrong way round, CONFIG key 8 reverses it (bit 0
// for the normal rotation, bit 1 for the flipped one) without reflashing.
// A wrong direction shows during a page slide as the new page arriving in
// pieces at the wrong edge while the old one leaves the wrong way; the
// picture is right again once the slide is over, because the offset is
// back at 0 by then.

static void write_scroll_start(uint16_t offset) {
    bool reversed = settings.scroll_reverse & (settings.flipped ? 2 : 1);
    uint16_t vsp = reversed ? (uint16_t)((320 - offset) % 320) : offset;
    lcd.startWrite();
    lcd.writeCommand(0x37);
    lcd.writeData16(vsp);
    lcd.endWrite();
}

void display_set_scroll(uint16_t offset) {
    if (offset >= 320 || offset == scroll_offset) return;
    scroll_offset = offset;
    write_scroll_start(offset);
}

uint16_t display_scroll() { return scroll_offset; }

void display_set_spi_mhz(uint8_t mhz) { lcd.bus.setClock((uint32_t)mhz * 1000000u); }

void display_set_flipped(bool flipped) {
    display_set_scroll(0);
    // Rotation 1 is landscape; 3 is the same turned 180 degrees.
    lcd.setRotation(flipped ? 3 : 1);
}

void display_set_backlight(uint8_t level) { lcd.setBrightness(level); }
