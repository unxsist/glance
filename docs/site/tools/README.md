# How the site's assets are made

Nothing here runs when the site is served. These are the tools that turn the
project's own files into what the page loads. Run them from the repository
root. Paths in capitals are yours to choose.

## Documentation and case pages (`../../guide/`, `../../cases/`, `../../credits/`)

Every Markdown document becomes a page in the site's look. Run this after
changing anything in `docs/*.md`, `hardware/**/README.md` or
`docs/site/vendor/THIRD_PARTY.md`, and commit what it writes:

    uv run --with markdown-it-py==4.0.0 --with mdit-py-plugins==0.5.0 --with pillow \
        python docs/site/tools/build_docs.py --check

- `docs/README.md` is the index (`guide/`); a new document must be listed in
  one of its tables, which also set the order and the groups of the sidebar.
- Links are rewritten: to another document's page (anchors kept), to GitHub
  for source files and folders, to GitHub Releases for the changelog. The
  build stops on a link or an anchor that leads nowhere.
- `hardware/` is read as committed, never from the working tree, so cases
  being redrawn do not reach the site half-done. The case pages list every
  print file under `print/` (and `print/2.8in/`) as a download straight from
  GitHub; their pictures are copied into `../img/hw/` as WebP.
- The script prints each note it leaves out of the hardware READMEs (the list
  is `HW_RULES`), and with `--check` it fails when a rule no longer matches or
  caveat wording is left over.

The raw `.md` files stay where they are; `docs/.nojekyll` keeps GitHub Pages
from rendering them, so they are never a second, unstyled copy of a page.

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

The three live cases are the print files, each for both boards (`<case>` is
the 2.4", `<case>-2.8in` the 2.8"):

    uv run hardware/cases/build.py --no-write --scenes SCENES
    uv run --with numpy --with pillow python docs/site/tools/build_models.py SCENES MODELS \
      terminal console radio terminal-2.8in console-2.8in radio-2.8in
    for m in terminal console radio terminal-2.8in console-2.8in radio-2.8in; do
      npx @gltf-transform/cli meshopt MODELS/$m.glb docs/site/models/$m.glb
    done
    cp MODELS/*.json MODELS/*-shadow.png docs/site/models/

The board is drawn from the scene's numbers: the PCB's outline with its
rounded corners and, on the 2.8", the notch under the module's aerial; the
parts on its back and the few beside the glass on its front. The model's
`.json` says which board it holds and whether its LED shines through a light
bar in the front (2.4") or a light pipe in the back cover (2.8"); the page
puts the glow where the light comes out. A 2.8" model loads only when someone
picks 2.8" on that case.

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
backdrops and icons). Every picture is
resized, recompressed and written without metadata.

The pictures in `../img/stage/<case>.webp` are the live models themselves at
rest. After changing a model or the lighting in `../js/showroom.js`, serve
`docs/` and take them again:

    node docs/site/tools/stage_stills.mjs http://127.0.0.1:8000/ STILLS
    node docs/site/tools/stage_stills.mjs http://127.0.0.1:8000/ STILLS 28
    for c in terminal console radio terminal-2.8in console-2.8in radio-2.8in; do
      magick STILLS/$c.png -strip -define webp:alpha-quality=90 -define webp:method=6 -quality 84 docs/site/img/stage/$c.webp
    done

## Fonts (`../fonts/`)

Orbitron, Chakra Petch and Share Tech Mono come from the matching `.ttf` files
(`fonttools ttLib.woff2 compress FONT.ttf`). They are not subset: Orbitron's
licence reserves its name for the unmodified font.

The Night Shift headings use Space Grotesk, and body text uses Inter. The
variable Latin WOFF2 files and OFL notices come from the Fontsource packages
`@fontsource-variable/space-grotesk` and `@fontsource-variable/inter`. Keep
`../vendor/THIRD_PARTY.md` and the generated credits in sync with any changes.

## Homepage and navigation

The header and mobile menu use `../css/site.css` and `../js/navigation.js`.
Change the header in `build_docs.py` for guides, cases and credits. The homepage,
regular flasher, Printlet and Round installer have their own HTML.

The city in `../img/bg/night-shift.webp` comes from `art/src/scenes/city.jpg`.
The case carousel and Pod use the marketing kit’s transparent renders in
`../img/lineup/`. If you change the Pod camera or crop, update the LCD corners
in `fitScreen` in `../js/home.js`. The hero and live boards share the screen
player and motion controls. After changing the shared CSS or fonts, run
`python3 scripts/package-printlet.py` from the repository root to refresh
the offline demos in both Printlet packs. Repackaging requires the generated
print files and Bambu projects under `hardware/cases/printlet/`.

## The app (`../img/app/`, `../media/app-tour.mp4`)

The page marks the places with `data-slot`. The screenshots are the desktop
app's own 2x stills of Boards (1280 by 752, so a board's pages fit), Agents and
Deck (1280 by 800), from `desktop/scripts/shots.mjs` and the sample engine, cut
to the view, without the rail.

    magick STILL@2x.png -crop 2064x1376+456+28 -resize 1548x -strip -quality 84 docs/site/img/app/app-VIEW.webp
    magick STILL@2x.png -crop 2064x1376+456+28 -resize 774x  -strip -quality 84 docs/site/img/app/app-VIEW-774.webp

The tour is three parts of the app's 35-second tour recording (1280 by 752) (Boards,
an agent's request allowed, a key added to the deck), cut the same way:

    ffmpeg -i tour.webm -filter_complex "[0:v]crop=1032:688:228:14,fps=30,split=3[a][b][c];\
      [a]trim=0.5:9.5,setpts=PTS-STARTPTS[s1];[b]trim=11.2:17.8,setpts=PTS-STARTPTS[s2];\
      [c]trim=24.6:32.4,setpts=PTS-STARTPTS[s3];[s1][s2][s3]concat=n=3:v=1:a=0,\
      scale=960:640:flags=lanczos,format=yuv420p[v]" -map "[v]" -an -c:v libx264 -preset slow \
      -crf 20 -tune animation -movflags +faststart -map_metadata -1 docs/site/media/app-tour.mp4

Its poster (`app-tour-poster.webp`) is the frame at 1.4 s. The film loads
only when it comes into view (`preload="none"`), like the other films.
