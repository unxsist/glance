# Printlet firmware

This optional edition replaces Glance’s idle clock with a tiny printer and a visual countdown. It runs on USB power. A computer is needed to install it once. The animation needs no Wi-Fi, account or printer.

![Standalone robot at 86 percent](printlet/standalone.png)

## Install

1. Read the PCB label. Choose the 2.4″ ESP32-2432S024 or the 2.8″ ESP32-2432S028R. The binaries are different. Do not use a lookalike with another controller or pinout.
2. Quit Glance and close serial monitors. Use a USB data cable. For a dual-port 2.8″ board use micro-USB or USB-A to USB-C.
3. Open the [Printlet installer](printlet/#flash) in desktop Chrome or Edge. Choose the matching board. **Installing replaces its software. Erase removes saved calibration and network settings.** Only proceed if you can lose that data.
4. Choose the correct serial port, confirm installation and wait for completion before unplugging. If needed, hold BOOT, tap RESET and release BOOT to enter the loader. Tap RESET after flashing.

For a manual install, use the merged image from the matching ZIP or the [2.4″ BIN](printlet/firmware/printlet-2432s024.bin) or [2.8″ BIN](printlet/firmware/printlet-2432s028.bin). Flash the image at **0x0**. For example, with esptool 4 and a 2.4″ board, replace PORT with the actual USB serial port.

```sh
esptool.py --chip esp32 --port PORT write_flash 0x0 printlet-2432s024.bin
```

[Restore the regular Glance edition](flash/) to get its idle clock back. Updating via the standard desktop flasher also replaces Printlet.

## Play

- **Show** — the robot, winged heart and cactus each take 22 seconds to build and celebrate for five. Tap the picture or **Next** to change models. Tap the percentage to pause or resume. On a board without touch the loop runs by itself.
- **Timer** — tap **Timer**, then **5M**, **15M** or **25M**. Pause with a tap on the picture or **Pause**. **Stop** asks for confirmation. The countdown continues in that menu. At zero, **Again** repeats the session and **Done** returns to the show. There is no sound. Resetting or losing power clears the timer.
- **Connected** — Glance takes over the panel while connected. A running timer continues and can finish while hidden. Use a charger for an uninterrupted countdown.
- **Display trouble** — click BOOT during the opening splash to cycle drivers, then check the red, green and blue squares. Nothing else may be talking to the board's port then: use a charger, or quit Glance and programs such as SignalRGB. Once the animation is running, short BOOT presses cycle through the network, diagnostics, touch test and calibration pages. See [serial and display details](serial.md).

## Rebuild

These commands require a checkout with the Printlet firmware sources and build scripts. If `scripts/build-printlet-demo.sh` is missing, use the prebuilt images linked above.

Run from the repository root. PlatformIO builds only the two regular editions by default. The Printlet flag keeps the alternate idle screen separate. The web preview uses the same C++ drawing and tap code, compiled with Zig via uv. The host checks need a C++ compiler and Node.js.

```sh
scripts/build-firmware.sh --printlet
scripts/build-printlet-demo.sh
scripts/test-printlet.sh
```

[Back to assembly and real printer setup](printlet.md).
