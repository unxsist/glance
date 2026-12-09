# Mbed TLS: ChaCha20-Poly1305 and HKDF for the board

The board's Wi-Fi link (`docs/wireless.md`) uses HMAC-SHA256, HKDF-SHA256
and ChaCha20-Poly1305, all from Mbed TLS. arduino-esp32 2.0.17 (the
framework in `platformio.ini`) ships Mbed TLS 2.28.7 as a prebuilt library
whose configuration has `MBEDTLS_MD_C` (HMAC) and the ESP32's SHA
accelerator, but leaves out `MBEDTLS_CHACHA20_C`, `MBEDTLS_POLY1305_C`,
`MBEDTLS_CHACHAPOLY_C` and `MBEDTLS_HKDF_C` (their objects in
`libmbedcrypto.a` are empty).

This folder adds exactly those four modules: the source files of the same
Mbed TLS release, **unchanged**, compiled against the framework's own Mbed
TLS headers with the four `CONFIG_MBEDTLS_*_C` switches of the framework's
`esp_config.h` turned on for these files only (`library.json`). Everything
else, including SHA-256 and HMAC, stays the framework's prebuilt Mbed TLS.

| File | SHA-256 |
|---|---|
| `src/library/chacha20.c` | `02dd577461922b442735a55a549ae14b3a4d371c9627ebe92dfa11a67f31ecb2` |
| `src/library/poly1305.c` | `a948edf300dfd96383b5633a13449ac3b86f535fabea09eb5f3df6fe96ccf5ea` |
| `src/library/chachapoly.c` | `f2c5f640b8dc6c75dd3d8c8df0fe12adeb1703eef75bd3c4d7c7b92021a793e3` |
| `src/library/hkdf.c` | `c23ddf951e5037cf279a8974a6b228711ecdc0e7ada33b0eb3937f540079391c` |
| `src/library/common.h` | `feaf8afb7f7dbb92d3fabd3a2bd8e1ed5fac71d7c0bfda87a121d4d59946673a` |
| `LICENSE` | `9b405ef4c89342f5eae1dd828882f931747f71001cfba7d114801039b52ad09b` |

Source: `library/` of the Mbed TLS v2.28.7 tag archive,
`https://github.com/Mbed-TLS/mbedtls/archive/refs/tags/v2.28.7.tar.gz`
(SHA-256 `1df6073f0cf6a4e1953890bf5e0de2a8c7e6be50d6d6c69fa9fefcb1d14e981a`,
as published in the release notes). The framework's `chacha20.h`,
`poly1305.h`, `chachapoly.h`, `hkdf.h`, `md.h`, `platform_util.h` and
`constant_time.h` are byte for byte those of that release. The four
modules did not change in any later 2.28 release (up to 2.28.10, the last).

Licence: Apache-2.0 (Mbed TLS is dual-licensed Apache-2.0 OR
GPL-2.0-or-later; see `LICENSE`).

To check or update: download the archive, compare the hashes above, and
copy the same five files from its `library/` folder. When the framework
moves to an ESP-IDF whose Mbed TLS enables these modules, delete this
folder and its line in `platformio.ini`.
