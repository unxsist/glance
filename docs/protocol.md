# Glance wire protocol, version 1

The Mac renders, the board displays. This document is the single source of
truth for the bytes on the USB serial link between the Glance host (the Mac
app, `GlanceProtocol` in Swift) and a board (the ESP32 firmware, whose decoder
is `firmware/lib/glance_proto`). Both ends, and the conformance test that
checks them against each other, are written from this page. Change this page
first.

## 1. Link

- USB serial through the board's CH340 bridge, **921600 baud, 8N1**, no flow
  control. That is 92160 bytes/s of payload at best.
- Opening the port toggles DTR/RTS, which on these boards (classic ESP32
  auto-reset circuit) may reset the ESP32. The ROM bootloader then prints at
  115200 baud, which reads as garbage at 921600, followed by the firmware's
  plain-text boot log. The host must tolerate any amount of noise and
  (re)handshake whenever it sees an `INFO`.
- All multi-byte integers are **little-endian** unless stated otherwise (the
  ESP32 and the Mac are both little-endian). The two exceptions are the CRC
  (big-endian) and pixel data (big-endian RGB565, see 4).

## 2. Framing

Each packet on the wire is

```
COBS( type:u8 | payload:0..4096 bytes | crc:u16 big-endian ) 0x00
```

- **COBS** (Consistent Overhead Byte Stuffing, Cheshire and Baker 1999) removes
  every 0x00 from the packet so 0x00 can delimit packets. Overhead is one byte
  per started block of 254 bytes.
- **CRC** is CRC-16/CCITT-FALSE (poly 0x1021, init 0xFFFF, no reflection, no
  final xor; check value of ASCII `123456789` is 0x29B1) over `type` and
  `payload`, appended high byte first.
- **Maximum payload is 4096 bytes** (`MAX_PAYLOAD`). The largest decoded
  packet is 4099 bytes and the largest encoded one 4116 bytes plus the
  delimiter. The device buffers one whole packet, checks the CRC and only then
  acts on it.
- A receiver collects bytes until 0x00. An empty frame (two delimiters in a
  row) is ignored silently. A frame that is longer than the maximum encoded
  size, fails COBS decoding, is shorter than 3 bytes, or fails the CRC is
  **dropped and counted as an error**; the receiver then starts afresh after
  the next 0x00. Senders may send a few 0x00 bytes at any time to flush a
  half-received frame on the other side (the host does this before every
  `HELLO`).
- **Unknown types are ignored** (not an error). Receivers ignore extra
  trailing payload bytes on known types, so fields can be appended in later
  versions without bumping the version. A payload shorter than its fixed
  fields is an error: the packet is ignored and counted in the next `ACK`.
- Types 0x01 to 0x7F travel host to device, 0x80 to 0xFF device to host.

## 3. Messages

### Host to device

| Type | Name | Payload |
|---|---|---|
| 0x01 | `HELLO` | `version:u8` (=1), `flags:u8` (0, reserved) |
| 0x02 | `DRAW` | `x:u16 y:u16 w:u16 h:u16 encoding:u8 data…` (see 4) |
| 0x03 | `FRAME_END` | `seq:u16` |
| 0x04 | `BACKLIGHT` | `level:u8` (0 off to 255 full) |
| 0x05 | `LED` | `r:u8 g:u8 b:u8` (0 off to 255 full) |
| 0x06 | `TIME` | `unix:u32` (UTC seconds), `tz:i16` (minutes east of UTC). Also the heartbeat. |
| 0x07 | `ROTATE` | `flipped:u8` (0 = normal landscape, 1 = turned 180 degrees). Persisted. A change clears the screen and is answered with `INFO` with the `idle` flag (repaint fully). |
| 0x08 | `TOUCH_CAL` | six `i32`: `ax bx cx ay by cy` (see 6). All zero restores the default. Persisted. |
| 0x09 | `CONFIG` | `key:u8 value:i32` (see 7). Persisted; most keys apply after `REBOOT`. |
| 0x0A | `REBOOT` | optional `mode:u8`. Absent or 0: the device restarts after flushing its output. 1 (firmware 0.1.1+): a full chip reset through the RTC watchdog, which re-reads the boot pins: a host holding GPIO0 low (DTR asserted, RTS not) gets the ROM's download mode without timing the reset lines. |
| 0x0B | `BYE` | none. The host is going away: the device shows its idle screen now. |

### Device to host

| Type | Name | Payload |
|---|---|---|
| 0x81 | `INFO` | see below |
| 0x82 | `ACK` | `seq:u16 errors:u16` |
| 0x83 | `TOUCH` | `phase:u8` (0 down, 1 move, 2 up), `x:u16 y:u16` logical, `rawX:u16 rawY:u16` |
| 0x84 | `BUTTON` | `button:u8` (0 = BOOT), `event:u8` (0 down, 1 up, 2 short press, 3 long press) |
| 0x85 | `LIGHT` | `level:u16` raw 12-bit ADC reading of the light sensor |
| 0x86 | `LOG` | `level:u8` (0 info, 1 warning, 2 error), UTF-8 text |

`INFO` (34 bytes in version 1):

| Offset | Field | Notes |
|---|---|---|
| 0 | `protocol:u8` | 1 |
| 1 | `fwMajor:u8 fwMinor:u8 fwPatch:u8` | firmware version |
| 4 | `width:u16 height:u16` | logical size, 320 x 240 |
| 8 | `panel:u8` | 0 unknown, 1 ILI9341, 2 ST7789, 255 virtual |
| 9 | `touch:u8` | 0 none, 1 XPT2046 (resistive), 2 CST820 (capacitive), 255 virtual |
| 10 | `uid:6 bytes` | the ESP32's factory MAC, stable per board |
| 16 | `maxPayload:u16` | 4096 |
| 18 | `flags:u8` | bit 0 `idle`: the screen does not show host content, repaint fully. bit 1 `boot`: first INFO since reset. bit 2 `timeSynced`. bit 3 `touchCalibrated` (a host calibration is stored). bit 4 `flipped` (rotated 180). |
| 19 | `encodings:u8` | bit per supported encoding id (bit 0 RAW565, bit 1 RLE565, bit 2 JPEG) |
| 20 | `panelId:u32` | raw ID read from the panel (diagnostics) |
| 24 | `resetReason:u8` | `esp_reset_reason()` |
| 25 | `reserved:u8` | 0 |
| 26 | `uptimeMs:u32` | |
| 30 | `freeHeap:u32` | |

## 4. Pixels and encodings

The logical screen is 320 x 240 landscape, origin top left, in **RGB565**
(5 bits red in the top bits, 6 green, 5 blue). On the wire every pixel is two
bytes, **high byte first** (big-endian). That is the byte order the panel
controllers expect on SPI, so the device streams data straight from the packet
buffer to the panel without swapping. A host converts 8-bit RGB with
`(r & 0xF8) << 8 | (g & 0xFC) << 3 | b >> 3`.

A `DRAW` paints the rectangle `x, y, w, h` (w, h >= 1, `x + w <= 320`,
`y + h <= 240`) row by row, left to right, top to bottom. The data must
describe exactly `w * h` pixels; anything else (short, long, out of bounds,
unknown encoding) makes the whole packet an error and nothing is drawn: the
device validates before it touches the panel. Every `DRAW` stands on its own;
the host splits large areas into bands that fit in one payload.

| Id | Encoding | Data |
|---|---|---|
| 0 | `RAW565` | `w * h` pixels, 2 bytes each |
| 1 | `RLE565` | a sequence of runs, see below |
| 2 | `JPEG` | reserved, not implemented in version 1 (`encodings` bit 2 is clear) |

`RLE565` is PackBits over 16-bit pixels. Each run starts with a control byte
`c`:

- `c < 0x80`: a **literal** run; `c + 1` pixels (1 to 128) follow, 2 bytes each.
- `c >= 0x80`: a **repeat** run; one pixel follows, repeated `(c & 0x7F) + 2`
  times (2 to 129).

Runs may cross row boundaries (the Swift encoder happens not to). The runs
must add up to exactly `w * h`.

## 5. Frames and flow control

A frame is any number of `DRAW` packets followed by `FRAME_END(seq)`. The
device draws each `DRAW` as it arrives and answers `FRAME_END` with
`ACK(seq, errors)`, where `errors` counts packets dropped (framing, CRC or bad
`DRAW`) since its previous `ACK` or `HELLO`.

The host:

- keeps a copy of the last frame it sent and sends only what changed (dirty
  rectangles; per band the smaller of RAW565 and RLE565);
- has at most one frame in flight: it sends the next frame only after the
  `ACK` for the previous one. Frames rendered meanwhile are simply never sent;
  the next frame is diffed against what was last sent, so nothing is lost;
- repaints fully when `errors > 0`, after every handshake, and after an `INFO`
  with the `idle` or `boot` flag (an `idle` `INFO` that arrives while a full
  frame is in flight needs nothing more: that frame repaints everything);
- treats a missing `ACK` as a lost link: after `1 s + (frame bytes / 92160) s`
  it resyncs (see 8). Sequence numbers increment by one per frame and wrap at
  65535.

A frame with no changes is not sent at all.

## 6. Touch

`TOUCH` reports logical landscape pixels in the orientation the user sees
(the device applies the 180 degree flip itself), clamped to the screen.
`down` starts a contact, `move` follows it (sent at most every 20 ms and only
when the point moved), `up` ends it with the last point. `rawX, rawY` are the
controller's own readings (12-bit for XPT2046, panel pixels for CST820), so
the host can calibrate.

Resistive calibration (`TOUCH_CAL`) maps raw readings to unflipped logical
pixels with 16.16 fixed point:

```
x = (ax * rawX + bx * rawY + cx) >> 16
y = (ay * rawX + by * rawY + cy) >> 16
```

which covers scale, offset, swapped axes and mirroring. The firmware's
default calibration and the capacitive mapping are in
`firmware/src/touch.cpp`.

## 7. Config keys

`CONFIG` exists for bring-up of untested hardware. Values are persisted in
flash (NVS); `-1` erases a key back to its default. The device answers with a
`LOG` line.

| Key | Meaning | Values | Applies |
|---|---|---|---|
| 1 | panel driver | 0 auto-detect, 1 ILI9341, 2 ST7789 | reboot |
| 2 | touch | 0 auto-detect, 1 none, 2 XPT2046, 3 CST820 | reboot |
| 3 | panel colour inversion | 0 off, 1 on | reboot |
| 4 | panel colour order | 0 RGB, 1 BGR | reboot |
| 5 | RGB LED pins | 0 R4 G16 B17, 1 R4 G17 B16 | reboot |
| 6 | SPI write clock | MHz, 10 to 80 | reboot |
| 7 | idle timeout | seconds, 2 to 600 | now |

## 8. State machines and timing

Device (firmware and `VirtualBoard`):

- After boot it prints a plain-text log, then a 0x00, then sends `INFO` with
  the `boot` flag (and the `idle` flag) and shows the idle screen.
- `HELLO` resets the error counter and is answered with `INFO`. If the major
  protocol version differs the device still answers (so the host can explain
  the mismatch) and ignores `DRAW`.
- **Idle**: after 5 s (configurable) without a valid packet, or on `BYE`, the
  device shows its own clock face (time from the last `TIME`, counted forward
  locally; a "waiting for Glance" screen with diagnostics if it never got a
  `TIME`) and dims the backlight to a quarter of the host level.
- A `DRAW` while idle first clears the screen to black, restores the
  backlight, sends `INFO` with the `idle` flag (telling the host to repaint
  fully) and then applies the `DRAW`.
- Sends `LIGHT` every 2 s, also when idle. It doubles as the device heartbeat.
- A long press (1.5 s) of BOOT turns the picture 180 degrees locally (sent as
  `BUTTON` long press). Like `ROTATE`, it clears the screen and sends `INFO`
  with the `idle` flag when the host was drawing. Short presses are sent as
  `BUTTON` events; while idle they also step through the firmware's own pages.
- `TOUCH` reports are sent whenever the panel is touched, also while idle.

Host (`BoardSession`):

```
            open port
                |
                v
  +------> CONNECTING --- send 0x00 x4 + HELLO now and every 500 ms
  |             |
  |        any INFO
  |             v
  |          READY ---- TIME every 1 s (heartbeat)
  |             |       one frame in flight, next frame on ACK
  |             |       INFO with idle/boot flag: full repaint
  |             |
  +---- ACK timeout, or no packet from the device for 5 s
```

Every time the host enters READY it sends `TIME`, then its current
`BACKLIGHT`, `LED` and `ROTATE` settings, then a full frame.

## 9. Sizes and speed

At 921600 baud the link carries about 92 KB/s. Measured with
`glance-proto sizes` (wire bytes including framing):

| Frame | Bytes | Time on the link |
|---|---|---|
| Full frame, HUD screens from the gallery | 27 to 59 KB | 0.29 to 0.64 s |
| Flat colour | 2.2 KB | 24 ms |
| Noise (worst case, all RAW565) | 154.5 KB | 1.68 s |
| Typical animated diff (`kit`, 10 fps: sparkline, pulsing dot) | 2.0 to 2.2 KB | 22 to 24 ms |
| Page swipe, per frame (everything moves) | up to 41 KB | up to 0.45 s |

Small animations are cheap; anything that moves the whole screen (page
slides, scrolling, gradients that shift) costs a full frame each time and is
naturally dropped to a few frames per second by the ACK pacing.
