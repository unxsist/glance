# Publishing the cases

Listing drafts for MakerWorld and Printables, one per case:
[pod](pod.md), [link](link.md), [terminal](terminal.md),
[console](console.md), [radio](radio.md). Nothing has been uploaded and no
account was made. This page is the list of what the owner does before and
while publishing.

**Do not publish a case before it has been printed.** So far only the Pod's
fit-test part has been printed (it fits). Every draft carries a line marked
`NOT TEST-PRINTED`; that line comes out only when the case's box below is
ticked.

## 1. Test prints

Per case, in this order, so a misfit costs minutes and not hours:

- [ ] `fit-test` of that case (the Pod's is done: "snug and great fit").
- [ ] The cover, pressed into the fit test with the board in it. This is the
      untested part every case shares: do the two tabs hook, do the three
      latches click, does it come out again with a pin, is the opening over
      BOOT and RST in the right place.
- [ ] The whole case in one colour.
- [ ] The whole case in its colours.

What to look at, per case:

| Case | Check on the print |
|---|---|
| Pod | Screen flush behind the bezel (else change `Board.stack`). Light bar lights up. Pod stays in the dock when tapped. Name plate presses in. |
| Link | Which key fits: `link-key`, `-tight` or `-loose`. Two links keyed: can you lift the pair at one end? Angled USB-C plug in the bay, cover on. A row of three on feet: does it stay put when tapped? One link on a screw. Then set `glancectl wall spacing 20 8` and look at the test card across two links. |
| Terminal | Back clicks in and comes out. Head slides onto the foot and stays. Tapping the keys at the screen's edge through the deeper mask. |
| Console | Both cheeks slide on; do they stay on when you pick it up? Pencil on the white fields. Does it slide on the desk when tapped? |
| Radio | Speaker between the ribs, back on. The two small plugs under the board's edge. Straight USB-C plug and its bend. If you try a cell: polarity first, and whether the board charges it at all. |

Write what you find into the case's README under "What is unverified" (move
confirmed points out of that list), and correct numbers in
`hardware/cases/common/glance_case.py` or the case's script. Then rebuild:

```sh
uv run --with build123d==0.14.0 --with trimesh --with rtree python hardware/cases/build.py --check
```

- [ ] Pod printed and fitted
- [ ] Link printed and fitted (at least two links, keys, feet)
- [ ] Terminal printed and fitted
- [ ] Console printed and fitted
- [ ] Radio printed and fitted

## 2. Photos

Both sites accept renders, but a listing with only renders reads as
untested.

- [ ] At least one photo of each printed case with a board running Glance.
- [ ] Put the photo first in the listing and the renders after it. Say in the
      description which pictures are renders (the drafts do).
- [ ] If the print's colours differ from the render's, say so or re-render:
      the colours are in `PALETTE` in `glance_case.py`.

The renders to upload are in `hardware/cases/<name>/img/`; each draft lists
them in upload order.

## 3. Files to upload

Per case, from `hardware/cases/<name>/print/`:

- [ ] Every `.stl` (one per colour per part) and every `.step`.
- [ ] A slicer project. The `.3mf` files here are plain meshes with colours,
      one object per colour; they have **not** been opened in Bambu Studio or
      OrcaSlicer, and they are not print profiles. For MakerWorld, make the
      project by hand: import the part's STLs together ("load as a single
      object with multiple parts": Yes), assign filaments, slice, save as
      3MF, and upload that as the print profile. Do it after the test print,
      with the settings that worked.
- [ ] Link to the source in the description instead of uploading scripts:
      `https://github.com/unxsist/glance/tree/main/hardware/cases/<name>`.

## 4. Licence

The owner's choice: free to share and remix with credit, no selling.

- [ ] MakerWorld: licence **"CC BY-NC"** (Creative Commons Attribution-
      NonCommercial). Not the "Standard Digital File License" the form may
      offer first: that one is more restrictive than the owner wants.
- [ ] Printables: licence **"Creative Commons — Attribution — Noncommercial"**
      (CC BY-NC 4.0).
- [ ] The option names above are from memory, not checked against the sites
      today. If a menu words them differently, pick the one that is
      Attribution + NonCommercial, without ShareAlike and without
      NoDerivatives.
- [ ] MakerWorld's exclusive or commercial-licence programmes do not go with
      this licence; leave them off.

`hardware/LICENSE` says the same for the repository.

## 5. Upload, per site

- [ ] Sign in with the owner's own account (none was created for this).
- [ ] New model. Paste title, summary and description from the draft. Delete
      the `NOT TEST-PRINTED` line only if section 1 is ticked for that case,
      and replace it with what was printed, on which printer, in which
      filament.
- [ ] Category and tags from the draft.
- [ ] Pictures in the draft's order, real photo first.
- [ ] Files as in section 3.
- [ ] Licence as in section 4.
- [ ] Check that the name is free of other people's product names (the
      drafts use none) and that the description links the repository and the
      flasher.
- [ ] Publish one case first (the Pod), read how it looks, then the others.
- [ ] Afterwards: put the listing links into `hardware/README.md`.

## Open choices

- **Names.** Pod, Link, Terminal, Console, Radio are working names. Each
  listing title starts with "Glance" so the family is found together.
- **Colours.** Each draft names the colours of the renders. The Pod and the
  Link follow the app's look (blue-black, one cyan accent); the Pod also has
  amber marks, which can be printed in cyan instead.
- **One listing or five.** The drafts are one per case. A sixth "family"
  listing that links the five is optional.
