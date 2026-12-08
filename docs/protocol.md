# Glance wire protocol, version 1

The same packet stream also runs over Wi-Fi, inside an authenticated and
encrypted TCP connection; [wireless.md](wireless.md) describes that layer.

The Mac renders, the board displays. This document is the single source of
truth for the bytes on the USB serial link between the Glance host (the Mac
app, `GlanceProtocol` in Swift) and a board (the ESP32 firmware, whose decoder
is `firmware/lib/glance_proto`). Both ends, and the conformance test that
checks them against each other, are written from this page. Change this page
first.

## 1. Link

- USB serial through the board's CH340 bridge, **921600 baud, 8N1**, no flow
  control. That is 92160 bytes/s of payload at best. A board starts at
  921600 after a reset. A host whose port cannot do that rate sends `HELLO`
  at 460800, 230400 or 115200 and the board comes to it (firmware 0.3.2,
  section 9.1). After the handshake a host may ask for a faster rate
  (`SPEED`, section 9), and both ends fall back by themselves when that rate
  does not work.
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
| 0x0B | `BYE` | none. The host is going away: the device shows its idle screen now, and goes back to 921600 baud if it was faster. |
| 0x0C | `SPEED` | `baud:u32`. Firmware 0.2+: asks the device to switch line rates (see 9). Over Wi-Fi always answered with status 1. |
| 0x0D | `NET_JOIN` | Firmware 0.3+, **USB only**: network name, password, pairing key, host port and address hints; answered with `NET_STATUS`. See [wireless.md](wireless.md#messages). |
| 0x0E | `NET_FORGET` | Firmware 0.3+: forget the network and pairing key, Wi-Fi off; answered with an all-zero `NET_STATUS`. |
| 0x0F | `NET_QUERY` | Firmware 0.3+: answered with `NET_STATUS`. |

### Device to host

| Type | Name | Payload |
|---|---|---|
| 0x81 | `INFO` | see below |
| 0x82 | `ACK` | `seq:u16 errors:u16` |
| 0x83 | `TOUCH` | `phase:u8` (0 down, 1 move, 2 up), `x:u16 y:u16` logical, `rawX:u16 rawY:u16` |
| 0x84 | `BUTTON` | `button:u8` (0 = BOOT), `event:u8` (0 down, 1 up, 2 short press, 3 long press) |
| 0x85 | `LIGHT` | `level:u16` raw 12-bit ADC reading of the light sensor |
| 0x86 | `LOG` | `level:u8` (0 info, 1 warning, 2 error), UTF-8 text |
| 0x87 | `SPEED_REPLY` | `baud:u32 status:u8` (0 switching now, 1 rate not offered), the answer to `SPEED` (see 9) |
| 0x88 | `NET_STATUS` | Firmware 0.3+: the Wi-Fi state (never the password), on request and on every change. See [wireless.md](wireless.md#messages). |

`INFO` (34 bytes up to firmware 0.1, 38 from 0.2; hosts treat missing
trailing fields as zero):

| Offset | Field | Notes |
|---|---|---|
| 0 | `protocol:u8` | 1 |
| 1 | `fwMajor:u8 fwMinor:u8 fwPatch:u8` | firmware version |
| 4 | `width:u16 height:u16` | logical size, 320 x 240 |
| 8 | `panel:u8` | 0 unknown, 1 ILI9341, 2 ST7789, 255 virtual |
| 9 | `touch:u8` | 0 none, 1 XPT2046 (resistive), 2 CST820 (capacitive), 255 virtual |
| 10 | `uid:6 bytes` | the ESP32's factory MAC, stable per board |
| 16 | `maxPayload:u16` | 4096 |
| 18 | `flags:u8` | bit 0 `idle`: the screen does not show host content, repaint fully. bit 1 `boot`: first INFO since reset. bit 2 `timeSynced`. bit 3 `touchCalibrated` (a host calibration is stored). bit 4 `flipped` (rotated 180). bit 5 `wireless` (firmware has Wi-Fi, 0.3+). bit 6 `wirelessConfigured` (a network and pairing key are stored). |
| 19 | `encodings:u8` | bit per supported encoding id (bit 0 RAW565, bit 1 RLE565, bit 2 JPEG, bit 3 DEFLATE565). A host sends a board only encodings it lists. |
| 20 | `panelId:u32` | raw ID read from the panel (diagnostics) |
| 24 | `resetReason:u8` | `esp_reset_reason()` |
| 25 | `reserved:u8` | 0 |
| 26 | `uptimeMs:u32` | |
| 30 | `freeHeap:u32` | |
| 34 | `maxBaud:u32` | fastest rate `SPEED` may ask for; absent or 0: none (stay at 921600) |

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
| 2 | `JPEG` | baseline JPEG scan with fixed tables, see 4.1 (firmware 0.2+: `encodings` bit 2) |
| 3 | `DEFLATE565` | a raw DEFLATE stream of the RAW565 bytes, see 4.2 (firmware 0.4+: `encodings` bit 3) |

`RLE565` is PackBits over 16-bit pixels. Each run starts with a control byte
`c`:

- `c < 0x80`: a **literal** run; `c + 1` pixels (1 to 128) follow, 2 bytes each.
- `c >= 0x80`: a **repeat** run; one pixel follows, repeated `(c & 0x7F) + 2`
  times (2 to 129).

Runs may cross row boundaries (the Swift encoder happens not to). The runs
must add up to exactly `w * h`.

### 4.1 JPEG

RAW565, RLE565 and DEFLATE565 are exact. JPEG is lossy and only meant for photographic
content (photos, video, rendered art), where it is 5 to 20 times smaller. A
host must never send flat UI (text, icons, HUD panels) as JPEG; section 5
says how the Swift host decides. The data of a JPEG `DRAW` is

```
mode:u8 | qY:u8 | qC:u8 | scan…
```

- `mode`: 0 = 4:2:0 (one 16x16 MCU is four Y blocks, then one Cb, one Cr),
  1 = 4:4:4 (one 8x8 MCU is Y, Cb, Cr). Anything else is an error.
- `qY`, `qC` (1 to 100): IJG quality of the luma and chroma quantisation
  tables. Each is the ITU T.81 Annex K example table (K.1 for luma, K.2 for
  chroma) scaled the IJG way: `scale = q < 50 ? 5000 / q : 200 - 2q`, each
  entry `(base * scale + 50) / 100` in integer arithmetic, clamped to 1..255.
- `scan`: the entropy-coded segment of one baseline, sequential, Huffman
  coded JPEG scan of exactly `w x h` pixels, three components in the order Y,
  Cb, Cr, interleaved MCU by MCU, left to right, top to bottom; no markers
  and no restart intervals. Huffman tables are the Annex K.3 standard
  tables (DC and AC luma for Y, DC and AC chroma for Cb and Cr). DC
  predictors start at 0 for every `DRAW`. A 0xFF byte in the data must be
  followed by a stuffed 0x00. The last byte is padded with 1 bits (the
  device accepts any padding bits, but nothing beyond the last byte that
  holds scan bits: trailing data is an error).
- Partial MCUs at the right and bottom edge are coded whole; the pixels
  outside `w x h` are discarded (the Swift encoder fills them by repeating
  the edge pixels).
- `w * h` must be at most **16384** pixels (`GJ_MAX_PIXELS`): the device
  decodes a whole JPEG `DRAW` into a 32 KB buffer and only then draws it, so
  a malformed one draws nothing at all.

Decoding is part of the protocol, so that the virtual board shows exactly
what a real one does. Both `firmware/lib/glance_proto/src/glance_jpeg.c` and
`GlanceCore`'s `JPEGDecoder` do, operation for operation:

1. Dequantise: coefficient = value x table entry, clamped to -2048..2047.
   A DC difference category above 11, an AC size above 10, a run past
   coefficient 63, a code not in the table, or a DC value outside
   -2048..2047 makes the `DRAW` an error.
2. Inverse DCT: the IJG "islow" integer algorithm as written in stb_image
   (12-bit constants, `(x + 512) >> 10` after the column pass,
   `(x + 65536 + (128 << 17)) >> 17` after the row pass, clamped to 0..255;
   a column whose AC coefficients are all zero is `DC * 4`). See
   `idct_block` in `glance_jpeg.c` for the exact constants.
3. Upsample 4:2:0 chroma by repetition (each chroma sample covers 2x2
   pixels; no smoothing).
4. Colour: JFIF in 16.16 fixed point, with `cb, cr` minus 128:
   `R = Y + ((91881 cr + 32768) >> 16)`,
   `G = Y + ((-22554 cb - 46802 cr + 32768) >> 16)`,
   `B = Y + ((116130 cb + 32768) >> 16)`, each clamped to 0..255, then
   RGB565 by truncation as above.

Every `DRAW` decodes on its own: a host cuts a picture at MCU rows (and, for
a very wide picture, at MCU columns) into pieces that each fit one payload
and the 16384-pixel buffer, and codes each piece as its own scan.

`scripts/test-protocol.sh` checks all of this: `glance-proto conformance`
writes byte streams (photos, video, refinement, insets in UI, damaged and
malformed JPEG `DRAW`s) with the pixels the Swift `VirtualBoard` shows for
each, and the firmware's own parser and decoder, compiled for the host
(`firmware/host/replay.c`), must produce the same pixels bit for bit. It
also has both decoders read the same JFIF files, and fuzzes the C decoder
under AddressSanitizer and UndefinedBehaviorSanitizer (`FUZZ_ROUNDS`,
default 200000), then runs libFuzzer on whole `DRAW` packets
(`firmware/host/fuzz_draw.c`, `FUZZ_SECONDS`, default 20) when clang has
it. The board decodes whatever the host it is linked to sends: a host is
trusted with the board, over USB or an authenticated Wi-Fi link. Independently, `JPEGTests` (GlanceCoreTests) checks the
Swift encoder's tables byte for byte against libjpeg's (through ImageMagick)
and decodes in both directions against ImageMagick, when installed.

### 4.2 DEFLATE565

RLE565 only folds runs of one colour. Text, icons, borders and everything
that repeats from the row above compress far better with DEFLATE: over the
gallery's screens a full frame is about a third of its RLE565 size (section
10). Firmware 0.4+ decodes it and says so with bit 3 of `encodings`; older
firmware counts such a `DRAW` as an error, so a host sends it only to a board
that lists it.

The data of a DEFLATE565 `DRAW` is **one complete raw DEFLATE stream**
(RFC 1951; no zlib or gzip header and no checksum, the packet's CRC covers
it) that inflates to exactly `w * h * 2` bytes: the rectangle's pixels as
RAW565 sends them, row by row, two bytes a pixel, high byte first.

- **Every `DRAW` is a stream of its own.** It starts with a block header and
  ends with a final block; no history and no Huffman tables carry over to
  the next `DRAW`. A lost packet costs its own rectangle and nothing else.
- Stored, fixed-Huffman and dynamic-Huffman blocks are all allowed, in any
  number and order.
- **Window: 4096 bytes** (`GZ_WINDOW`, zlib `windowBits` 12). A match
  distance above 4096, or above the number of bytes the stream has produced
  so far, is an error. (zlib with this window never reaches further than
  3834.)
- The stream ends in the last byte of the data: the bits left in that byte
  are padding and may be anything, a whole byte after the final block is an
  error. So is a stream that ends early or gives fewer or more than
  `w * h * 2` bytes.
- Also errors: block type 3; a stored block whose length and its complement
  disagree; more than 286 literal/length or more than 30 distance codes; a
  code that is over-subscribed, or incomplete (except, as in zlib, a
  literal/length or distance code that is a single code of one bit, and a
  distance code with no codes at all); a length repeat with nothing before
  it or running past the count; no end-of-block code; a bit pattern no code
  owns; length symbols 286 and 287; distance symbols 30 and 31.
- **Size limit: the stream must fit one `DRAW`**, so at most
  `maxPayload - 9` = **4087 bytes** of compressed data. Nothing else is
  limited: one `DRAW` may cover the whole screen (a flat screen is about
  170 bytes). A rectangle whose stream would be longer is cut by the host
  into bands of whole rows, each compressed on its own so that each fits.
  Starting afresh for every band costs 1 to 3 % against one long stream
  (measured on the gallery).
- As with every encoding, a bad `DRAW` draws nothing and is counted in the
  next `ACK`. The device first runs the whole stream through its decoder
  without output (every check above, no copying) and only then inflates it
  to the panel.

**On the board** (`firmware/lib/glance_proto/src/glance_inflate.c`, written
for Glance, no ROM or library code): 7.7 KB of static memory and no heap.
4 KB of that is the history ring, which is also the output buffer: pixels go
to the panel 2048 at a time, each time the ring is full. The rest is the
Huffman tables (a 10-bit lookup for literals and lengths, 8-bit for
distances, canonical tables behind them for longer codes).

**On the host** (`Deflater` in `GlanceProtocol`): the system's zlib,
`deflateInit2` with level 9, `windowBits` -12 and `memLevel` 8. For each
rectangle the frame encoder compresses band by band (it tries a number of
rows, corrects it by how full the packet came out and tries again, usually
once or twice and at most five times per band) and sends every band in
whichever form is smaller on the wire, DEFLATE565 or RLE565/RAW565. A diff of a few pixels stays
RLE565; noise stays RAW565. `"link": { "deflate": false }` in the config
turns DEFLATE565 off for every board.

What a decoder takes is part of the protocol, so the virtual board does not
use zlib's inflate (which follows matches further back than 4 KB): `Inflate`
in `GlanceProtocol` is `glance_inflate.c` in Swift, function for function.
`scripts/test-protocol.sh` holds the two together: the C decoder inflates
1368 zlib streams of every block type and size around the window, and
hand-made ones (a distance of exactly 4096 and of 4097, an end-of-block-only
code, each malformed header); the `deflate-*` conformance streams (every
gallery screen full and animated, stored, fixed and dynamic blocks, large
`DRAW`s that go round the ring up to 37 times, refused `DRAW`s, 400 damaged
ones) must give the same pixels and counters in C and in Swift; the C
decoder is fuzzed under AddressSanitizer and UndefinedBehaviorSanitizer with
zlib as the reference (whatever it accepts, zlib must inflate to the same
bytes), and libFuzzer covers DEFLATE565 `DRAW`s too.

## 5. Frames and flow control

A frame is any number of `DRAW` packets followed by `FRAME_END(seq)`. The
device draws each `DRAW` as it arrives and answers `FRAME_END` with
`ACK(seq, errors)`, where `errors` counts packets dropped (framing, CRC or bad
`DRAW`) since its previous `ACK` or `HELLO`.

The host:

- keeps a copy of the last frame it sent and sends only what changed (dirty
  rectangles; per band the smallest of RAW565, RLE565 and, for a board that
  lists it, DEFLATE565, see 4.2);
- may send photographic regions as JPEG (4.1). The Swift host decides per
  16x16 tile and per frame: a changed tile is a candidate if at least half
  of it lies in a region the screen marked as a photo (`Canvas.markPhoto`;
  the media page and video do), or if it looks photographic by itself (at
  least 64 distinct RGB565 colours and at least 150 of its 240 horizontal
  neighbours differing) inside a connected area of at least 24 such tiles.
  Candidate tiles are merged into rectangles; a rectangle goes as JPEG only
  if that costs at most half its exact form (as RLE565/RAW565, also for a
  board with DEFLATE565), and everything else goes exactly. A lossy tile that changes again is resent whole (its "unchanged"
  pixels on the board are only approximate). Once lossy tiles have been
  still for 0.4 s the host resends them at quality 90 (or exactly, when that
  is cheap), at most about 14 KB per frame. Quality for moving pictures
  follows the measured ACK times, between 30 and 85, aiming at 10 frames/s.
  A host that never sends JPEG is fully conforming;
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
`BACKLIGHT`, `LED` and `ROTATE` settings, then (if it wants a faster line,
see 9) `SPEED`, then a full frame.

## 9. Line speed

921600 baud carries a full colour frame in a second at worst. The CH340 and
the ESP32's UART both run faster, but whether a given cable, hub and USB
port do is only known by trying, so a faster rate is negotiated after every
handshake, tried, and abandoned automatically. A board with firmware 0.2+
lists `maxBaud` in `INFO`; the rates are **921600, 1500000 and 2000000**
(the firmware offers up to 2000000). Nothing is persisted: every reset,
reconnect and `BYE` starts at 921600 again.

Exchange (host `H`, device `D`):

```
H: HELLO                          (921600)
D: INFO  maxBaud=2000000          (921600)
H: TIME, BACKLIGHT, ...           (921600)
H: SPEED 2000000                  (921600, nothing else in flight)
D: SPEED_REPLY 2000000, status 0  (921600, flushed out) then switches
H: switches, HELLO                (2000000)
D: INFO                           (2000000)  -> the host commits
H: full frame ...                 (2000000)
```

Device rules:

- `SPEED` with a rate it does not offer (not in the list above, or above
  its own `maxBaud`): `SPEED_REPLY(baud, 1)`, nothing changes.
- Otherwise `SPEED_REPLY(baud, 0)` at the old rate, wait until it has left
  the UART, switch, and drop any half-received frame.
- **Probation**: if no valid packet arrives within **1.5 s** of the switch,
  go back to 921600.
- After that, **2.5 s** without a valid packet (a host heartbeat comes
  every second), or `BYE`, or a reset: back to 921600.

Host rules (`BoardSession`):

- Only after a handshake, with no frame in flight, on a port that can change
  rates, and only for rates the device offers and the user allowed
  (fastest first). The default host setting is not to try at all (see
  `docs/serial.md`, "A faster line").
- No `SPEED_REPLY` within **0.5 s**: give up (the device, if it did switch,
  falls back by itself).
- Status 1: try the next slower rate, if any.
- Status 0: switch the port, send `HELLO` at the new rate (and again every
  0.25 s); the rate counts only once an `INFO` arrives at it. No `INFO` within
  **1.0 s**: back to 921600.
- Later, at the fast rate, a lost link resyncs as usual (section 8); if
  `HELLO`s at the fast rate go unanswered for **1.5 s**, back to 921600.
- Every fallback is a strike: the port goes back to 921600, the failed rate
  is not tried again on this connection, and the host handshakes afresh
  (the device is back at 921600 within 2.5 s and answers). After **two
  strikes** the host stops trying faster rates on this connection.

Frames are never lost in a fallback, only delayed: the handshake that
follows repaints fully. `docs/serial.md` has the timings the tests check.

### 9.1 Base rate

Not every USB bridge and driver can do 921600. Seen on 2026-12-08: a CH340
under macOS with Apple's driver carries 115200 and 460800 and nothing at
921600, in either direction; the same board runs 921600 on Windows. So the
rate a board listens for a host at, its **base rate**, is not fixed. It is
one of **921600, 460800, 230400, 115200**, and the board follows the host
(firmware 0.3.2; older firmware only ever listens at 921600):

- After a reset the base rate is 921600. Nothing is stored.
- Bytes that keep arriving without ever making a valid packet mean the host
  sends at another rate. The board then moves to the next base rate in the
  list, round and round, until a packet passes its CRC:
  - after 150 ms of such bytes when no packet has been valid at this rate
    yet;
  - after 1 s of them once one has (a working link is not dropped for a
    burst of noise);
  - bytes more than 1.5 s apart count as separate incidents, and a silent
    line moves nothing.
- `BYE` puts the board back in the first state: the next host is followed at
  once.
- A board that restarted and was brought to another rate by packets other
  than `HELLO` sends `INFO` with the boot flag there, because its boot `INFO`
  went out at 921600 where that host could not read it.

The host sends `HELLO` every 100 ms while it looks. With no `INFO` for 1.5 s
it moves to the next rate in the same list (4 s at a rate the board has
answered at on this connection, so a restarting board is waited for). The
board needs at most three hops of about 0.2 s, so it is at the host's rate
well within that time. After two rounds with no answer (no board, or older
firmware) the host keeps looking at one `HELLO` per 0.5 s and 3 s per rate.
The Glance engine remembers the rate per port while it runs.

`SPEED` works from any base rate: the faster rates are tried from it, and
"back to 921600" in the table above reads "back to the base rate". ACK
timeouts scale with the rate.

## 10. Sizes and speed

At 921600 baud the link carries about 92 KB/s, at 2000000 baud about
200 KB/s. A full frame as a board with firmware before 0.4 gets it (RLE565)
and as one with 0.4 does (DEFLATE565), in wire bytes including framing, and
the time those bytes take on the link. Measured with `glance-sim cost all`
(Neon theme) for the 22 screens pictured in `docs/img/screens`:

| Screen | RLE565 | DEFLATE565 | Ratio | RLE565 at 921600 | DEFLATE565 at 921600 | RLE565 at 2 Mbaud | DEFLATE565 at 2 Mbaud |
|---|---|---|---|---|---|---|---|
| `clock` | 27.4 KB | 8.6 KB | 3.2 | 297 ms | 93 ms | 137 ms | 43 ms |
| `clock-orbital` | 30.0 KB | 11.7 KB | 2.6 | 326 ms | 127 ms | 150 ms | 59 ms |
| `clock-binary` | 18.9 KB | 5.1 KB | 3.7 | 205 ms | 56 ms | 94 ms | 26 ms |
| `clock-night` | 4.7 KB | 1.2 KB | 4.0 | 51 ms | 13 ms | 24 ms | 6 ms |
| `vitals` | 36.9 KB | 10.2 KB | 3.6 | 400 ms | 111 ms | 184 ms | 51 ms |
| `burn` | 39.6 KB | 12.6 KB | 3.1 | 430 ms | 137 ms | 198 ms | 63 ms |
| `pulse` | 20.3 KB | 5.1 KB | 4.0 | 220 ms | 56 ms | 102 ms | 26 ms |
| `radar` | 35.2 KB | 12.8 KB | 2.7 | 382 ms | 139 ms | 176 ms | 64 ms |
| `matrix` | 10.2 KB | 2.6 KB | 3.9 | 110 ms | 28 ms | 51 ms | 13 ms |
| `life` | 8.7 KB | 1.3 KB | 6.9 | 94 ms | 14 ms | 43 ms | 6 ms |
| `focus-running` | 21.1 KB | 8.6 KB | 2.4 | 229 ms | 94 ms | 106 ms | 43 ms |
| `focus-done` | 22.3 KB | 8.3 KB | 2.7 | 242 ms | 90 ms | 111 ms | 42 ms |
| `deck` | 42.7 KB | 12.2 KB | 3.5 | 464 ms | 132 ms | 214 ms | 61 ms |
| `deck-custom` | 42.1 KB | 12.2 KB | 3.4 | 457 ms | 133 ms | 211 ms | 61 ms |
| `deck-approve` | 32.4 KB | 6.6 KB | 4.9 | 351 ms | 71 ms | 162 ms | 33 ms |
| `deck-failed` | 42.1 KB | 12.2 KB | 3.4 | 456 ms | 133 ms | 210 ms | 61 ms |
| `playing` | 40.0 KB | 13.2 KB | 3.0 | 434 ms | 143 ms | 200 ms | 66 ms |
| `playing-color` | 43.0 KB | 15.3 KB | 2.8 | 467 ms | 166 ms | 215 ms | 77 ms |
| `playing-idle` | 38.5 KB | 11.1 KB | 3.5 | 418 ms | 121 ms | 192 ms | 56 ms |
| `media-empty` | 23.2 KB | 7.2 KB | 3.2 | 252 ms | 78 ms | 116 ms | 36 ms |
| `media-gif` | 31.1 KB | 7.1 KB | 4.4 | 338 ms | 77 ms | 156 ms | 36 ms |
| `media-holo` | 15.6 KB | 6.2 KB | 2.5 | 169 ms | 67 ms | 78 ms | 31 ms |
| **these 22 together** | 626.0 KB | 191.4 KB | 3.3 | 6.79 s | 2.08 s | 3.13 s | 0.96 s |
| all 92 gallery screens together | 3185.1 KB | 1083.5 KB | 2.9 | 34.6 s | 11.8 s | 15.9 s | 5.4 s |

Over all 92 the ratio runs from 1.7 (a photograph sent exactly) to 6.9, with
3.1 in the middle. The densest HUD page (`kit-avatars`, sixteen painted
portraits) goes from 59.3 to 27.0 KB.

Other frames (`glance-proto sizes`):

| Frame | RLE565 | DEFLATE565 | DEFLATE565 at 921600 | at 2 Mbaud |
|---|---|---|---|---|
| Flat colour | 2.2 KB | 0.2 KB | 2 ms | 1 ms |
| Noise (worst case: RAW565 either way) | 154.5 KB | 154.5 KB | 1.68 s | 0.77 s |
| Typical animated diff (`kit`, 10 fps: sparkline, pulsing dot) | 2.0 to 2.2 KB | 1.5 to 1.6 KB | 17 ms | 8 ms |
| Page swipe `kit` to `kit-rows`, largest frame (everything moves) | 41.2 KB | 18.6 KB | 202 ms | 93 ms |
| The same swipe, all 9 frames | 237.5 KB | 109.1 KB | 1.18 s | 0.55 s |

Small animations were cheap already and gain a quarter. What used to be
slow is anything that repaints most of the screen (a page change, a swipe,
a tap that redraws a page): at 2 Mbaud such a frame spent 0.15 to 0.3 s on
the link as RLE565 and spends 0.02 to 0.14 s as DEFLATE565. A swipe is
still a full frame per step and is still paced by the `ACK`s, at about
twice the frame rate it had.

**What decoding costs the board** is an estimate: none of this has run on
hardware yet. The C decoder, built for the development machine (x86-64,
`gcc -O2`; `scripts/test-protocol.sh` prints the figure), checks and
inflates the gallery's full frames at about 420 MB of pixels a second (the
check alone 980, the inflate alone 730; 330 together at `-Os`, which the
firmware is built with). An ESP32 at 240 MHz is somewhere between 50 and
100 times slower on code like this. That puts a full frame (154 KB of
pixels) at very roughly **20 to 50 ms** for check and inflate together,
next to about 31 ms to clock the same pixels into the panel at its 40 MHz
SPI rate and 60 ms on the link at 2 Mbaud for a 12 KB frame. So decoding
should cost less than the bytes it saves (an RLE565 frame of 40 KB is
200 ms on the same link), but it is not free, and the board decodes while
later packets queue in its 16 KB receive buffer. The firmware measures the
real thing: every 100 DEFLATE565 `DRAW`s it sends a `LOG` line
`deflate: 100 draws, N px, check N us, inflate N us, panel N us`
(`glance-proto monitor` shows it).

**On the host** every band is a stream of its own, so its size is only
known by compressing it, and a full frame costs more than one pass of zlib
at level 9: over 90 gallery screens 2.7 times the frame on average and
4.6 times at most (8.5 calls on average, a guess and a correction for each
of two to seven bands). That is 18 ms for the median screen and 32 ms for
the slowest on the development machine (one thread, debug build), against
60 ms on the link for a 12 KB frame at 2 Mbaud.

With JPEG (`glance-sim linkcost --no-deflate`, 921600 baud, 10 s at 10
frames/s asked; measured for firmware 0.2, so "Exact" is RLE565):

| Content | Exact | With JPEG |
|---|---|---|
| Photo slideshow (media page, 3 s a photo), first frame | 61.6 KB, 0.67 s | 8.2 KB, 0.09 s |
| Video, camera pan (`desk-pan`) | 1.4 frames/s, 66 KB a frame | 10 frames/s (the target), 4.8 KB a frame |
| Video, busy fractal zoom (`mandel`) | 1.0 frames/s, 99 KB a frame | 9.7 frames/s, 8.8 KB a frame |
| Scrolling UI (a mirrored window) | 2.6 frames/s, 35 KB a frame | the same: UI stays exact |
| Every HUD page (`glance-sim cost all`) | | byte for byte the same |

At 2000000 baud the scrolling window gets 5.7 frames/s and the fractal
video 10.

DEFLATE565 leaves JPEG's rules alone (a region still goes as JPEG only if
that costs at most half its RLE565 form) and shrinks what stays exact
around a picture: the media page's first frame today is 11.6 KB with JPEG
and RLE565, 9.5 KB with JPEG and DEFLATE565 (`glance-sim cost media`). The
video and scrolling rows above have not been measured again.
