# Build a Printlet

Start with a tiny mechanical 3D printer. Spin the spool, slide the head and swap the printed robot for a little screen. All moving parts are hand operated. The animation lives on the screen.

[Get the files, try the touchscreen and design an insert](printlet/). The software is free. The display and USB cable are optional hardware you supply.

![The robot version next to the screen version, shown in a CAD illustration](printlet/pair.webp)

## Choose a print

The projects use a Bambu Lab X1 Carbon with a 0.4 mm nozzle, textured PEI, 0.20 mm layers, 3 walls and 15% infill. No supports. These times and weights come from Bambu Studio and include purge. CAD and slicing checks passed. The fit and motion still need a physical test print.

| Build | File and plates | Time | Material |
|---|---|---|---|
| One spool, no electronics | [One-plate 3MF](printlet/printlet-one-plate-x1c.3mf), all nine parts | 2 h 23 min | 82.3 g PLA |
| Colour robot | [2.4″ pack](printlet/printlet-2.4in.zip), plates 1, 2, 3 | About 3 h 11 min | 90 g PLA |
| 2.4″ screen | [2.4″ pack](printlet/printlet-2.4in.zip), plates 1, 2, 4 | About 3 h 29 min | 104.3 g PLA |
| 2.8″ screen | [2.8″ pack](printlet/printlet-2.8in.zip), plates 1, 2, 4 | About 3 h 42 min | 116.1 g PLA |

- **No AMS** — the one-plate project uses a recessed face and grille. The frame fits a 2.4″ Pod if you upgrade later. For a 2.8″ build without an AMS, use the larger pack and substitute the two mono parts for the colour robot and nozzle.
- **Have a Pod already?** Print plates 1 and 2 for the matching size. A standard Glance Pod lifts straight in. Leave its old dock behind.
- **Optional parts** — add plate 3 for the interchangeable colour robot. Plate 5 holds only the LED light bar (2.4″) or pipe (2.8″), printed in clear PETG at 100% infill. It takes about 11 minutes and 0.5 g. Swap spools between plates as needed.
- **Another slicer** — use the individual part files in the ZIP. Keep their supplied orientations. Load the STLs of each colour part together as a multipart object. The inlays occupy the first 0.6 mm. For one spool use the mono robot and nozzle in place of their multicolour equivalents. For a single-colour Pod, assign every volume of the face to the same spool.

## Assemble the frame

![Assembly order with the Pod behind the upright frame, spool above and plate at the front](printlet/exploded.webp)

1. **Start with the arch flat.** Face the rail towards you and put the spool mount at the top left. From the open right end, slide the nozzle onto the rail with its point down. The left end is closed. The head can slide back out on the right.
2. **Stack the spool.** Put one perforated disc on the mount, then the ribbed drum and the second disc. Push the split end of the pin through the stack from the front until both tips clear the back. Support the mount while pressing. Test the spin before continuing.
3. **Seat the arch.** With PRINTLET facing you, press the two square feet straight into the matching holes. The groove and nozzle face forward. Press on the posts, away from the reel.
4. **Fit the bed.** The two pegs go into the front holes. The narrow pull tab points towards you. The bed stays removable.
5. **Add a character.** Slide the nozzle to one side for clearance. Insert the robot’s foot in the short, wide slot with its face towards you. The long, thin slot can take a paper label. Lift the robot straight up before swapping it out.

If a sliding fit binds, clear any first-layer lip and check for a seam on the rail or mating edge. Do not force the split pin or a Pod latch. Keep the small removable pieces away from young children.

## Make your own insert

[Draw on the grid](printlet/#design) or type up to three characters. Download the STL and slice it as supplied, pixels up. The flat back runs to 3 mm and the pixels to 4 mm. For a two-colour design without an AMS, switch filament after the 3 mm layer. The tongue measures 23 × 3 × 4 mm. It fits the same slot on both beds.

## Add a display

The 2.4″ pack fits the ESP32-2432S024. The 2.8″ pack fits the ESP32-2432S028R. Check the code on the PCB, connector layout and size before printing. Both panels have 320 × 240 pixels. A board without touch plays the show automatically.

1. [Flash and test the bare board](printlet-firmware.md), then unplug it. Remove any microSD card.
2. If using the clear part, fit it from inside the face on 2.4″ or through the cover from inside on 2.8″.
3. Place the printed face on a soft cloth, graphics down. Lower the board onto its four pins with the screen down and the USB sockets at the notch.
4. Hook the cover tabs into the USB side first. Swing the cover down until the other three catches engage.
5. Lift out the robot. Lower the closed Pod behind the arch, between the rear stops and front lip. USB exits on the left. Connect USB power. The Pod lifts out for access to BOOT and RESET.

## Follow a real print

Live tracking requires a Glance build that includes the **Printlet** page. If it’s missing from your list of pages, use the regular [Printer page](printer.md) to follow a job. Both regular Glance firmware and the Printlet edition accept the host connection.

1. Connect the display by USB to the computer running Glance. [Add the printer](printer.md#setting-it-up) on your local network with `glancectl printer add`.
2. Add **Printlet** from the board’s available pages and open it. Its page ID is `printlet`. The command `glancectl printer show` opens the separate dashboard.
3. Tap to change the robot into a cat bot without resetting the job. Swipe vertically to select another printer for five minutes. Swipe sideways to change pages.

![Sample job at 86 percent with 23 minutes left](printlet/screen.png) ![Paused job](printlet/printlet-paused.png) ![Cat bot after a completed print](printlet/printlet-cat.png)

Height follows the reported percentage. The model and nozzle motion are decorative. Pauses, faults and stale reports stop the build. A finish report triggers confetti. Glance reads status and cannot move, pause or start your printer.

Without a configured printer, the host plays a labelled demo. Hold to restart it. For the standalone models and countdown, disconnect the host and use the Printlet firmware on USB power.
