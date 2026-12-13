# Third-party work served by this site

Glance hosts the fonts, brand marks and 3D viewer locally. The firmware installers
load ESP Web Tools from unpkg.com.

## three.js

- File: `three/three.glance.min.js` (three.js r172, the parts the live cases
  use, bundled into one file together with its glTF loader).
- Licence: MIT, © 2010-2024 three.js authors. Text: `three/LICENSE`.
- Source: https://github.com/mrdoob/three.js

## meshoptimizer decoder

- File: inside `three/three.glance.min.js` (the decoder that unpacks the
  compressed models; from `examples/jsm/libs/meshopt_decoder.module.js` of
  three.js r172, meshoptimizer 0.18).
- Licence: MIT, © 2016-2022 Arseny Kapoulkine. Text:
  `three/LICENSE-meshoptimizer`.
- Source: https://github.com/zeux/meshoptimizer

## Fonts

All five typefaces use the SIL Open Font License 1.1. The Inter and Space Grotesk
files are the Latin variable fonts distributed by [Fontsource](https://fontsource.org/).
The other WOFF2 files contain the full fonts from the matching TTF files.

| Font | Files in `../fonts/` | Licence text |
| --- | --- | --- |
| Space Grotesk | `space-grotesk.woff2` | `../fonts/space-grotesk-OFL.txt` |
| Inter | `inter.woff2` | `../fonts/inter-OFL.txt` |
| Orbitron | `Orbitron.ttf`, `Orbitron.woff2` | `../fonts/Orbitron-OFL.txt` |
| Chakra Petch | `ChakraPetch-Medium.*`, `ChakraPetch-Bold.*` | `../fonts/ChakraPetch-OFL.txt` |
| Share Tech Mono | `ShareTechMono-Regular.*` | `../fonts/ShareTechMono-OFL.txt` |

## Brand marks

- The GitHub, Claude and OpenCode marks in `../img/icons/` come from [Simple Icons](https://simpleicons.org/) under CC0.
- The Codex mark comes from [Lobe Icons](https://github.com/lobehub/lobe-icons) under the MIT licence, © 2023 LobeHub. See `lobe-icons-LICENSE.txt`.

Brand names and marks belong to their respective owners.

## In the firmware images (`flash/`)

The board images the flasher writes are built from `firmware/` with
arduino-esp32 2.0.17 (LGPL-2.1, on ESP-IDF, Apache License 2.0) and
LovyanGFX 1.2.7 (FreeBSD licence). The Wi-Fi link's encryption and
authentication come from Mbed TLS 2.28.7 (Apache License 2.0): the
framework's own copy for SHA-256 and HMAC, and its ChaCha20, Poly1305,
ChaCha20-Poly1305 and HKDF modules, unchanged, from
`firmware/lib/mbedtls_chachapoly_hkdf` (with its `LICENSE` and the source
hashes in its `README.md`).

- https://github.com/espressif/arduino-esp32
- https://github.com/lovyan03/LovyanGFX
- https://github.com/Mbed-TLS/mbedtls

## ESP Web Tools

The browser installers for Glance, Printlet and Round use
[ESP Web Tools](https://github.com/esphome/esp-web-tools) 10.4.0 from
unpkg.com under the Apache License 2.0.

## The project's own work

Everything else under `docs/site/` belongs to the project: the code is MIT
(`LICENSE` at the top of the repository), the case models in `models/` are
made from the case files and are CC BY-NC 4.0 like them (`hardware/LICENSE`).
