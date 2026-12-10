# Boards on Wi-Fi

From firmware 0.3.0 a board can run on Wi-Fi: set it up once over USB, then
power it from any USB charger on the same network and it behaves exactly as
on the cable (pages, touch, themes, brightness, the studio, `glancectl`).
Plug the cable back in and it moves to USB within a second; pull it and it
is back on Wi-Fi a few seconds later. A board on both appears once.

The packet stream is the one in [protocol.md](protocol.md), carried in an
authenticated, encrypted TCP connection that the board opens to the host.

- [Setting a board up](#setting-a-board-up)
- [How it works](#how-it-works): who dials, discovery, the handshake, records
- [Threat model](#threat-model): what an attacker on your network can and cannot do
- [Cryptography](#cryptography): the libraries on each side, and how each property is met
- [Host settings](#host-settings) and [API](#api)
- [Testing without a board](#testing-without-a-board) and [measurements](#measurements)
- [Firmware cost](#firmware-cost)
- [Troubleshooting](#troubleshooting)
- [Checklist: a board on Wi-Fi, step by step](#checklist-a-board-on-wi-fi-step-by-step)

## Setting a board up

The board must be on USB, running firmware 0.3.0 or later, and seen by the
host (the desktop app, the Mac menu bar app, or `glanced`). In the
[desktop app](desktop-app.md) it is **Boards**: pick the board, press **Set up**
under **Connection**, type the network name and password, and press **Send to**
the board. From a terminal:

```sh
glancectl wifi setup --ssid ExampleNet            # asks for the password
glancectl wifi setup --ssid ExampleNet --password-stdin < password.txt
GLANCE_WIFI_PASSWORD=... glancectl wifi setup --ssid ExampleNet
glancectl wifi setup --ssid CafeOpen --open       # a network without a password
glancectl --board Left wifi setup --ssid ExampleNet --hint 192.0.2.10
```

The host makes a fresh 32-byte pairing key, keeps it (see
[Host settings](#host-settings)), and sends the network name, the password,
the key, its port and up to four of its own addresses to the board over the
cable. The board stores them in flash and joins at once; its idle screen and
`glancectl wifi` show the progress:

```
$ glancectl wifi
host: listening on 0.0.0.0:47478, 1 paired board(s)
Left [240ac4123456]: link usb, STANDBY (USB), network ExampleNet, address 192.0.2.20, -54 dBm, paired here
```

`STANDBY (USB)` means Wi-Fi is up and waiting: while a host talks over USB
the board never dials. Unplug it and power it anywhere on that network.

- The network must be 2.4 GHz (the ESP32 has no 5 GHz radio), WPA2 or WPA3
  personal, or open. Enterprise (802.1X) networks and captive portals are
  not supported.
- `--hint ADDR` (repeatable) names the host addresses the board asks
  directly besides broadcasting. By default the host sends up to four of
  its own IPv4 addresses (home-network ranges first, container bridges
  last). They only matter where broadcasts do not get through.
- The password is sent once, over the cable, and stored on the board only.
  Nothing returns it: not `glancectl wifi`, not the API, not the board's
  `NET_STATUS`, not a log line.
- Setting up again replaces the network and the key.

To undo:

```sh
glancectl wifi forget     # the board forgets network and key, Wi-Fi off (works over USB or Wi-Fi)
glancectl wifi unpair     # this host forgets the key: a lost or stolen board can no longer connect
```

On the board itself: press BOOT to reach the **NETWORK** idle page (second),
then hold the *HOLD TO FORGET* button for three seconds, or hold BOOT on that
page (boards without touch). The page also shows the state, network,
address, signal, host, link counts and the last error.

A board that was never set up never turns its radio on.

## How it works

### Who dials

The board dials the host. Boards are the ones that move (between
power sockets, networks, USB and Wi-Fi), they know when they need a host,
and a board without a listening socket has nothing to attack. The host
listens on **TCP and UDP port 47478** (configurable) once at least one board
is paired.

### Board states

| State | On the board | Means |
|---|---|---|
| `OFF` | WI-FI OFF | not set up; the radio is off |
| `JOINING` | JOINING | asking the access point; gives up after 20 s |
| `NO NETWORK` | NO NETWORK | joining failed; retries after 5 s, doubling to 60 s |
| `LOOKING FOR HOST` | LOOKING FOR HOST | on the network, finding the host (below) |
| `CONNECTING` | CONNECTING | dialling; 4 s timeout |
| `CHECKING PAIRING` | PAIRING CHECK | the handshake; 5 s timeout |
| `ONLINE` | ONLINE | carrying the packet stream |
| `HOST REJECTED BOARD` | HOST REJECTED BOARD | the host does not hold this board's key; retries every 30 s |
| `UPDATE NEEDED` | UPDATE NEEDED | the board and the host speak different versions of the link (see [Versions](#versions)); retries every 30 s |
| `STANDBY (USB)` | STANDBY (USB) | a host talks over USB; Wi-Fi waits |

The state machine is `firmware/lib/glance_net/src/gn_net.c`: plain C with
no platform calls, the same file on the board and in the desktop tests.

### Finding the host

The board does not need to know where the host is; addresses change.

1. **Last host first.** If it was online before, it dials that address and
   port at once (a board restarting next to a host that did not move is
   back in about a second).
2. **Ask.** Otherwise, and when that dial fails, it sends a 24-byte UDP
   *query* to the broadcast address 255.255.255.255, to each hint and to
   the last host, on the host's port: once a second five times, then every
   3 s.
3. **Offer.** A host that holds this board's key answers with a 38-byte
   *offer*: its TCP port, and a tag (HMAC-SHA256 under the pairing key over
   the query's nonce, the board id and the port) that proves it holds the
   key. The board dials the offer's source address. Hosts ignore queries
   from boards they did not pair, answer one query (board, nonce, source
   address) at most four times a second, and send at most 256 offers a
   second in all.

| Query (board to host, UDP) | Bytes |
|---|---|
| `"GLNC"`, discovery version 1, type 1 | 6 |
| board id (the ESP32's MAC) | 6 |
| nonce (fresh every third query) | 8 |
| key id: HMAC(key, "glance key id"), first 4 bytes | 4 |

| Offer (host to board, UDP) | Bytes |
|---|---|
| `"GLNC"`, discovery version 1, type 2 | 6 |
| board id, nonce (echoed) | 6 + 8 |
| TCP port, u16 little-endian | 2 |
| HMAC(key, "glance offer" \|\| the 22 bytes above), first 16 | 16 |

Discovery stays version 1 whatever the version of the link, so a board and
a host of different versions still find each other and the handshake can
tell them which one to update.

A link that ends in the handshake or within 5 s of opening (a host that
hangs up at once) makes the next round wait 1 s, doubling to 30 s; a link
that lasted resets it.

### The handshake

Three messages on the new TCP connection, then records:

| Message | Contents |
|---|---|
| HELLO1, board, 32 bytes | `"GLNK"`, version 1, flags 0, board id, key id, 16-byte board nonce `nb` |
| HELLO2, host, 38 bytes | `"GLNK"`, version 1, status (0 ok, 1 unknown board, 2 refused, 3 other version), 16-byte host nonce `nh`, tag `tH` |
| FINISH, board, 16 bytes | tag `tB` |

```
prk  = HKDF-Extract(salt = nb || nh, ikm = pairing key)
okm  = HKDF-Expand(prk, "glance wifi v1" || board id, 96)
kc, k_board_to_host, k_host_to_board = okm[0:32], okm[32:64], okm[64:96]
tH   = HMAC(kc, "host"  || HELLO1 || HELLO2[0:22])[0:16]
tB   = HMAC(kc, "board" || HELLO1 || HELLO2)[0:16]
```

The host proves the key first (`tH`), so a board never sends anything
encrypted to an impostor; the board proves it second (`tB`), so a host
never accepts a board without the key. Both nonces are fresh, so every
connection has its own keys and a recorded connection cannot be played
again. Tags are compared in constant time.

### Versions

The first six bytes of HELLO1 and HELLO2 (magic, version, flags or status)
keep their place in every version of the link, and each side reads them
before anything else. A host that meets a board of another version answers
with a 38-byte HELLO2 that carries its own version and status 3, then
closes. The board shows UPDATE NEEDED (`lastError` 7) and tries again every
30 s; the host logs which side to update: *update the board's firmware over
USB* or *update Glance on this computer*.

There is no fallback: a host never speaks an older version to a board, and
there is no unencrypted mode, so nobody on the network can talk either side
into a weaker link. The link described here is version 1. Its bytes are the
same as in every release since firmware 0.3.0 (a recorded transcript in the
tests pins them), so boards and hosts of those releases work together.

### Records

```
length:u16 LE (1..4096) || ChaCha20-Poly1305(key for this direction, nonce, aad = length)(data) || tag:16
nonce = 4 zero bytes || sequence:u64 LE   (0, 1, 2 ... per direction)
```

The data is the ordinary COBS packet stream. A record that fails its tag
(damaged, injected, replayed, out of order, from another connection) closes
the connection; the board reconnects. No byte of such a record is used: on
the computer the library checks the tag before it returns any plaintext; on
the board Mbed TLS decrypts in place, checks the tag in constant time and
wipes the buffer when it fails. The host seals each write as one record; the
board sends records of at most 512 bytes (its packets are small).

### USB wins

A board answers one host at a time. While a host sends valid packets over
USB (within the last 5 s, and not after `BYE`) the board closes its Wi-Fi
link and does not dial; when USB goes quiet it dials. On the host, a Wi-Fi
link for a board whose USB link is live is refused, and a USB link that
appears for a board on Wi-Fi replaces it. Board identity is the ESP32's MAC
either way, so the board keeps its name, pages and settings.

### Pacing and liveness

The host sends one frame at a time and the next after the ACK, so the frame
rate follows what the link really delivers: the measured rate feeds
`capacityFPS` (`glancectl play`'s `linkFPS`) and lossy JPEG quality, exactly
as on USB. On Wi-Fi a missing ACK waits 2.5 s (1 s on USB) before a full
repaint, since Wi-Fi stalls for a few hundred milliseconds now and then.

The board reports the light sensor every 2 s, so a quiet screen still shows
signs of life. The host closes a Wi-Fi link that sent nothing for 8 s
(`deadAfter`), or whose unsent backlog passes 512 KB, without blocking any
other board (each link has its own I/O thread). The board drops a link that
brought nothing for 10 s (the host's heartbeat is 1 s).

### Messages

New in firmware 0.3.0 (the tables in [protocol.md](protocol.md) list them too):

| Type | Name | Payload |
|---|---|---|
| 0x0D | `NET_JOIN` | `ssidLen:u8 ssid passLen:u8 pass key:32 port:u16 nHints:u8 hints:4×n` (addresses as a.b.c.d bytes). **Refused over Wi-Fi.** Answered with `NET_STATUS`. |
| 0x0E | `NET_FORGET` | none. Answered with an all-zero `NET_STATUS` (off, not set up), then the radio goes off. |
| 0x0F | `NET_QUERY` | none. Answered with `NET_STATUS`. |
| 0x88 | `NET_STATUS` | `state:u8 configured:u8 rssi:i8 address:4 host:4 hostPort:u16 keyId:4 lastError:u8 connects:u16 drops:u16 ssidLen:u8 ssid`. Also sent on every change. No password. |

`state` numbers the board states in the order of the table above (0 off ...
8 standby). `lastError`: 0 none, 1 malformed handshake, 2 unknown board, 3
refused, 4 authentication failed, 5 bad record, 6 the board's crypto library
failed, 7 the host speaks another version (UPDATE NEEDED). INFO flag bit 5 says the
firmware has Wi-Fi, bit 6 that it is set up. `SPEED` arriving over Wi-Fi is
answered "not offered".

## Threat model

The setting: a home or office network where the host (a Mac, Linux or
Windows computer) and the boards share a Wi-Fi network with other devices.

**Assume an attacker on the same network** (a guest, a compromised device,
anyone with the Wi-Fi password, which on WPA2-personal is enough to read
other clients' traffic). They can see, drop, delay, reorder, replay and
inject any packet, reach the host's port, and send boards anything.

What they **cannot** do, short of obtaining a pairing key:

- **Read what boards show or what is touched.** Screens can carry agent
  output, file names, approval prompts; every byte after the handshake is
  encrypted with keys fresh for the connection.
- **Inject or change frames, touches or button presses.** This matters most:
  a forged tap could approve an agent's shell command in the cockpit. Every
  record is authenticated; replayed, reordered, dropped or altered records
  close the link.
- **Pose as a board** (to receive screens or send touches), even knowing its
  id and key id (both visible in queries): the host only opens a link after
  the board proves the key. Failed handshakes back off that address (2 s,
  doubling to 60 s). A link is bound to the id proven in the handshake: a
  board whose INFO packet then claims another id is disconnected, so the key
  of one board cannot be used to pose as another.
- **Pose as the host** (to show a board their own content or lure it away):
  offers are tagged with the key, and the board checks the host's proof
  before it sends anything.
- **Replay a recorded connection**, or splice records between connections:
  nonces from both sides go into every connection's keys.
- **Learn the Wi-Fi password or the pairing key from the network**: they only
  ever travel over the USB cable. `NET_JOIN` is refused over Wi-Fi; the
  setup API takes the password only from the same machine.

What they **can** do:

- **Deny service.** Jam or deauthenticate Wi-Fi, reset TCP connections, flood
  the port. The host bounds the damage (16 pending handshakes, 5 s each, the
  oldest dropped first; per-address backoff after a failed handshake; offers
  limited per query and in all), and a board keeps retrying, but nothing on
  a shared network can guarantee delivery. Some of it needs no flood:
  - The address a board dials is the offer's source address, which the
    offer's tag does not cover. An attacker who copies a valid offer can
    make a board dial them and relay the connection to the real host: they
    still cannot read or change anything (the handshake is end to end), but
    they can drop the link when they like, and the board remembers their
    address as the host's until it next fails to dial it.
  - The host's "unknown board" and "refused" answers in HELLO2 carry no tag
    (the host may not hold the key to make one). Anyone who can answer a
    board's dial can make it show HOST REJECTED BOARD and wait 30 s.
  - The 16 pending handshakes are shared by every address: a single
    address that keeps opening connections and never speaks can push a
    board's handshake out. On loopback a board still got through such a
    flood (the board's HELLO1 arrives before 16 new connections do); on a
    slow Wi-Fi link it may not.
- **Watch traffic patterns**: when screens change and roughly how much
  (sizes and timing are not hidden), and that a Glance host and board are
  there (board id and key id in queries, the open port).

Outside the network attacker:

- **Physical access to a board** gives everything on it: the Wi-Fi password
  and the pairing key sit in flash unencrypted (as on most ESP32 devices
  without flash encryption; `esptool read_flash` reads them). With the key,
  someone can decrypt traffic they recorded earlier (there is no forward
  secrecy: no Diffie-Hellman, which would cost the board a bignum library
  and a few hundred milliseconds per connection) and impersonate that board
  (only that one) or the host to that board. A board's taps are trusted
  like a USB board's: whoever holds a paired board, or its key, can tap
  APPROVE on an agent permission prompt that board shows, from anywhere on
  the network. Anyone holding a board can also re-pair it over USB:
  possession is ownership. If a board is lost: `glancectl wifi unpair`
  (it can no longer connect, and a link it has open is closed at once), and
  change the Wi-Fi password.
- **Forgetting does not scrub the board's flash.** `glancectl wifi forget`
  and the board's HOLD TO FORGET delete the network and the key, but flash
  storage marks entries deleted rather than overwriting them at once:
  someone who later reads the chip may still find them. Before giving a
  board away, unpair it on the host and change the Wi-Fi password, or erase
  its flash completely when you flash it.
- **The host's key file** is readable by any process running as you, like
  the control API token next to it. On macOS and Linux it is written to a
  temporary file created with mode 0600 by `open(2)` and renamed into place,
  so it is never readable by other users, not even while it is written; a
  keys file found readable by others (copied, restored from a backup) is
  made private again when Glance loads it. On Windows it lives in
  `%LOCALAPPDATA%\Glance\State\` with an access list of its own (your
  account, SYSTEM and Administrators), and a copied file that others could
  read is made private again in the same way.
- **The control API**: with `--lan`, a token holder elsewhere can forget or
  unpair boards, but not set one up (setup needs the request to come from
  the same machine, since it carries the Wi-Fi password).

## Cryptography

Glance implements none of the cryptography itself. Each side calls a
widely used library:

| Where | Library | Notes |
|---|---|---|
| Board (ESP32) | **Mbed TLS** 2.28, as shipped with ESP-IDF 4.4 (Arduino core 2.0.17) | HMAC-SHA256 runs on the chip's SHA-256 accelerator. The prebuilt library leaves out ChaCha20, Poly1305, ChaCha20-Poly1305 and HKDF, so the firmware compiles those four modules from Mbed TLS 2.28.7's own source, unchanged and checksummed (`firmware/lib/mbedtls_chachapoly_hkdf`). |
| macOS | **CryptoKit** | |
| Linux | **OpenSSL**'s libcrypto (1.1.1 or 3.x) | the library that also carries the printer page's TLS |
| Windows | **CNG** (bcrypt.dll) | ChaCha20-Poly1305 arrived in CNG with build 20142: Wi-Fi boards need Windows 11 or Windows Server 2022 |

Random numbers come from the board's hardware generator (a true random
source while the radio is on, as it is when the board makes its handshake
nonce) and from the computer's system generator (arc4random, getrandom or
BCryptGenRandom).

Glance's own code builds the messages above, counts records and compares
tags with the library's constant-time comparison. The calls are in
`firmware/lib/glance_net/src/gn_crypto.c` on the board and
`app/Sources/GlanceProtocol/Wireless/WirelessCrypto.swift` on the computer.
Before it listens for boards or pairs one, the computer checks its library
against known answers (RFC 4231, RFC 5869 and RFC 8439 vectors). If the
library lacks an algorithm (Windows 10) or gives a wrong answer, Glance does
not offer Wi-Fi and says why in `glancectl wifi` and in the apps' Wi-Fi views.

Both sides are tested against the RFC vectors, against Python's `hmac` and
OpenSSL on random inputs (`firmware/host/crosscheck.py`), and against a
recorded transcript of a whole connection, which pins every byte on the
wire. The board's wireless state machine and its DRAW and JPEG decoders are
fuzzed under ASan/UBSan, by mutation and with libFuzzer
(`firmware/host/fuzz_*.c`).

Why not TLS: a pairing key shared over the cable needs no certificates, and
TLS would cost the board some 40 KB of heap per connection. Why
ChaCha20-Poly1305 rather than AES-GCM: it is fast and constant-time in
software on the ESP32, whose AES unit would still leave GCM's GHASH in
software.

How the design meets each property:

- **Nonces never repeat under a key.** Every connection derives fresh keys
  from 16-byte random nonces of both sides, and each direction has its own
  key. Record nonces count from 0 in each direction with a 64-bit counter.
  A reconnect restarts the counters, but under new keys, so no key and
  nonce pair is ever used twice.
- **Replay and reordering.** The sequence number is not sent; the receiver
  expects the next one, so a repeated, dropped, reordered or spliced record
  fails its tag and closes the link. A replayed handshake derives other
  keys (the host's nonce is new) and its records fail.
- **Key separation.** The handshake key `kc` only makes the two handshake
  tags, which carry different labels ("host", "board"). Each direction's
  records have their own key. The pairing key itself is used only as HKDF
  input and for two HMACs with their own labels ("glance key id",
  "glance offer"). The derivation's info binds the link version and the
  board id.
- **The pairing key.** 32 bytes from the computer's system generator, made
  fresh for every setup, one per board, and sent only over the USB cable
  (`NET_JOIN` is refused over Wi-Fi). It is stored in the host's key file
  (see the threat model above) and in the board's flash, which is not
  encrypted.
- **No downgrade.** There is no unencrypted mode, no choice of cipher and no
  fallback to an older version ([Versions](#versions)). A status other than
  0 in HELLO2 ends the connection; it never leads to a weaker one.
- **Constant time.** Tags are compared with the libraries'
  constant-time comparisons (`mbedtls_ct_memcmp`, `timingsafe_bcmp`,
  `CRYPTO_memcmp`; CNG has none, so on Windows a loop that ORs the XOR of
  every byte, without branches on the data). Record tags are checked inside
  the AEAD calls.
- **One compromised board.** Its key opens only its own link: keys are per
  board, and the host binds each link to the id proven in the handshake.
  It cannot read, pose as or disturb another board beyond the denial of
  service anyone on the network has. `glancectl wifi unpair` revokes it on
  the host at once.
- **An active attacker during the handshake.** The host proves the key
  first, the board second, and the keys depend on both nonces, so a
  man in the middle can relay the connection but neither read nor change
  it. What they can do without the key (answer "unknown board", copy an
  offer from another address) is listed under denial of service above.

## Host settings

In the config file (`~/.config/glance/config.json`, or `--config`):

```json
"wireless": {"enabled": "auto", "port": 47478, "bind": "0.0.0.0", "deadAfter": 8}
```

- `enabled`: `"auto"` (default) listens once a board is paired; `true`
  always; `false` never (boards can still be set up, but will not connect).
- `port`: TCP and UDP. `0` picks a free port, sent to boards at setup (they
  follow it only after setting up again).
- `bind`: the TCP address. UDP always binds every interface, because
  broadcasts only reach a wildcard socket.
- `deadAfter`: seconds without a byte from a board before its link is
  closed (1 to 120).

Pairing keys live in `$XDG_STATE_HOME/glance/wireless-keys.json`
(`~/.local/state/glance/` by default; on Windows
`%LOCALAPPDATA%\Glance\State\wireless-keys.json`), or next to the config file when
`--config` is given, or at `$GLANCE_WIRELESS_KEYS`. Mode 0600; Glance makes
the file private again if it finds it readable by others.

If the port is taken, the host logs it, `glancectl wifi` shows the error,
and it tries again every 5 s.

## API

Engine (`GlanceEngine`, for the apps and the studio):

```swift
engine.wirelessHostStatus                 // WirelessHostStatus: running, port, bind, error, pairedBoards, stats
engine.wirelessBoards                     // [BoardWirelessInfo]: link (usb/wifi/virtual/none), firmwareSupportsWireless,
engine.wirelessInfo(boardID)              //   pairedHere, status (WirelessStatus), keyMatches, address
engine.setUpWireless(boardID, ssid:, password:, hints: nil) { Result<WirelessStatus, WirelessSetupError> in }
engine.forgetWireless(boardID) { result in }
engine.unpairWireless(boardID)
engine.refreshWireless(boardID)           // asks the board for a fresh NET_STATUS
```

Completions run on the engine queue; `setUpWireless` and `forgetWireless`
wait up to 4 s for the board's confirmation. Errors: `noSuchBoard`,
`notConnected`, `notOnUSB`, `firmwareTooOld(version)`, `invalid(reason)`
(also when this computer's crypto library cannot run the link), `noAnswer`. Snapshots of boards on Wi-Fi have `kind == .wireless(address:)`.

HTTP (the control API, bearer token as for every other endpoint):

```
GET  /v1/wireless                 {"host": {...}, "boards": [{id, name, link, firmwareSupportsWireless, pairedHere, keyMatches, status}]}
POST /v1/wireless/setup           {"board", "ssid", "password", "hints"?}   from this machine only
POST /v1/wireless/forget          {"board"}
POST /v1/wireless/unpair          {"board"}
POST /v1/wireless/refresh         {"board"}
```

`board` may be omitted when one board is connected, as elsewhere in the API.

## Testing without a board

Two stand-ins speak Wi-Fi over real sockets:

- **`glance-proto wifi-board`** (Swift, `WirelessBoard` around the
  `VirtualBoard`): a separate process with a pseudo-terminal as its USB
  cable. `--help` lists the options; SIGUSR2 pulls or plugs the cable.
- **`firmware/host/netboard`** (C): the firmware's own `lib/glance_net` and
  `lib/glance_proto` with POSIX sockets in place of the ESP32's, and the
  packet handling of `link.cpp`. Only `firmware/src/net.cpp` (radio, lwIP,
  NVS) and the screens differ from the board.

```sh
cd app && swift build
.build/debug/glance-proto wifi-board --pty /tmp/glance-tty --state /tmp/board.json --discover 127.255.255.255 &
.build/debug/glanced run --board /tmp/glance-tty --cockpit sample --config /tmp/g/config.json --control-config /tmp/g/control.json &
export GLANCE_CONTROL_CONFIG=/tmp/g/control.json
GLANCE_WIFI_PASSWORD=example-pass .build/debug/glancectl wifi setup --ssid ExampleNet --hint 127.0.0.1
kill -USR2 %1            # pull the cable: the stand-in moves to Wi-Fi
.build/debug/glancectl wifi
```

`127.255.255.255` keeps discovery on loopback (Linux delivers it to sockets
bound to the wildcard address).

`scripts/test-wireless.sh` runs it all: the C under ASan/UBSan (RFC vectors,
handshake and record attacks, fuzzing, and libFuzzer for `FUZZ_SECONDS`
when clang has it), the crypto calls of both sides against Python and
OpenSSL, and `netboard` against a real `glanced` (pairing, the move to
Wi-Fi, taps, a host restart, a stalled board while another keeps going,
back to USB and off again, forgetting). The Swift tests
(`GlanceProtocolTests/WirelessTests.swift`,
`GlanceRuntimeTests/WirelessTests.swift`) add impostors, wrong keys,
replayed and reordered records through a recording proxy, a host that moved
address, garbage on both listening sockets, and boards of another link
version. The firmware's C builds against the system's Mbed TLS on the
desktop, so it makes the same library calls as on the board: install
`libmbedtls-dev` (Debian, Ubuntu) or `mbedtls` (Arch) first.

## Measurements

`netboard` on Wi-Fi to a release `glanced`, both on one Linux machine over
its own network interface (so the network is not the limit), cockpit sample
data animated:

| Content | Frames/s | Data rate | Per frame |
|---|---|---|---|
| cockpit | 10.1 | 32 KB/s | 3.2 KB |
| deck | 10.1 | 13 KB/s | 1.2 KB |
| radar | 10.0 | 39 KB/s | 3.9 KB |
| video, `glancectl play --fps 60` (30 fps source) | 28.7 video frames/s (47 incl. refinements) | 354 KB/s | 7.5 KB |
| video, `glancectl play` (default) | 14.9 video frames/s | 221 KB/s | 6.6 KB |

The pages run at the engine's 10 frames/s whatever the link; video takes
what the link gives (`linkFPS` measured 320 to 380 frames/s here). The same
video over USB at 921600 baud: 9.7 frames/s at JPEG quality 69 and 87 KB/s
(`glance-sim linkcost`). After the host process was killed and started
again, the board was back on Wi-Fi 1.2 s later.

Over Wi-Fi, expect the board to be the limit, not the radio: lwIP's
receive window (5.7 KB) and a few milliseconds of Wi-Fi round trip allow
roughly 0.5 to 1.5 MB/s, ten times the serial line, while JPEG decoding and
the 40 MHz SPI panel cost tens of milliseconds per full frame. A video
should run near 15 to 25 frames/s with better quality than on USB; pages
stay at 10 frames/s with lower latency than on USB. The board logs JPEG
decode and panel times every 100 JPEG draws (`jpeg: 100 draws ...`).

## Firmware cost

Measured with `pio run` (esp32dev, Arduino 2.0.17, `-Os`):

| | 0.2.0 | 0.3.0 | |
|---|---|---|---|
| Flash (app) | 410,713 B | 875,869 B | 44.5% of the 1,966,080 B `min_spiffs` app slot |
| Static RAM (.data + .bss) | 75,680 B | 108,492 B | |

Taking the cryptography from Mbed TLS added about 500 bytes of flash and
no static RAM: 880,857 B for the 2.4-inch board and 869,553 B for the
2.8-inch, with 119,572 B and 119,564 B of static RAM.

Most of the growth is the ESP-IDF Wi-Fi and lwIP stacks; Glance's own part
is about 20 KB of code (16 KB of it `lib/glance_net` and `net.cpp`) and 11 KB of RAM (the link state with its 4 KB record
buffer and 2 KB send buffer, and a second packet framer). The partition
table is unchanged and still has room for OTA-sized images.

Heap: the Wi-Fi driver, lwIP and
their tasks take roughly 50 to 60 KB once the radio is up, none of it on a
board that was never set up. The larger static footprint leaves roughly
200 KB of heap at boot, so about 140 to 150 KB should stay free with Wi-Fi
up; the DIAGNOSTICS page and INFO's `freeHeap` show the real figure.

ChaCha20-Poly1305 runs in Mbed TLS's portable C (the ESP32 has no unit
for it), at an estimated 3 to 6 MB/s on the 240 MHz core: a 7.5 KB video
frame costs one to three milliseconds, small next to decoding it. HMAC and HKDF,
used only in the handshake, run on the SHA-256 accelerator.

## Troubleshooting

`glancectl wifi` and the board's NETWORK page show the state and the last
error. The host logs every connection, failed handshake and refusal.

| Board shows | Likely cause | What to do |
|---|---|---|
| NO NETWORK | wrong name or password; a 5 GHz-only network; WPA3-only on some routers; enterprise or captive-portal Wi-Fi | check on the NETWORK page that the name is right; set it up again; use a 2.4 GHz WPA2 network |
| LOOKING FOR HOST, forever | the host is not running or not listening (`glancectl wifi`: `host: not listening`); a firewall drops UDP or TCP 47478; the access point isolates clients (guest networks often do); broadcasts are filtered (some mesh and enterprise access points) | start the host; allow the port (macOS: allow incoming connections for Glance, and Local Network access in System Settings > Privacy & Security; Windows: allow Glance on private networks when Windows asks); use a network without isolation; set up again with `--hint` set to the host's address |
| HOST REJECTED BOARD | the host does not have this board's key: set up with another host, keys file deleted, `unpair`ed | `glancectl wifi setup` again over USB |
| UPDATE NEEDED | the board's firmware and Glance on the host speak different versions of the link | the host's log says which side; usually: flash the current firmware over USB |
| ONLINE, but drops often | weak signal (worse than about -75 dBm); a busy 2.4 GHz channel; a weak power supply (the radio draws bursts of 300 mA+) | move it closer; another supply; watch `drops` on the NETWORK page |
| STANDBY (USB) on a charger | the charger is a computer whose Glance talks over USB | expected: USB wins |

On the host:

- `wireless: board X ... is not paired with this host`: a board set up with
  another host is looking for its host here. Harmless.
- `holds a different pairing key; pair it again over USB`: this host paired
  the board once, but it was set up with another host (or again) since.
- `cannot listen on ...: Address already in use`: another Glance (app and
  `glanced` at once?) has the port. It retries every 5 s.
- `speaks Wi-Fi link version N, this Glance M`: a board of another version
  dialled in. The line ends with what to update.
- `not listening for boards: Wi-Fi boards need Windows 11 or Windows Server
  2022 ...`: this Windows has no ChaCha20-Poly1305 in CNG.

## Checklist: a board on Wi-Fi, step by step

In order, most likely failure first:

1. **Flash the Glance firmware over USB** (the flasher, which writes
   0.5.1, or `cd firmware && pio run -t upload`; Wi-Fi needs 0.3.0 or later). The splash shows the firmware
   version; `glancectl wifi` lists the board as `link usb, OFF`.
2. **Set it up** on a 2.4 GHz network: `glancectl wifi setup --ssid NAME`.
   Within 20 s the NETWORK page shows STANDBY (USB) with an address and a
   signal. If it shows NO NETWORK, see above (band and password are the
   usual suspects).
3. **Watch for brownouts.** The radio's current bursts can reset boards on
   weak USB ports: the board reboots when Wi-Fi starts, and the
   DIAGNOSTICS page (HEAP row) or INFO's `resetReason` says 9
   (`ESP_RST_BROWNOUT`). Use a better cable or supply.
4. **Unplug, power from a charger.** LOOKING FOR HOST, then ONLINE within a
   few seconds; `glancectl wifi` shows `link wifi, ONLINE`. If it stays
   LOOKING FOR HOST: on macOS allow the firewall prompt and Local Network
   access for Glance, on Windows allow it on private networks; check for
   client isolation.
5. **Frames and touch.** The cockpit appears; taps work; the studio shows
   the link rate. Play a video (`glancectl play`) and read the board's
   `jpeg: 100 draws` LOG lines for decode and panel time.
6. **Free heap with Wi-Fi up** (diagnostics page, HEAP): expect over 100 KB.
7. **Plug USB back in**: the board moves to USB within a second; NETWORK
   says STANDBY (USB). Unplug: back on Wi-Fi.
8. **Restart the host app**: the board is back within a few seconds.
9. **Forget on the board** (hold the button on the NETWORK page): it says
   WI-FI OFF and `glancectl wifi` shows it not set up.
10. **Power-cycle the forgotten board**: the radio stays off (the router's
    client list does not show it).
