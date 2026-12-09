# How the site's assets are made

Nothing here runs when the site is served. These are the tools that turn the
project's own files into what the page loads. Run them from the repository
root. Paths in capitals are yours to choose.

## Screens (`../screens/`)

The pages that play on every board of the page are frames of the real
renderer, from the simulator:

    cd app && swift build --product glance-sim
    for id in cockpit cockpit-agents cockpit-agents-permission-claude pet-day limits pulse \
              deck deck-custom deck-home printer overhead playing-color playing-ambient \
              clock-orbital matrix focus-running; do
      .build/debug/glance-sim frames $id --scale 1 --fps 10 --seconds 6 --out FRAMES/$id
    done
    .build/debug/glance-sim frames pet-day --scale 1 --fps 5 --seconds 60 --out FRAMES/pet-day
    cd .. && uv run --with pillow python docs/site/tools/build_screens.py FRAMES docs/site/screens

Run the simulator with an empty home directory (`HOME` and the `XDG_*`
directories pointing at a scratch folder) so it shows its sample data and
never reads your own configuration.

`build_screens.py` lists, per page, the few places where a brand name is taken
out of a frame. Nothing else is changed and nothing is drawn.

## Models (`../models/`)

The three live cases are the print files:

    uv run hardware/cases/build.py --no-write --scenes SCENES
    uv run --with numpy --with pillow python docs/site/tools/build_models.py SCENES MODELS terminal console radio
    npx @gltf-transform/cli meshopt MODELS/terminal.glb docs/site/models/terminal.glb   # and console, radio
    cp MODELS/*.json MODELS/*-shadow.png docs/site/models/

## The 3D library (`../vendor/three/`)

    npm install three@0.172.0 esbuild
    npx esbuild docs/site/tools/three-entry.js --bundle --format=esm --minify --target=es2020 \
      --legal-comments=none --outfile=docs/site/vendor/three/three.glance.min.js

and put the banner line back at the top of the file (the licences are in
`../vendor/THIRD_PARTY.md`).

## Pictures (`../img/`)

    docs/site/tools/build_art.sh MARKETING_KIT UI_MOCKUPS

`MARKETING_KIT` is the folder of case renders and painted backdrops,
`UI_MOCKUPS` the folder of the desktop app's design mock-ups (its painted
backdrops, icons and the frames used as design previews). Every picture is
resized, recompressed and written without metadata.

The pictures in `../img/stage/<case>.webp` are the live models themselves at
rest. After changing a model or the lighting in `../js/showroom.js`, serve
`docs/` and take them again:

    node docs/site/tools/stage_stills.mjs http://127.0.0.1:8000/ STILLS
    for c in terminal console radio; do
      magick STILLS/$c.png -strip -define webp:alpha-quality=90 -define webp:method=6 -quality 84 docs/site/img/stage/$c.webp
    done

## Fonts (`../fonts/`)

The `.woff2` files are the `.ttf` files in the WOFF2 container
(`fonttools ttLib.woff2 compress FONT.ttf`). They are not subset: Orbitron's
licence reserves its name for the unmodified font.

## Slots still to fill

The page marks them with `data-slot`:

- `app-screenshot-boards`, `app-screenshot-agents`, `app-screenshot-deck`:
  screenshots of the finished desktop app replace the design previews in
  `../img/app/`.
- `app-tour-video`: the tour of the app.
