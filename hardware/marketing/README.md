# The marketing kit for the cases

Everything that turns the case scripts in [`../cases/`](../cases/) into what a listing on MakerWorld or Printables
needs: covers, gallery pictures, feature and assembly pictures, turntable and assembly clips, a family poster, a
comparison picture, the listing texts and contact sheets.

**The pictures are renders of the model files.** The printed parts are the STLs the case scripts export, in the
filament colours the scripts name, with a procedural printed-plastic surface (layer lines along each part's print
direction, the plate's texture on the face that lay on it). Nothing is added to the geometry. Two things in the
pictures are not print files and are named as such where it matters:

- **the board** is a stand-in built from the measurement table in `cases/common/glance_case.py` (PCB, display,
  connectors as blocks), with a real frame from Glance's simulator on its screen;
- **the desk props** (keyboard, mug, monitor, cable, build plate) are simple shapes that give scale.

No output is kept in this repository. It goes to `../../../glance-marketing/` (next to the checkout), or wherever
`GLANCE_MARKETING_OUT` points.

## One command

```sh
hardware/marketing/kit all pod      # one case, from the case script to the finished folders
hardware/marketing/kit all          # every case that has a print/ folder, then the family, texts and sheets
```

`all` exports the case, takes the screens from the simulator, stages the jobs, renders on the render PC, encodes the
clips there, pulls the results, composes the per-site folders, rebuilds the family pictures, the listing texts and the
contact sheets, and checks the output for metadata. Every picture carries a stamp of what it was made from (its job,
the STLs, the screens, the render script), so running `all` again after a case changed renders exactly the pictures the
change touches and nothing else.

Each step also runs alone:

| Step | What it does | Where |
|---|---|---|
| `export` | Runs `export_case.py`: assembled STLs per colour, the scene description, and `kit.json` (how each part lies on the bed, where the seat's features are, and hashes of `print/`). | here |
| `screens` | Renders the pages with `app/.build/*/glance-sim` under a temporary home; the app's real settings are never read. | here |
| `jobs` | Writes one JSON job per case for stills and one for motion: cameras, lights, sets, objects. | here |
| `push` | Copies jobs, STLs, screens and the Blender scripts to the render PC. | `beast push` |
| `render` | `blender -b -P blender/scene.py -- <case>.stills.json` (Cycles, HIP, the RX card only). | render PC |
| `motion` | The same for `<case>.motion.json`, then `encode`. | render PC |
| `encode` | `blender/encode.py`: MP4 through Blender's sequencer, GIF through `blender/gifenc.py`, each with the render line in its corner. No ffmpeg needed there. | render PC |
| `pull` | Brings the stills home. | `beast pull` |
| `compose` | `compose.py`: titles, callouts, grids, the logo, the covers and "more than a case" (`cards.py`), the per-site folders, `STATE.md`, the case's contact sheet. With `photos/<case>/photos.json` in the output folder it also makes the photo pictures (see `photos`). | here |
| `family` | `family.py`: poster, comparison, family clip. | both |
| `copy` | `listings.py`: the listing texts per site, as Markdown and as HTML to paste. | here |
| `sheet` | The overall contact sheet. | here |
| `check` | `check.py`: no metadata in pictures and clips, no personal data in any file. | here |
| `2.8in <case>` | The case's 2.8" version: exports it (`export_case.py --board 2432s028`), renders `SIZE_SHOTS` (in its stand, the back with the LED lit, the front) on the render PC, and composes them into `makerworld/<case>/` after the 2.4" pictures as `NN-2.8in-<shot>.jpg`, with the texts in `SIZE_TEXT` (`compose.py`). Not part of `all`. | both |
| `cover <case> <photo>` | A MakerWorld cover from a real photo: crops it to 4:3 (`--tall`: 3:4), lays the title over it, writes `makerworld/<case>/01-cover.jpg` without metadata. `--zoom` and `--shift` move the crop. Not part of `all`. | here |
| `photos <case>` | `photos.py`: the pictures made from photos of the print, as `photos/<case>/photos.json` in the output folder says (which photo, the crops, what to blur): the MakerWorld cover `01-cover.jpg`, the phone app's cover `00-cover-phone-3x4.jpg` and `02-pages.jpg` (four pages on its screen), then `compose` for the case, which puts the cover and the pages first in the Printables set too. The photo itself is cropped, scaled and lightly vignetted; the logo and the words go on a dark panel beside it. The photos are the owner's and stay out of the repository. | here |
| `post <case>` | `post.py`: everything to post the case on MakerWorld. `makerworld/<case>/files/` (the print files of both sizes as committed, the size in front of every name, a zip per size, README.txt, SHA256SUMS.txt), `upload/` (the cover, the owner's photos as far as they exist, and the renders, numbered in upload order), `LISTING.md` (the owner's checklist, then every field of the form) and `makerworld/glance-<case>-makerworld.zip`: a folder per section of the form (`1-pictures/`, `2-app-cover/`, `3-raw-files/` with README.txt and the two size zips, `4-print-profiles/` with the two Bambu projects), LISTING.md in the zip's paths, the description, and `extras/` (cover template, shot list, checksums). Run `copy` first. Not part of `all`. | here |

Useful while working on a look:

```sh
hardware/marketing/kit render pod --preview 0.35 --only cover,back   # small, fast, into out/pod/preview/
KIT_STILLS=preview hardware/marketing/kit compose pod                # compose those into <out>/.work/preview-out/
```

## What it needs

- `uv` (the wrapper runs everything through `uv run` with numpy and Pillow; `export` adds build123d 0.14.0).
- `swift build` in `app/` once, for `glance-sim`.
- `ffmpeg` here, only to copy the finished MP4s into clean containers.
- The fonts in the repository's `art/fonts-src/` (Orbitron, Chakra Petch, Share Tech Mono).
- A render PC reached through the `beast` command (`wake`, `run`, `push`, `pull`), with Blender 5.2 and a GPU. The
  paths are at the top of `kit.py`: `GLANCE_MARKETING_REMOTE` and `GLANCE_MARKETING_BLENDER` override them. Wake and
  hold the PC before, release it after; the kit does neither.
- Painted backdrops in `<out>/art/backdrops/`. They were made once with the prompt in `art/backdrops.prompt`
  (`codex exec` with `$imagegen`, as the repository's `CLAUDE.md` describes) and are only blurred light behind the
  product. Pictures for MakerWorld do not use them (see below).

## What comes out

```
glance-marketing/
  SPECS.md                 the sites' rules, with sources
  shot-list.md             the real photos to take, matched to the renders
  photos/<case>/           the owner's photos of the print and photos.json: what `kit photos` makes of them
  makerworld/<case>/       05-software.jpg ("more than a case"), then renders (no generated backdrop anywhere);
                           00- and 01- the covers, 02- to 04- photos: `kit photos` writes 00 to 02 from photos/,
                           compose leaves the slots alone
    LISTING.md             `kit post`: the checklist and every field of the form
    upload/                `kit post`: the cover, the photos there are and the gallery renders, in upload order
    files/                 `kit post`: the print files of both sizes, zips, README.txt, SHA256SUMS.txt
    cover-template/        guide (where the print sits, where the words go), title overlay, HOWTO.md with the camera
                           numbers, and the render covers (cards.py) as the permitted alternative
    steps/                 the single assembly steps, for the description
  printables/<case>/       the full set with the painted backdrops: the cover (from the photos if there are any,
                           else from the render), "more than a case", then the renders
  family/                  poster, "which case?", "more than cases", family GIF
  video/<case>/, video/family/   MP4s for a video site
  makerworld/glance-<case>-makerworld.zip   `kit post`: what goes into the form, a folder per section; users get two
                           print profiles (one per board size) and three raw files (README.txt, a zip per size)
  copy/<site>/<case>.md    listing text; <case>.description.html to paste into the editor
  masters/<case>/          every render without text, and STATE.md
  contact/                 one sheet per case, and overall.jpg
```

`masters/<case>/STATE.md` lists the hash of every file in `print/` and of every STL the pictures were rendered from,
and whether `print/` matched the scripts at that moment. That is the answer to "which state of the case does this
picture show".

## Rules the kit keeps

- **Two sets, because the sites differ.** MakerWorld does not accept AI-generated pictures as model images and wants
  real photos of the print; Printables allows renders that match the files exactly. So every cover, hero, desk
  picture and turntable is rendered twice: with the painted backdrop for Printables, and with plain lamps behind it
  for MakerWorld. `SPECS.md` in the output folder has the rules and their sources.
- **On MakerWorld the cover is a photo.** The site recommends a photo of the print as the cover and wants the cover to
  agree with the three real photos every listing needs. The kit therefore delivers the frame for that photo
  (`cover-template/`), `kit cover` to put the title on it, `kit photos` for a designed cover with the photo beside the
  words, and a shot list whose cover shot is written from the same camera as the guide (`shot_list_covers` in
  `compose.py`).
- **A photo stays a photo.** Crop, scale and a light vignette; a blur only over a region `photos.json` lists under
  `hide` (a third-party mark in the background). The logo and words sit beside the print, never over it. No photo
  "cleaned up" by an AI image model: such a model redraws the print, and MakerWorld does not allow AI pictures as
  model images.
- **The exact boards are on every cover and in every title and first line** (`BOARD_LINE` in `compose.py`, asserted in
  `listings.py`): every case comes for the 2.4" ESP32-2432S024 and the 2.8" ESP32-2432S028, each size with its own files.
- **No third-party character, logo or brand name in any picture.**
- **Every picture says what it is**: renders "render of the print files / not a photo", bottom right (clips too),
  photos "photo of the print", the software picture "screenshots of the software".
- **Each listing shows the whole project, not only the case.** The description opens with Glance (firmware, desktop
  app, agents, pages) before the case, and every gallery has "more than a case" (`cards.software`) after the cover
  and the photos: the desktop app's Deck view and six pages, none with a third-party name on it.
- **A cover shows the print whole.** A wide print (the Link's row, the Console, the Radio) gets the wide layout, the
  picture across the top; `cards.fit` warns if the print's box is cut.
- **The logo on every picture**: the app's icon and the site's wordmark (`lockup` in `compose.py`), top right on the
  renders, in the title block on a cover, on the panel beside a photo. The clips have none yet.
- **The cable follows the case.** It leaves where the case's README says it does: through the side opening, or, for a
  case with the plug inside (the Radio), through the notch in its back (`cable_back` in `CONFIG`). Such a case also
  gets its own words for the last two assembly steps (`step_text`, `power`): the cable goes in before the back.
- **Callouts say only what the case's README says.** The texts are in `compose.py` (`BACK`, `feature_text`) and
  `kit.py` (`CONFIG`); if a case changes, read them again.
- **Screens are the simulator's frames.** One retouch: the now-playing page names the music player in its header (a
  product name), and that label is painted over in the stills and in every clip frame (`upscale` in `kit.py`). No other pixel of any page is changed. Pages
  that name products or services are not used.
- **No metadata.** Pictures are written fresh by Pillow, MP4s are copied into a new container without tags, and
  `kit check` looks at every delivered file.

## Adding a case

Give it an entry in `CONFIG` in `kit.py` (mood, screens, four filament sets, the words for its "stand" step, extra
views) and in `TITLES`, `HOOKS` and `BACK` in `compose.py`, `PLACES` and `FOR_WHOM` in `family.py`, and `CASES` in
`listings.py`. The shots themselves are generic: they are derived from the views, parts, explode vectors and print
orientations the case script already declares.

## Files

| File | |
|---|---|
| `kit`, `kit.py` | The driver: layouts, cameras, sets, jobs, the render PC. |
| `export_case.py` | Runs a case script and writes what the kit needs. Reads `../cases/`, writes nothing there. |
| `blender/scene.py` | Builds and renders one job in Blender. |
| `blender/encode.py`, `blender/gifenc.py` | Frames to MP4 and GIF inside Blender. |
| `motion.py` | Which frames make which clip, and the render line that goes over them. |
| `compose.py` | Pillow: type, callouts, the logo, per-site folders, contact sheets. |
| `cards.py` | The designed pictures: covers from a photo or a render, "more than a case". |
| `photos.py` | The covers and the pages picture from photos of the print. |
| `family.py` | Poster, comparison, family clip. |
| `listings.py` | The listing texts. |
| `post.py` | LISTING.md, the print-file bundles and the upload zip per case. |
| `check.py` | Metadata and personal-data check. |
| `art/backdrops.prompt` | The prompt the painted backdrops were made with. |
