# Third-party work served by this site

The site loads nothing from other sites. What is not the project's own work is
copied here and listed below. The one exception is on the flasher page, at the
end of this list.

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

All three are under the SIL Open Font License 1.1. The `.woff2` files are the
`.ttf` files next to them in the WOFF2 container: the same fonts, complete and
unchanged, only compressed.

| Font | Files in `../fonts/` | Licence text |
| --- | --- | --- |
| Orbitron | `Orbitron.ttf`, `Orbitron.woff2` | `../fonts/Orbitron-OFL.txt` |
| Chakra Petch | `ChakraPetch-Medium.*`, `ChakraPetch-Bold.*` | `../fonts/ChakraPetch-OFL.txt` |
| Share Tech Mono | `ShareTechMono-Regular.*` | `../fonts/ShareTechMono-OFL.txt` |

## Not copied here: ESP Web Tools (flasher page only)

`docs/flash/index.html` loads the installer button from
`https://unpkg.com/esp-web-tools@10.4.0/`. It is the only request the site
makes to another site, and only on that page. ESP Web Tools is under the
Apache License 2.0: https://github.com/esphome/esp-web-tools

## The project's own work

Everything else under `docs/site/` belongs to the project: the code is MIT
(`LICENSE` at the top of the repository), the case models in `models/` are
made from the case files and are CC BY-NC 4.0 like them (`hardware/LICENSE`).
