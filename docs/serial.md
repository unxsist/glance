# Serial ports and flashing

`GlanceSerial` is how the engine reaches the boards: it opens and configures
USB serial ports, finds boards and notices them coming and going, and flashes
the ESP32 without esptool. Code: `app/Sources/GlanceSerial/`. Tests:
`app/Tests/GlanceSerialTests/`.

## The boards

Glance runs on two ESP32 boards with a 320x240 panel. Each has its own
firmware image (PlatformIO envs `esp32-2432s024` and `esp32-2432s028`, both
from the same source; `scripts/build-firmware.sh` builds both):

| | ESP32-2432S024 (2.4") | ESP32-2432S028 (2.8") |
|---|---|---|
| Panel (HSPI) | SCK 14, MOSI 13, MISO 12, CS 15, DC 2; ILI9341 or ST7789 | the same |
| Backlight | GPIO 27 | GPIO 21 |
| Touch | XPT2046 on the panel's bus (CS 33), or CST820 on I2C (SDA 33, SCL 32, INT 21) | XPT2046 on its own pins through VSPI: CLK 25, MOSI 32, MISO 39, CS 33, IRQ 36 |
| RGB LED, light sensor | 4 / 16 / 17, active low; LDR on 34 | the same |
| USB | USB-C, CH340 | micro-USB (and USB-C on a later revision), CH340C |

The two cannot share an image: GPIO 21 drives the 2.8"'s backlight but is the
CST820's interrupt output on a capacitive 2.4", and GPIO 27 is the 2.4"'s
backlight but a free connector pin on the 2.8". Both use the same module and
the same panel bus, and both come with either panel controller, so nothing
tells them apart without driving a pin of the other board's touch
controller. The 2.4" image sends the `INFO` it always has; the 2.8" image
adds its board to it ([protocol.md](protocol.md#device-to-host)), which is how the
apps and `glanced flash` pick the image for a board that runs Glance.

The 2.8" pins come from the vendor's schematic (ESP32-2432S028 V0.1) and
agree with the ESP32-Cheap-Yellow-Display community repository, LovyanGFX's
autodetect entries for the board and rzeldent's PlatformIO board
definitions. On the 2.8" the ILI9341 batch runs with LovyanGFX's rotation
turned half a turn (as in LovyanGFX's own entry for it), so both batches show
the same picture and share one touch mapping. Colours are BGR without
inversion on both, as LovyanGFX's entries for the board set them. A batch
that shows a negative picture is put right on the board itself, with the
BOOT step on the splash (with nothing talking to the port: see "BOOT pressed
by a program" below), or with `CONFIG` key 3; red and blue swapped is key 4
([protocol.md](protocol.md#7-config-keys)).

## The link

- USB (USB-C on the 2.4", micro-USB on the 2.8") to a WCH **CH340** bridge (USB `1a86:7523`). macOS names it
  `/dev/cu.usbserial-<location>` with Apple's driver, `/dev/cu.wchusbserial<location>`
  with WCH's; Linux names it `/dev/ttyUSB<n>`; Windows gives it a COM port (`COM3`).
- **921600 baud, 8N1, no flow control** for the Glance protocol
  ([protocol.md](protocol.md)), optionally faster after the handshake (see
  "A faster line"), and 460800, 230400 or 115200 on a port that cannot do
  921600 ([protocol.md, 9.1](protocol.md#91-base-rate)); 115200 for the ROM
  bootloader until the flasher switches up.

## `SerialPort`

`SerialPort(path:options:)` is the `ByteTransport` the board protocol uses.

- Opens with `O_RDWR | O_NOCTTY | O_NONBLOCK`: never becomes the controlling
  terminal, never waits for carrier. `TIOCEXCL` then refuses any second open,
  so esptool or a terminal cannot grab a port the app is using (and vice
  versa: close the app's connection before flashing with something else).
- Raw mode: `cfmakeraw`, `CS8`, no parity, one stop bit, `CLOCAL | CREAD`, no
  RTS/CTS or XON/XOFF, and **`HUPCL` cleared** so closing does not drop DTR/RTS
  (see below).
- One I/O thread per port polls the descriptor and a wake-up pipe. `write`
  appends to a queue and returns; the thread writes as much as the driver takes
  and handles short writes and `EAGAIN`. `close()` gives queued bytes up to
  0.5 s to drain.
- Received bytes go to `onReceive` in order on the port's `callbackQueue`.
  Bytes that arrive before `onReceive` is set are kept and delivered once it is.
- Unplugging shows up as `read` returning 0 or failing with `ENXIO`/`EIO`
  (or `POLLHUP` with nothing to read). The port then closes itself and calls
  `onClose(SerialPortError.disconnected)`. A `close()` from our side ends with
  `onClose(nil)`. `onClose` fires exactly once, even if set late.
- The port stays open until `close()` or an unplug; dropping the last
  reference does not close it (the I/O thread holds one).

On Windows `SerialPort` is the same type over `CreateFile` (`\\.\COM3`, which
every port from COM10 on needs), with overlapped `ReadFile` and `WriteFile` on
one background thread and `SetCommState` for the line. Windows opens a COM
port for one program at a time, so it is always exclusive.

### Baud rates

Any rate, standard or not (115200, 921600, 2000000, 250000 all work):

- **macOS:** `tcsetattr` with a placeholder speed, then the `IOSSIOSPEED`
  ioctl with the real one. Any later `tcsetattr` would reset the speed, so
  nothing calls it afterwards. Also sets `IOSSDATALAT` to 1 ms so the driver
  hands over received bytes promptly instead of batching them.
- **Linux:** `termios2` with `BOTHER` (`TCGETS2`/`TCSETS2`) for every rate, so
  nothing depends on which `Bxxx` constants or which glibc `speed_t` encoding
  the system has.
- **Windows:** the rate goes into the port's `DCB` through `SetCommState`; a
  rate the driver cannot do is refused there.

`setBaudRate` can be called on an open port (the flasher does). `driverBaudRate()`
reads back what the driver reports.

### A faster line

Firmware 0.2 can run the Glance protocol at 1.5 or 2 Mbaud after the
handshake (protocol.md, section 9). Since 0.3.3 the host **tries it by
default**: 2 Mbaud first, then 1.5, and back to the base rate when the line
does not carry it (a second or two, once per port: a rate that never carried
anything on a port is not tried there again while the program runs). It
matters most on a Mac whose driver cannot do 921600 and sits at 460800.

- **glanced / the app:** `"link": { "fasterLine": false }` in the config
  (runtime.md) turns it off. The log shows `asking the board for
  2000000 baud`, then `line now at 2000000 baud` or why it fell back, and
  a board's details in the apps show the line rate (the Mac app's "Line" row
  also the fallbacks and the KB sent as JPEG; `LinkStatistics.lineRate` and
  friends for other tools).
- **On its own:** `glance-proto monitor PORT --fast` (prints the line rate in
  its `STATS` lines).
- **A board on another machine:** `firmware/tools/bridge.py` follows the rate
  by watching the traffic (it switches after passing on an accepted
  `SPEED_REPLY`, and back to 921600 after `BYE` or 3 s without a valid packet
  from the board). Update the copy on that machine, with `glanceproto.py` next
  to it.

What happens when the line does not carry the rate, all automatic:

| Failure | Host | Board |
|---|---|---|
| Board refuses the rate | tries 1.5 Mbaud next | stays at 921600 |
| No `SPEED_REPLY` within 0.5 s | strike, handshake again at 921600 | if it switched: back after 1.5 s |
| No `INFO` at the new rate within 1 s | strike, back to 921600, handshake | no valid packet within 1.5 s: back to 921600 |
| Line fails later (unplug, noise) | resync; after 1.5 s at the fast rate without an answer: strike, back to 921600 | 2.5 s without a valid packet: back to 921600 |
| Host closes (`BYE`), board resets | next connection starts at 921600 | back to 921600 at once |

After two strikes the session stays at 921600 until the board reconnects. In
every case the next handshake repaints the screen, so nothing is left
half-drawn. `SpeedTests` (GlanceProtocolTests) runs each row against the
virtual board, whose transport garbles bytes whenever the two ends disagree
on the rate, and `scripts/test-protocol.sh` checks the firmware's timers. To
switch it off again, remove the key or set it to `false`.

### A faster panel clock (an experiment)

Pushing pixels to the panel is the largest thing a board does with a frame:
0.415 us a pixel at the default SPI clock of 40 MHz, 32 ms for a full
screen (protocol.md, section 10). The ESP32 can clock the bus at 80 MHz
(the bus divides 80 MHz by a whole number, so there is nothing between 40
and 80). Whether a panel and its wiring take that is not something a
datasheet settles: these panels are routinely run faster than the write
cycle their sheets guarantee, and how far depends on the panel, the board's
traces and the temperature. Only trying shows.
**The default stays 40.** To try 80 on a board with firmware 0.5:

    glancectl panel-clock 80              # --board NAME for one of several
    glancectl panel-clock default         # back to 40

or `POST /v1/boards/<board>/panel-clock` with `{"mhz": 80}` (`null` for the
default), or `glance-proto send PORT config 6 80` (`config 6 -1`) without
the app. The board applies it to the next thing it draws, answers with a
`LOG` line (`config 6=80 saved`), and **keeps it across restarts**; the
host repaints the screen.

A clock that is too fast shows as wrong pixels, not as a dead board:
sparkles or coloured specks, colours that are off in whole rectangles,
rectangles drawn a few pixels or a whole row out of place, or a picture
that is right when the board is cold and breaks up after a few minutes.
The idle screen, drawn by the board itself, goes wrong in the same way.
Nothing on the link depends on the panel (the panel is write-only for the
board once it is running), so the way back always works, also with an
unreadable picture: `glancectl panel-clock default`. If it holds, compare
the `panel N us` figure of the firmware's `deflate:` and `slide:` log lines
before and after: at 80 MHz it should be about half.

## Auto-reset

Both boards, like most ESP32 dev boards, wire the bridge's DTR and RTS
to the chip's EN (reset) and GPIO0 (boot mode) through two cross-coupled
transistors. "Asserted" below means the bridge drives the pin low, which is
what `true` means in `ModemLines`.

| DTR      | RTS      | EN          | GPIO0 | Effect                    |
|----------|----------|-------------|-------|---------------------------|
| released | released | high        | high  | runs                      |
| asserted | asserted | high        | high  | runs                      |
| released | asserted | **low**     | high  | held in reset             |
| asserted | released | high        | **low** | boot pin pulled low     |

The chip only resets while RTS alone is asserted, and only boots the ROM
loader if GPIO0 is low at the moment EN rises.

**Opening without a reset.** POSIX has no way to open a tty without the driver
touching the modem lines: on open, Linux and macOS assert DTR and RTS together.
With the circuit above, both asserted is harmless, so a driver that sets both
in one USB request (the Linux `ch341` driver does) does not reset the board.
Right after opening, `SerialPort` sets both lines to released in a single
`TIOCMSET` (`Options.modemLinesAfterOpen = .idle`; `nil` leaves them alone),
and `HUPCL` is cleared so closing leaves them as they are. What remains out of
our hands is whether Apple's CH34x driver changes DTR and RTS in one request on
open; if it does not, the board may see a brief reset pulse. The EN line's RC
filter usually swallows such a glitch. `HardwareTests.testOpeningDoesNotReset`
checks exactly this on a real board. The protocol layer must tolerate a reset
on open regardless ([protocol.md](protocol.md), section 1).

**Deliberate resets** are `ResetSequence`s. Each step writes both lines in one
ioctl, so no step passes through an unintended combination (esptool's
"UnixTight" reset):

- `ResetSequence.runFirmware` (esptool `--after hard-reset`): RTS alone for
  100 ms (EN low, GPIO0 high), then both released. The firmware restarts.
  `SerialPort.resetToFirmware()`.
- `ResetSequence.bootloader()` (esptool `--before default-reset`): released,
  both asserted, RTS alone (in reset) for 100 ms, DTR alone (EN rises with
  GPIO0 low) for 50 ms, released. The chip starts the ROM serial bootloader.
  `bootloaderSlow` holds GPIO0 for 550 ms for boards with a slow EN capacitor;
  the flasher alternates the two, as esptool does.
  `SerialPort.resetToBootloader()`.

A port without modem lines (pseudo-terminals, some network bridges) throws
`SerialPortError.modemControl` with `ENOTTY`/`EINVAL`;
`isModemControlUnsupported` tells callers to fall back to "hold BOOT, press
EN".

## Discovery and hot-plug

`SerialDiscovery.list()` returns `SerialDevice`s, likely boards first. Each has
the node path, a `USBIdentity` (vendor and product id, serial number,
manufacturer, product, location) when the port is USB, the `SerialBridge`
family, and a `BoardLikelihood`:

| Bridge | USB ids | Likelihood |
|---|---|---|
| CH340/CH341 | `1a86:7523`, `7522`, `5523` (any other `1a86` too) | `glanceBoard` |
| CH9102/CH343/CH342 | `1a86:55d2`-`55d5`, `55d8` | `esp32Board` |
| CP210x | `10c4:ea60`, `ea61`, `ea63`, `ea70`, `ea71` | `esp32Board` |
| Espressif USB-Serial/JTAG | `303a:1001` | `esp32Board` |
| Espressif native USB (TinyUSB) | `303a:*` | `esp32Board` |
| FTDI | `0403:6001`, `6010`, `6011`, `6014`, `6015` | `possible` |
| PL2303 | `067b:2303`, `23a3`, `23c3`, `23d3` | `possible` |
| anything else USB | | `unlikely` |

Without USB details only the node name is left; `wchusbserial*`,
`SLAB_USBtoUART*`, `usbserial-*` and the like then rate `possible` at most.
`stableKey` identifies a board across replugs: the USB serial number if there
is one, else the USB location (CH340s have no serial number, so two identical
boards are told apart by which socket they are in).

- **macOS:** IOKit. Matches `IOSerialBSDClient` services, takes
  `IOCalloutDevice` (the `/dev/cu.*` node; `tty.*` nodes wait for carrier and
  are skipped), and searches parent entries for `idVendor`, `idProduct`,
  `USB Serial Number`, `USB Vendor Name`, `USB Product Name` and `locationID`.
- **Linux:** `/sys/class/tty/*/device`, resolved and walked up to the first
  directory with `idVendor`. Only USB ttys are listed. The location is the
  sysfs bus path (`1-3.4`). The roots are parameters, which is how the tests
  run it against a fixture tree.
- **Windows:** SetupAPI. Lists the present devices of the Ports class, takes
  each COM port's `PortName` from its registry key, and finds the USB device
  behind it (the port itself, or its nearest USB ancestor) for the vendor and
  product id.

`PortWatcher` rescans once a second and reports `PortChanges` (added,
removed) on its queue; the initial scan reports everything present as added.
On macOS it also subscribes to IOKit publish/terminate notifications for serial
services and rescans 0.2 s after each, so a plugged-in board shows up at once;
the timer stays as a safety net.

## Flasher

`ESP32Flasher` speaks Espressif's ROM serial bootloader protocol directly, so
the app can flash a board without esptool or Python. Sources: Espressif's
"Serial Protocol" page and esptool 5.7.0's `loader.py`, `cmds.py`,
`targets/esp32.py` and `esp_pylib/serial_reset.py`.

```swift
let chip = try ESP32Flasher.flash(
    portPath: "/dev/cu.usbserial-1420",
    regions: [.init(offset: 0x1000, data: bootloader),
              .init(offset: 0x8000, data: partitions),
              .init(offset: 0x10000, data: app)],
    progress: { p in /* p.stage, p.fraction */ },
    log: { line in print(line) })
```

Blocking; run it off the main thread. Close the app's own connection to the
board first (the port is exclusive). For finer control create
`ESP32Flasher(link:options:)` on an open `SerialPort` and call `connect()`,
`write(_:)`, `resetAfter()`, and `cancel()` from another thread.

What it does, in esptool's terms (`--chip esp32 --no-stub write-flash`):

1. Sets 115200 baud, resets into the bootloader (DTR/RTS, alternating the
   50 ms and 550 ms variants), and sends SYNC (`07 07 12 20` + 32 × `55`) up to
   5 times per reset, 7 resets. The ROM answers a SYNC eight times; the extras
   are drained. Text the ROM prints at boot is kept: `boot:0x13` without
   "waiting for download" means GPIO0 was not low, and the error says so.
2. Reads `0x40001000` and requires the ESP32 magic `0x00F01D83`. Reads eFuse
   words 1, 2, 3, 5 and `APB_CTL_DATE` for the MAC and a description such as
   `ESP32-D0WD-V3 (revision v3.1)`.
3. Optional baud change (`transferBaudRate`, default 921600). The ESP32 ROM
   sets its UART divider from a crystal frequency it estimated against its
   drifting 8 MHz clock, so the rate sent is scaled by that error (reads
   `RTC_CNTL` calibration `0x3FF5F06C` and eFuse word 4; esptool
   `ESP32ROM.change_baud`). Second word 0 (ROM form). Host switches after the
   reply, waits 50 ms, discards input. Then it reads the chip magic again at
   the new rate (three tries, 0.3 s each). No answer means this bridge, driver
   or cable cannot carry the rate: the flasher resets into the bootloader and
   takes the next rate down (`fallbackBaudRates`: 460800, 230400, then the
   connect rate). A transfer that fails later at a fast rate (timeout, ROM
   error, wrong MD5) is started again one rate lower in the same way. Without
   a reset line (BOOT held by hand) a lost chip cannot be fetched back, and
   the error says to enter the bootloader again and use a lower speed.
4. `SPI_ATTACH` (pins from eFuse, 0 on a WROOM-32, plus the ROM-only legacy
   word) and `SPI_SET_PARAMS` (4 MB, 64 KB block, 4 KB sector, 256 B page,
   mask `0xFFFF`).
5. Per region (4 KB aligned, non-overlapping, inside the flash, padded to 4
   bytes with `FF`):
   - uncompressed: `FLASH_BEGIN(size, blocks, 0x400, offset)` (the ROM erases
     now; timeout 40 s/MB), then `FLASH_DATA` 1 KB blocks, last one padded
     with `FF`, each `size, seq, 0, 0, data` with checksum `0xEF ^ data…`;
   - compressed (`options.compress`): the image deflated by the built-in
     zlib-format compressor (`Deflate`, no dependency), `FLASH_DEFL_BEGIN`
     with the uncompressed size rounded up to 1 KB, then `FLASH_DEFL_DATA` 1 KB
     blocks; each block's timeout follows from how much flash it inflates to.
   - Each block is retried up to 3 times on a timeout, a ROM error or a garbled
     reply.
   - No `FLASH_END`/`FLASH_DEFL_END`: on the ROM that exits the loader (esptool
     skips it too).
   - `SPI_FLASH_MD5(offset, size)`; the ROM answers with 32 hex characters,
     compared against the local MD5.
6. `ResetSequence.runFirmware` (`after = .hardReset`).

Progress (`FlashProgress`) reports a stage (`connecting`, `changingBaud`,
`erasing`, `writing`, `verifying`, `resetting`, `done`), uncompressed bytes
written over all regions, and `fraction`; it updates once per 1 KB packet.
Errors are `FlashError` with plain messages (`noSync` with a boot-mode hint,
`wrongChip`, `timeout(command:)`, `rom(ESPROMError)`, `md5Mismatch`,
`disconnected`, `cancelled`, …).

**Compression is off by default.** esptool only compresses by default when its
stub runs; on the bare ROM path it is opt-in (`--compress`). The Glance
flasher follows that; turning it on roughly halves transfer time for typical
firmware.

**No stub.** esptool normally uploads a small "stub" program into RAM first,
which is faster and erases as it goes. Glance does not, to avoid shipping that
binary. Expect ROM-speed flashing: the ROM erases the whole region before it
acknowledges `FLASH_BEGIN` (seconds for a large app; the timeout allows 40 s
per MB, as esptool does), and uncompressed data cannot go faster than the
link's ~90 KB/s.

### The simulated bootloader

`Tests/GlanceSerialTests/Support/SimulatedROM.swift` plays the ROM on the
master side of a pseudo-terminal while the flasher drives a real `SerialPort`
on the slave. It is stricter than a chip: it rejects commands before SYNC,
flash commands before `SPI_ATTACH`, the stub's 20-byte BEGIN or 4-byte
`SPI_ATTACH`, wrong block sizes, unpadded blocks, out-of-order sequence
numbers, bad checksums, a `DEFL_BEGIN` size not rounded to 1 KB, a compressed
stream a strict inflater refuses, MD5 requests in mid-download, `FLASH_END`;
flash is modelled as NOR (erase to `FF`, programming only clears bits). It
injects faults on request: a byte lost from a data packet (with or without an
error reply), a corrupted checksum, a board that goes silent, a wrong MD5,
ignored SYNCs.

**Cross-checked against esptool.** When esptool is installed
(`uv tool install esptool`), `EsptoolCrossCheckTests` runs
`esptool --chip esp32 --no-stub --before no-reset write-flash` against the
simulator, then the Glance flasher against a fresh one:

- the image esptool sends arrives intact and esptool trips no simulator check;
- uncompressed: the SYNC, `SPI_ATTACH`, `SPI_SET_PARAMS`, `FLASH_BEGIN`, every
  `FLASH_DATA` and `SPI_FLASH_MD5` frame from Glance is **byte-identical** to
  esptool's (including SLIP escapes);
- compressed: the same `FLASH_DEFL_BEGIN` erase size, block size and offset,
  identical `CHANGE_BAUDRATE` (this check is what found the ESP32 baud-scaling
  quirk above), the same MD5 request, and the built-in compressor's stream is
  accepted by zlib (and comes out slightly smaller than `zlib.compress(…, 9)`
  on the test data).

esptool additionally sends `GET_SECURITY_INFO` (to detect the chip; the ESP32
ROM rejects it) and SPI register writes (to read the flash id). Glance needs
neither.

This proves the flasher agrees with esptool's bytes and with the simulator's
reading of the protocol.

## Notes from the boards

### The CH340 on macOS and 921600 baud

Apple's own driver for the CH340 (`/dev/cu.usbserial-…`) does not carry
921600 baud: reset into the bootloader, sync, and reading the chip and MAC
work at 115200, but after a switch to 921600 the board never answers
(`SPI_ATTACH` times out) and nothing is written. 460800 and 115200 work. The
same board carries 921600 on Windows, so the rate itself is within the
CH340's reach. One explanation that fits is a driver that derives the CH340
divisor the way old Linux drivers did, which lands 7% off at 921600 and close
at 460800.

So from 0.3.1 the flasher checks each rate and steps down by itself (step 3
above), and its log shows which rate held ("No answer at 921600 baud … to
use 460800"). A display link that only speaks 921600 never answers on such a
Mac either, so firmware and host 0.3.2 look for a base rate that works
([protocol.md, 9.1](protocol.md#91-base-rate)).

### The ST7789 panel

Some ESP32-2432S024**R** boards have a panel that answers RDDID with `81 81 B3`:
an ST7789-family chip, BGR, no inversion. Firmware 0.1.0 only knew
`85 85 52` and drove such a panel as an ILI9341, which showed a mirrored
portrait picture with red and blue swapped (the ILI9341's power command C0h
is the ST7789's LCMCTRL). Since 0.1.1 every panel with a real RDDID is an
ST7789.

### BOOT pressed by a program

The same picture came back on a 2.4" board on Windows, and the boot log
said why: `RDDID B38181 -> ST7789`, then `display ILI9341 (set)`. The panel
was detected right, but the driver had been stepped to ILI9341 by BOOT on
the splash, and the setting stays in flash. Nobody had pressed it.
SignalRGB, which looks for LED strips on every COM port, had opened the
board's port eight times (`Failed to get Serial number. Retry Count: 1` to
`8` in its log), and a program can press BOOT: the board's auto-reset
transistors pull GPIO0, which is BOOT, low while DTR is on and RTS off.
Holding DTR for 300 ms during the splash while writing to the port did the
same to firmware 0.5.1 on that board.

Since firmware 0.5.2, BOOT on the splash steps the driver only when nothing
arrives on the serial port: a person fixing a blank screen has no program
talking to the board, while a program that opens a port to find out what is
on it writes to it. The press must also be a click (30 ms to 1 s) begun during the
splash, and the driver is only stepped half a second after the release, so
that bytes right after it still count. After a byte the LED goes out and
the splash says `SERIAL PORT IN USE: BOOT IGNORED`. The long press that
turns the picture (or forgets the network) is ignored too while bytes that
make no Glance packet arrive. `firmware/src/bootpress.h` has the rules and
`firmware/host/bootpress_test.c` checks them; on the board, a probe (DTR
held, bytes written) changed nothing, while a click on a quiet line still
stepped the driver.

To change the driver with BOOT, power the board from a charger, or quit
Glance and programs such as SignalRGB first. Over the port it is `CONFIG`
key 1 ([protocol.md](protocol.md#7-config-keys)), with Glance closed. Back
to auto-detect: `glance-proto send PORT config 1 0`, then
`glance-proto send PORT reboot` (macOS, Linux), or on Windows
`python firmware/tools/probe.py COM3 --send config:1:0 --send reboot`.

### Download mode from Windows

**Download mode from Windows does not work by reset lines.** Windows sets
DTR and RTS with separate driver calls about 1 to 2 ms apart; EN on this
board rises faster than that, so the chip samples GPIO0 high and boots
normally (`boot:0x13`). Linux and macOS switch both lines in one call.
Firmware 0.1.1 adds a way that needs no timing: `REBOOT` with mode 1 does a
full chip reset, and a host that holds GPIO0 low with DTR lands in download
mode. Glance on Windows (`glanced flash`, the desktop app's Flash view) does
that by itself for a board that runs Glance firmware. A board with other
firmware may need BOOT once: hold BOOT, tap RST, release BOOT, then
flash. `firmware/tools/flash-windows.py` does the same with esptool, and
falls back to waiting for someone to hold BOOT on older firmware.

### Bring-up tools

`firmware/tools/` holds small Python scripts (pyserial, esptool) for a board
on a machine that cannot run the Swift tools:

- `probe.py [PORT] [SECONDS] [--reset] [--hello] [--send config:KEY:VALUE] [--send reboot]`
  prints the boot text, `LOG` and `INFO` packets.
- `flash-windows.py` is esptool with the reset described above; same arguments
  as esptool.
- `bridge.py [PORT] [BAUD]` pipes the port to stdin/stdout so an engine
  elsewhere can drive the board:

  ```sh
  socat PTY,link=/tmp/ttyGlance,raw,echo=0 EXEC:'ssh winbox python -u bridge.py COM3 921600'
  glanced run --board /tmp/ttyGlance
  ```

## Trying it on a real board

On a Mac with a board plugged in (no other program holding the port):

```sh
cd app
# Which port? Lists every port with bridge, ids and likelihood.
GLANCE_SERIAL_PORT=/dev/cu.usbserial-1420 swift test --filter HardwareTests/testDiscoveryFindsTheBoard
# Does opening the port reset the board? (Expect no "rst:0x" banner.)
GLANCE_SERIAL_PORT=/dev/cu.usbserial-1420 swift test --filter HardwareTests/testOpeningDoesNotReset
# Enter the bootloader, read chip and MAC, switch to 921600, reset back. Writes nothing.
GLANCE_SERIAL_PORT=/dev/cu.usbserial-1420 GLANCE_TRACE=1 swift test --filter HardwareTests/testConnectReadsChipAndResetsBack
# Flash (destructive). Offsets in hex, as esptool takes them.
GLANCE_SERIAL_PORT=/dev/cu.usbserial-1420 \
GLANCE_FLASH=0x1000=bootloader.bin,0x8000=partitions.bin,0x10000=firmware.bin \
  swift test --filter HardwareTests/testFlash
# The same with compression.
GLANCE_FLASH_COMPRESS=1 GLANCE_SERIAL_PORT=… GLANCE_FLASH=… swift test --filter HardwareTests/testFlash
```

Compare with esptool on the same board (`pip install esptool` or
`uv tool install esptool`):

```sh
esptool --chip esp32 --port /dev/cu.usbserial-1420 --no-stub read-mac          # same MAC?
esptool --chip esp32 --port /dev/cu.usbserial-1420 --no-stub --trace read-mac   # reset + sync on the wire
esptool --chip esp32 --port /dev/cu.usbserial-1420 read-flash 0x10000 0x1000 back.bin   # what landed
```

First things to check, in order: the reset into the bootloader works (else
try the slow variant, or BOOT+EN by hand with `before = .noReset`); the
baud switch to 921600 holds (the log says which rate was used);
uncompressed flashing verifies; compressed flashing verifies; the firmware
starts after the hard reset; opening the port for the Glance protocol does not
reset the board.
