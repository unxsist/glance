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
| 0x10 | `SCROLL` | `offset:u16`, 0 to 319. Firmware 0.5+ (`features` bit 0): the panel shows its frame memory shifted sideways, see 5.1. |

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

`INFO` (34 bytes up to firmware 0.1, 38 from 0.2, 39 from an image for a
board other than the ESP32-2432S024; hosts treat missing trailing fields as
zero and ignore bytes past the ones they know):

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
| 25 | `features:u8` | bit 0 `scroll`: the device takes `SCROLL` (firmware 0.5+). Other bits 0. Was reserved and 0 before 0.5. |
| 26 | `uptimeMs:u32` | |
| 30 | `freeHeap:u32` | |
| 34 | `maxBaud:u32` | fastest rate `SPEED` may ask for; absent or 0: none (stay at 921600) |
| 38 | `board:u8` | which board the image is built for: 0 ESP32-2432S024 (2.4"), 1 ESP32-2432S028 (2.8"). Sent by the 2.8" image (firmware 0.4.0 and later builds for it); the 2.4" image leaves it off, and absent means 0. Hosts use it to name the board and to pick the image when flashing. |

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
- A bad `DRAW` is counted in the next `ACK`, as with every encoding, and
  the host then repaints the whole screen (section 5). **What it leaves on
  the panel depends on the firmware.** Firmware 0.4 ran the whole stream
  through its decoder without output first and drew nothing of a bad one.
  Firmware 0.5 draws while it inflates, in one pass: a stream that goes
  wrong has put every full 4096-byte window (2048 pixels) before the fault
  on the panel, in row order from the top of its rectangle, and nothing
  after it. A stream that fails before its first window is full, which
  includes every stream for 2048 pixels or fewer, still draws nothing.
  A stream with bytes left over after its last block, or one that ends
  exactly a window short of its rectangle, has drawn everything it held.
  The check pass cost a third of the decode time (see 10) to protect
  against something the link's CRC already catches: a damaged packet never
  reaches the decoder. What is left is a host that sends a wrong stream,
  and that costs one repaint.

**On the board** (`firmware/lib/glance_proto/src/glance_inflate.c`, written
for Glance, no ROM or library code): 11 KB of static memory and no heap.
4 KB of that is the history ring, which is also the output buffer: pixels go
to the panel 2048 at a time, each time the ring is full. The rest is two
sets of Huffman tables (a 10-bit lookup for literals and lengths, 8-bit for
distances, canonical tables behind them for longer codes): one for the
block being read, and since firmware 0.5 one for DEFLATE's fixed code,
built once and kept. Up to 0.4 (7.7 KB) the fixed tables were built again
for every stream that used them, and small rectangles nearly all do: that
was most of the 0.35 to 0.4 ms a `DRAW` cost whatever its size.

**On the host** (`Deflater` in `GlanceProtocol`): the system's zlib,
`deflateInit2` with level 9, `windowBits` -12 and `memLevel` 8. For each
rectangle the frame encoder compresses band by band (it tries a number of
rows, corrects it by how full the packet came out and tries again, usually
once or twice and at most five times per band) and sends every band in
whichever form gets it onto the panel sooner: DEFLATE565 when it is smaller
than RLE565/RAW565 by more bytes than the line carries in the time the
board needs to inflate it (`DeflateCost`: 0.749 ms and 0.284 us a pixel for
firmware 0.4, both passes, measured; 0.06 ms and 0.175 us a pixel for 0.5,
the fixed part an estimate). At 2 Mbaud that is 150 bytes for a small
rectangle on 0.4 and 12 on 0.5. A diff of a few pixels stays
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
`DRAW`s that go round the ring up to 37 times, bad `DRAW`s that draw
nothing and ones that leave windows on the panel, 400 damaged ones) must give the same pixels and counters in C and in Swift; the C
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
- repaints fully when `errors > 0` (a `DRAW` the device dropped, or since
  firmware 0.5 drew only the start of), after every handshake, and after an `INFO`
  with the `idle` or `boot` flag (an `idle` `INFO` that arrives while a full
  frame is in flight needs nothing more: that frame repaints everything);
- treats a missing `ACK` as a lost link: after `1 s + (frame bytes / 92160) s`
  it resyncs (see 8). Sequence numbers increment by one per frame and wrap at
  65535.

A frame with no changes is not sent at all.

### 5.1 Page slides by scrolling the panel

A page change that slides sideways used to be a row of full screens: at
2 Mbaud the line carries two or three of them in the 0.22 s the slide
lasts, so that is all the eye gets. Both panel controllers (ILI9341 and
ST7789) can instead show their frame memory shifted along the long side,
which costs one command of a few bytes. `SCROLL` (firmware 0.5+, announced
by `features` bit 0) exposes that:

    display column x shows frame-memory column (x + offset) mod 320

for `offset` 0 to 319. Nothing in memory moves, `DRAW` keeps addressing
frame memory whatever the offset, and the offset is not persisted.

**A slide to the left** (the new page comes in from the right) writes the
new page's columns into frame memory from left to right, a strip at a time,
and moves the offset to the end of what has been written. Step by step, for
strips of `w` columns starting at column `c`:

    DRAW  x=c y=0 w=w h=240   (one or more: a strip is cut into bands like any rectangle)
    SCROLL offset=(c + w) mod 320
    FRAME_END seq             -> ACK

With the offset at `c + w` the panel shows memory columns `c + w` to 319
(what is left of the old page) on its left and columns 0 to `c + w - 1`
(the new page so far) on its right. After the last strip the offset is 320,
sent as 0, and frame memory holds the new page. **A slide to the right** is
the mirror image: strips from right to left (`x = 320 - c - w`), the offset
counting down (`320 - c - w`).

Each step is an ordinary frame with an ordinary `ACK`, so flow control, the
error count and timeouts need nothing new.

**`DRAW` comes before `SCROLL`** inside a step, in both directions. Either
order shows something wrong for a moment, because the strip being replaced
is still on the panel when it is rewritten: `DRAW` first shows the new
strip at the edge where the old page is leaving, for as long as the board
needs to push the strip to the panel and read the 8-byte `SCROLL` behind it
(1 to 3 ms for a strip). `SCROLL` first would show the stale strip at the
edge where the new page comes in for the strip's whole time on the line as
well (another 1 to 15 ms). The shorter one wins. If a panel turns out to take a new
scroll offset only at the start of its next refresh, the wrong strip stays
up to a refresh (about 16 ms) either way and the order matters less; it can
be changed on the host alone.

**The offset goes back to 0** on `HELLO`, on `BYE`, whenever the device
shows a screen of its own (idle, boot, settings: `SCROLL` is ignored while
`idle`), and when the picture is turned (`ROTATE`, the BOOT button). A
`SCROLL` with an offset above 319 or a payload shorter than two bytes
changes nothing and is counted as an error in the next `ACK`. A device
without the feature ignores `SCROLL` like any unknown type.

**The host** (`BoardSession.slide(to:direction:)`) runs the slide when a
deck starts a sideways page change on a board with the feature; the deck
then draws no transition of its own for that board. The page that slides
in is the new page as rendered when the slide starts; frames rendered
meanwhile are held back and the first one after the slide is diffed
against that page. Boards without the feature, vertical slides and walls of
boards keep the transition the host renders. Every way out ends with the
offset at 0:

- an `ACK` with `errors > 0` during a slide: the slide is given up, and the
  next frame is `SCROLL 0` followed by a full repaint of the new page;
- a second page change during a slide: the rest of the first slide goes as
  one step, then the next slide starts from its page;
- a lost link or a board that reset: the handshake's `HELLO` resets the
  board and the full repaint after it shows the new page;
- a turned picture: the `INFO` with `idle` leads to the same repaint.

**Pacing.** A slide lasts about 0.24 s and the line is busy for all of it,
so its length is the page's own bytes and pixels plus a fixed cost for
every step. The host learns both from the `ACK`s (a first guess of 4 ms a
step and 45 bytes a column until then), fits as many steps as the time
allows, and makes the strips narrow evenly from wide to 4 columns, which is
an ease-out the link can carry. (A curve that starts at twice its average
speed asks for more columns a second than 2 Mbaud delivers.) A line too
slow for 12 steps in 0.24 s gets 12 steps and a longer slide.

What the panel shows, on the modelled link (`glance-proto timeline`: a real
session and virtual board, the measured board costs of section 10, 1 ms
assumed each way for the USB bridge; pages `kit-rows` to `kit-cockpit`):

| | Positions shown | Slide takes | Longest stand-still |
|---|---|---|---|
| 2 Mbaud, firmware 0.4, host up to 0.4.1 | 4 | 413 ms (401 to 426) | 112 ms |
| 2 Mbaud, firmware 0.4, this host (see 10) | 3 | 320 ms | 115 ms |
| 2 Mbaud, firmware 0.5, `link.slide` off | 3 | 301 ms | 106 ms |
| **2 Mbaud, firmware 0.5, panel scrolls** | **40** | **238 ms** | **20 ms** |
| 921600 baud, firmware 0.4, host up to 0.4.1 | 3 | 633 ms | 227 ms |
| 921600 baud, firmware 0.5, panel scrolls | 11 | 263 ms | 76 ms |
| Wi-Fi (354 KB/s, 3 ms each way assumed), host renders | 4 | 249 ms | 66 ms |
| Wi-Fi, panel scrolls | 23 | 237 ms | 17 ms |

"Positions" are the pictures between the old page and the whole new one,
the last included. Other page pairs give 22 to 47 positions at 2 Mbaud. A
step averages 550 bytes: 3.7 ms on the line, 0.5 ms to inflate and 0.8 ms
on the panel. It is used over Wi-Fi as well: a step waits for its `ACK`
like any frame, so a slow moment makes the next strips wider instead of
piling frames up.

The mapping from `offset` to the
controllers' scroll registers is derived from the two datasheets and
LovyanGFX's source (`firmware/src/display.cpp`, "Hardware scrolling") for
both rotations. If it is wrong for a panel, the picture is right after the
slide and wrong during it: the new page appears in pieces at the wrong edge
while the old one leaves the wrong way. `CONFIG` key 8 reverses it without
reflashing, and `"link": { "slide": false }` turns the feature off. The
firmware logs every slide: `slide: N steps in N ms (longest N ms), N px,
decode N us, panel N us`.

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
default calibration (one per board: the 2.8"'s XPT2046 has its own pins and
its own mounting) and the capacitive mapping are in `firmware/src/touch.cpp`.

## 7. Config keys

`CONFIG` exists for bringing up new hardware. Values are persisted in
flash (NVS); `-1` erases a key back to its default. The device answers with a
`LOG` line.

| Key | Meaning | Values | Applies |
|---|---|---|---|
| 1 | panel driver | 0 auto-detect, 1 ILI9341, 2 ST7789 | reboot |
| 2 | touch | 0 auto-detect, 1 none, 2 XPT2046, 3 CST820 (the 2.4" image only: the 2.8" has no capacitive controller and refuses 3) | reboot |
| 3 | panel colour inversion | 0 off, 1 on. On the 2.8" the BOOT step on the splash sets it too (see below) | reboot |
| 4 | panel colour order | 0 RGB, 1 BGR | reboot |
| 5 | RGB LED pins | 0 R4 G16 B17, 1 R4 G17 B16 | reboot |
| 6 | SPI write clock | MHz, 10 to 80 (default 40; the bus makes it 80 / n, so 41 to 79 run at 40) | now (firmware 0.5; reboot before). An experiment: see serial.md, "A faster panel clock" |
| 7 | idle timeout | seconds, 2 to 600 | now |
| 8 | scroll direction (firmware 0.5) | bit 0: reverse `SCROLL` in the normal rotation; bit 1: when turned 180 degrees. Default 0 | now |

Keys 1 and 3 can also be set on the board itself, for a panel that shows
nothing usable to talk to: a press of BOOT while the splash says `PRESS BOOT
NOW` steps to the next setting, saves it and restarts. The 2.4" image steps
the driver (auto, ILI9341, ST7789; the RGB LED lights white, red, green). The
2.8" image steps the driver and then the same three with the colours
inverted (white, red, green, then yellow, magenta, cyan), so a batch that
shows a negative picture is one press sequence away from the right one.

A program on the serial port can press BOOT too: on these boards DTR pulls
GPIO0 low ([serial.md](serial.md#boot-pressed-by-a-program)). So the press
must be a click (30 ms to 1 s; the choice follows half a second after the
release), and it only counts while nothing arrives on the serial port. Once
a byte arrives the LED goes out, the splash says `SERIAL PORT IN USE: BOOT
IGNORED` and presses do nothing until the splash is over. With a host
connected, set the keys with `CONFIG` instead.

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
  The long press is still sent but changes nothing on the board while bytes
  that make no valid packet arrive on serial (within 1.5 s): that is a program
  other than Glance on the port, which can hold BOOT down through DTR
  ([serial.md](serial.md#boot-pressed-by-a-program)).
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
the link as RLE565 and spends 0.02 to 0.14 s as DEFLATE565. A swipe the
host renders is still a full frame per step and is still paced by the
`ACK`s, at about twice the frame rate it had; firmware 0.5 scrolls sideways
swipes on the panel instead (section 5.1).

**What decoding costs the board** was measured on a real one (firmware
0.4.0, ESP32-D0WD-V3, ST7789 at 40 MHz SPI, 2 Mbaud): an hour of the
firmware's `deflate:` log lines, 767 samples of 100 `DRAW`s each, fitted by
least squares over the pixels in each sample.

| Step | Per `DRAW` | Per pixel | Full screen (76,800 px) |
|---|---|---|---|
| Check pass (firmware 0.4 only) | 349 us | 0.109 us | 8.4 ms |
| Inflate | 400 us | 0.175 us | 13.4 ms |
| Panel push (SPI, 40 MHz) | about 0 | 0.415 us | 31.9 ms |

So a full screen costs a 0.4 board 54 ms, against about 61 ms for its 12 KB
on the line at 2 Mbaud, and the board works while later packets arrive.
The panel is the largest part, not the decoder. In steady state that
board saw about 33 small `DRAW`s a second averaging 85 pixels each, where
the fixed 0.75 ms a `DRAW` is nearly everything.

Firmware 0.5 drops the check pass (see 4.2) and no longer rebuilds the
fixed Huffman tables for every stream, which was most of both fixed costs
(on the development machine a four-pixel stream went from 3.2 us to 0.05
us for each pass). Expected: 8.4 ms off
a full screen's 54 (the check pass), and a small `DRAW` at well under
0.1 ms instead of 0.75. The firmware keeps measuring: every 100
DEFLATE565 `DRAW`s it sends a `LOG` line
`deflate: 100 draws, N px, inflate N us, panel N us`
(firmware 0.4 also had `check N us`; `glance-proto monitor` shows it), and
after every page slide the `slide:` line of section 5.1.

**Where the time between two frames goes** (`glance-proto timeline`, the
modelled link of 5.1, 2 Mbaud):

- A full-screen frame of a slide the host renders is 18 to 20 KB: 93 to
  100 ms on the line. The board's 67 ms (0.4) or 38 ms (0.5) of decoding
  and panel time almost all overlap with that; 5 ms (0.4) or 2 ms (0.5) are
  left after the last byte. The `ACK` is back 1 ms later. The line is the
  cost, which is why a slide is better served by sending less (5.1) than
  by decoding faster.
- The host used to add its own waits: a frame was rendered by a 50 Hz timer
  and picked up by the session's 10 ms tick, so a change reached the line
  up to 30 ms late, and a frame of a transition showed where the slide was
  when the frame was rendered, a whole frame time before it was seen. Now
  the engine renders when the session can send, hands a frame over at once
  after a touch or a timer render, and draws a transition for the moment
  its frame will land (the measured time of the last large frame, at most
  0.13 s). A small change (17 x 5 pixels, 33 a second) reaches the panel in
  6.6 ms at the median instead of 22.4 ms; a slide the host renders ends
  after 301 to 320 ms instead of 413.

Not done, with what they would bring:

- *Encoding the next frame while one is in flight.* The host's encode time
  (18 ms for the median full screen in a debug build, see below) sits
  between an `ACK` and the next write. It is not in the model above. Worth
  measuring on a Mac in a release build first.
- *zlib level 6 instead of 9.* Less host time per band for a few percent
  more bytes; only matters if the encode time above turns out to.
- *Two frames in flight.* Would hide the 1 ms `ACK` turnaround and the
  bridge's latency: 2 ms of a 5 ms slide step, nothing for a full screen.
  It needs a rule for which frame an error belongs to.
- *The decoder's inner loops in IRAM.* The per-pixel inflate cost (0.175
  us) is flash-cached code, and a tenth of the panel's share.
- *A faster panel clock.* The panel is 0.415 us a pixel at 40 MHz, the
  largest cost on the board. 80 MHz would halve it if the panel and its
  wiring take it: an experiment, serial.md, "A faster panel clock".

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
and RLE565, 9.5 KB with JPEG and DEFLATE565 (`glance-sim cost media`).
