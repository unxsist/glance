# The printer page

A Bambu Lab 3D printer at a glance: how far the job is, when it will be done, the temperatures and the filament. The page id is `printer`. Glance reads the printer's status over your own network and sends it nothing that changes it.

![Printing](img/screens/printer.png) ![Heating up](img/screens/printer-prepare.png)

**Not yet tried on a real printer.** Everything here was built and tested against a stand-in that speaks the printer's protocol with made-up reports. What that leaves open is listed [at the end](#what-is-not-verified).

## What it shows

- **The ring**: percent done, with the layer count under it.
- **The large digits**: time left, hours and minutes. Under it, the clock time at which it will be done (with the weekday when that is not today), and what the printer is doing when that is not plain printing: `CHANGING FILAMENT`, `CALIBRATING NOZZLE OFFSET`.
- **Nozzle, bed, chamber**: the temperature now and, after the slash, the one it is heading for. A heater on its way up is amber. A printer without a chamber sensor shows `--`.
- **Filament**: one spool per slot of each material unit, in the filament's own colour, with its material. The one feeding the nozzle has a bracket around it. An empty slot is a grey ring. A printer without a material unit shows its spool holder.

![Paused](img/screens/printer-paused.png) ![Done](img/screens/printer-done.png)

A pause says why (`FILAMENT RAN OUT`) and the page turns amber. `DONE` stays, with the time it finished, until the next job starts.

![Failed](img/screens/printer-failed.png) ![Idle](img/screens/printer-idle.png)

A failed print shows which part reported it, how serious the printer says it is, the layer it stopped at and the printer's own code (`HMS_0700_2000_0002_0001`). Glance does not carry the texts for those codes: the printer's screen and the maker's wiki explain them. A print you stopped yourself is `STOPPED`, not a failure.

![No material unit](img/screens/printer-no-ams.png) ![A long job](img/screens/printer-long.png)

### Several printers

![Two printers](img/screens/printer-farm.png) ![Four material units](img/screens/printer-sixteen.png)

The page shows one printer at a time: the one that needs you (failed, paused), else the one that is printing, else the first. The others are chips in the header with a dot in the colour of their state. Tap a chip, or anywhere in the header, to switch; your choice holds for five minutes and then the page follows the busiest printer again.

## Setting it up

You need the printer and the computer running Glance on the same network, and the printer's **access code**.

```
glancectl printer add
```

It listens for a few seconds for the printer announcing itself, asks for the access code (typed without echo), connects once and shows what it found:

```
Listening for printers for 6 s ...
Found X1C at 192.0.2.50, serial 01S00A000000000.
Access code of X1C (on the printer's screen, 8 characters):
Connecting to X1C at 192.0.2.50 ...
  ok    reached 192.0.2.50:8883
  ok    TLS handshake
  ok    certificate sha256:3f0c…
  ok    the printer accepted the access code
  ok    listening on device/01S00A000000000/report
  ok    status received after 0.4 s (1 report, 9120 bytes)

X1C is printing, "Glance case, tilted stand", 46%, layer 142/310, 108 min left, nozzle 220 C, bed 55 C, chamber 38 C, 7 of 8 filament slots filled.

Glance will remember this printer by its certificate:
  sha256:3f0c…
and from now on refuse anything else that answers at its address.
Save it? [Y/n]
```

Then put the page on a board:

```
glancectl printer show            # the first board; --board NAME for another
```

or add `printer` to the board's pages in the studio or the app.

If the printer is not heard (a guest network or another VLAN keeps its announcements away), give its address and serial number yourself:

```
glancectl printer add X1C --address 192.0.2.50 --serial 01S00A000000000
```

`--address` is the printer's; `--host` is, as for every `glancectl` command, the computer Glance runs on. A second printer is another `glancectl printer add`, with a name of its own.

The access code is never a command-line argument, because arguments are visible to every user of the computer. Type it when asked, or use `--code-file FILE` or `--code-stdin` in a script.

### Where the address, serial number and access code are

All three are on the printer's own screen. The wording differs per model and firmware, so take these as directions, not as exact labels:

| | Where |
|---|---|
| **Access code** | X1 series: Settings (the hexagon), then Network or LAN Only Mode; the code is shown there. P1 and A1 series: Settings, then WLAN (or Network); the line `Access Code`. A refresh button next to it makes a new code, after which Glance needs `glancectl printer add` again. |
| **Address** | The same network screen, as `IP`. Give the printer a fixed address in your router: Glance remembers the address, not the name. |
| **Serial number** | Settings, then Device (or About). Also on the Device page of Bambu Studio, and `glancectl printer find` reads it off the network. |

You do not have to switch the printer to LAN Only mode, as far as the community's notes on the protocol say: reading the status works with the access code alone, while the printer stays connected to the maker's cloud and phone app. If the page says `NO DATA`, see [below](#when-the-page-stays-empty).

## What Glance does on your network

- **It connects to the printer itself**, on TCP port 8883, with MQTT over TLS: the same local connection the maker's slicer uses in LAN mode. Nothing goes to the maker's cloud or to anyone else, and no account is involved.
- **It reads.** After signing in with the access code it subscribes to the printer's status reports and publishes exactly one request: "send me your full status" (`pushing.pushall`), once per connection. X1 printers answer with the whole status every time; P1 and A1 printers send it once and then only what changed, which Glance merges. This page never sends a command that changes the printer: no pause, stop, light, speed or G-code. That one request is the only thing the code publishes, and a test holds it to that.
- **It listens for announcements only when you ask.** `glancectl printer find`, and `printer add` without an address, listen for six seconds on UDP ports 2021 and 1990, where printers announce themselves. Nothing is sent and nothing is scanned. The running engine never listens there.
- **When the connection drops** it tries again after 1, 2, 4, 8, 15 and then every 30 seconds. After a refused access code or a changed certificate it waits a minute between tries, because neither mends itself.

### How it knows it is your printer

A printer's certificate is signed by the maker's own authority, for the serial number, not for an address, so the usual check a browser does cannot be applied. Glance uses **trust on first use** instead: `glancectl printer add` shows the fingerprint of the certificate the printer presented (SHA-256 over the certificate) and, when you say yes, stores it as `pin`. From then on every connection compares the fingerprint **before** the access code is sent, and a different certificate is refused: the page says `NOT TRUSTED`.

What that means in plain words: the first connection believes whatever answers at the address you gave. Do the setup on a network you trust. After that, something else answering at the printer's address cannot get the access code out of Glance. A printer that was factory-reset or replaced has a new certificate; run `glancectl printer add` again.

The running engine never trusts on first use: a printer in the configuration without a `pin` is not connected to.

### The access code is a secret

It is written to its own file, `printers/<name>.code` next to Glance's configuration (so `~/.config/glance/printers/x1c.code`), readable by you only (mode 0600). The configuration holds a pointer to it, `${file:~/.config/glance/printers/x1c.code}`, never the code. The engine's API refuses a request that carries the code itself, so it cannot end up in the configuration or a log, and the API never gives it back.

## When the page stays empty

The page says what is wrong and which command to run.

![Never heard from](img/screens/printer-unreachable.png) ![Refused](img/screens/printer-code.png)

![Another certificate](img/screens/printer-untrusted.png) ![Connected, no reports](img/screens/printer-silent.png)

| The page says | What it means | What to do |
|---|---|---|
| `NO PRINTER SET UP` | No printer in the configuration. | `glancectl printer add` |
| `CONNECTING` | The first attempt is under way. | Wait ten seconds. |
| `OFFLINE`, no answer at its address | Nothing answered: the printer is off or asleep, has another address now, or is on another network. | Check the address on the printer's screen; `glancectl printer test`. |
| `ACCESS CODE` | The printer refused the code (or closed the connection at sign-in, which is how some firmware refuses). | The code changes when refreshed on the printer. `glancectl printer add` again. |
| `NOT TRUSTED` | The certificate is not the remembered one. | If the printer was reset or replaced: `glancectl printer add`. If not, something else answers at its address. |
| `NO DATA` | Signed in, but no report in 15 seconds. | Check the serial number (a printer only lets you listen to its own). If it is right: turn on LAN Only mode and then Developer Mode on the printer. That disconnects it from the maker's cloud and phone app, so only do it if you accept that. |
| `OFFLINE`, last heard 11:14 | It worked and then stopped. | Nothing: Glance keeps trying and the page comes back by itself. |

![It was there](img/screens/printer-offline.png) ![Nothing set up](img/screens/printer-none.png)

`glancectl printer test` connects once, by hand, and says step by step how far it got:

```
X1C: 192.0.2.50:8883, serial 01S00A000000000
  ok    reached 192.0.2.50:8883
  ok    TLS handshake
  ok    the certificate is the remembered one
  FAIL  the printer refused the access code

Check the access code on the printer's screen (8 characters; it changes when you refresh it there) and run `glancectl printer add` again.
```

`glancectl printer` lists every printer with what the engine hears from it, and the reason for the last failure. The engine's log has a line for each change, starting with `printer <name>:`.

### Reporting a problem

```
glancectl printer test --dump printer-report.json
```

writes what the printer sent, with job names, serial numbers, addresses and network names replaced by `(removed)`, into a file only you can read. Look through it before you share it. Send it with the output of `glancectl printer test` and of `glancectl printer`. `--raw` keeps everything as the printer sent it; do not share that one.

## How the connection is made

The MQTT client is Glance's own (about 400 lines: connect, subscribe, publish, ping, nothing else), so there is no helper program and nothing to install besides Glance.

| | TLS |
|---|---|
| **macOS** | Apple's Network framework. Part of the system. |
| **Linux** | OpenSSL 3 (`libssl`, `libcrypto`), loaded from the system. Every desktop distribution has it installed. Building from source needs its headers: `libssl-dev` on Debian and Ubuntu, `openssl-devel` on Fedora, `openssl` on Arch. |

On both, the connection is limited to TLS 1.2 (what the printers speak), sends the serial number as the server name, and does the fingerprint check described above in place of the authority check. The macOS half is compiled and tested by CI's macOS job only; nobody has run it by hand on a Mac.

## Configuration and API

`glancectl printer add` writes this for you. In `config.json`:

```json
"printers": [
  {
    "name": "X1C",
    "kind": "bambu",
    "host": "192.0.2.50",
    "serial": "01S00A000000000",
    "accessCode": "${file:~/.config/glance/printers/x1c.code}",
    "pin": "sha256:3f0c…"
  }
]
```

`port` is 8883 unless you say otherwise. `accessCode` may also be `${env:NAME}`. `kind` is `bambu`; no other make is known yet.

| Request | |
|---|---|
| `GET /v1/printers` | Every printer: its settings (the access code as its pointer, and `accessCodeFound`), `link` (`connecting`, `online`, `silent`, `offline`), `fault` and `lastFault`, and the state the page draws: `phase`, `stage`, `progress`, `file`, `layer`, `totalLayers`, `secondsLeft`, `nozzles`, `bed`, `chamber`, `error`, `slots`, `updatedAt`. |
| `POST /v1/printers` | Add or replace one: `{name, host, serial, accessCode, pin, port?}`. `accessCode` must be a `${file:…}` or `${env:…}` pointer and `pin` a fingerprint. |
| `GET /v1/printers/<id>/report` | The printer's own merged report, as it sent it. It names your print job. |
| `DELETE /v1/printers/<id>` | Forget one. `glancectl printer remove NAME` also deletes its code file. |
| `POST /v1/printers/show` | Put the page on a board and show it: `{board?}`. |

All of them need the engine's token, like the rest of the API ([agent-api.md](agent-api.md)).

For page authors: `PrinterScreen` draws a `PrinterSource` (`ExtrasServices.printers`), a list of `PrinterStatus` values. Another make of printer is another source that fills the same values. `glance-sim list | grep printer` names every sample state.

## What is not verified

1. **A real printer.** No connection to any printer was made while building this. The protocol facts come from the community's documentation ([OpenBambuAPI](https://github.com/Doridian/OpenBambuAPI/blob/main/mqtt.md)) and from the [Home Assistant integration](https://github.com/greghesp/ha-bambulab) that many people run, and the tests replay reports written from those. A field that a real printer names or scales differently will show as a wrong or missing number.
2. **Whether current firmware lets a status reader in with the access code alone** while the printer is connected to the cloud. Most sources say yes; one note on the protocol says newer firmware may want more. `NO DATA` or a refusal at sign-in is how that would show.
3. **What a real printer does with a wrong access code or serial number**: refuse with a code, or just close the connection. Both are handled; which one happens is not known.
4. **The menu paths** above, and the announcement format `printer find` reads.
5. **macOS at run time**, beyond what CI's macOS job runs: the same tests, against the same stand-in printer.
6. **Printers with two nozzles** (H2D) and material units other than the four-slot one: mapped from the documentation, drawn from made-up reports.
