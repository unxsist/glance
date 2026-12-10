# The desktop app

One app for macOS, Linux and Windows. It carries the engine (`glanced`) and the firmware for both boards: install it, open it and plug in a board. Everything Glance does is in its window: your boards with their live pictures, a wall of boards, what your agents need, making pages, the deck, flashing, and the settings, with a tray icon for what needs you.

On a Mac there is also the [menu bar app](mac-app.md), which does the same in a menu bar panel and a studio window. Use one of the two.

![The Boards view](img/desktop/boards.png)

## Install

The downloads are on the [releases page](https://github.com/unxsist/glance/releases/latest).

**macOS.** It needs an Apple Silicon Mac with macOS 26 or later. In a terminal:

```sh
curl -fsSL https://raw.githubusercontent.com/unxsist/glance/main/install.sh | bash
```

The script puts `Glance.app` in `~/Applications` (or updates the copy in `/Applications` when there is one) and opens it. By hand: download [`Glance-desktop-macos.tar.gz`](https://github.com/unxsist/glance/releases/latest/download/Glance-desktop-macos.tar.gz), unpack it and move `Glance.app` to Applications. A browser download is quarantined; clear that once:

```sh
xattr -dr com.apple.quarantine /Applications/Glance.app
```

The menu bar app is also `Glance.app`, so either one replaces the other. Its line is `curl -fsSL https://raw.githubusercontent.com/unxsist/glance/main/install.sh | GLANCE_APP=menu-bar bash`.

**Windows.** Download [`Glance-desktop-windows-x64-setup.exe`](https://github.com/unxsist/glance/releases/latest/download/Glance-desktop-windows-x64-setup.exe) or [`Glance-desktop-windows-x64.msi`](https://github.com/unxsist/glance/releases/latest/download/Glance-desktop-windows-x64.msi) and run it. Both install into `C:\Program Files\Glance` for every account, so Windows asks for an administrator once. If SmartScreen stops it, choose **More info**, then **Run anyway**. Boards on Wi-Fi need Windows 11 or Windows Server 2022.

**Linux** (Debian, Ubuntu and their relatives, 64-bit). Download [`Glance-desktop-linux-amd64.deb`](https://github.com/unxsist/glance/releases/latest/download/Glance-desktop-linux-amd64.deb), then:

```sh
sudo apt install ./Glance-desktop-linux-amd64.deb
sudo usermod -aG dialout "$USER"     # uucp on Arch and Fedora; log out and in once
```

Your user needs to be in the `dialout` (or `uucp`) group to open the boards' serial ports. Sharing your screen with a board goes through the desktop portal: it needs `xdg-desktop-portal` with your desktop's backend, PipeWire, and GStreamer's PipeWire element (`gstreamer1.0-pipewire` on Debian and Ubuntu, `gst-plugin-pipewire` on Arch).

### Updating

On a Mac, run the install line again. On Windows and Linux, install the new download over the old one. Your boards, pages, deck, hooks and pairings stay: they live in Glance's own folders, not in the app.

### Where it keeps things

What you set is kept by the engine, in the same files `glanced` uses ([runtime.md](runtime.md#configuration)):

| | macOS and Linux | Windows |
|---|---|---|
| Settings: `config.json`, `control.json`, `deck.json`, `hosts.json`, `make.json`, the widgets | `~/.config/glance/` | `%LOCALAPPDATA%\Glance\` |
| What it remembers: deck approvals, Wi-Fi board keys, plan limits, pages being made | `~/.local/state/glance/` | `%LOCALAPPDATA%\Glance\State\` |

**Settings**, **General** shows the media and widget folders and opens the engine's log.

## The engine

When the app opens it looks for an engine that already runs (`glanced run`, or the Mac menu bar app) and uses it. When none runs it starts its own, and stops that one, and only that one, when you quit. **Settings**, **General**, **Restart the engine** restarts it.

Closing the window keeps Glance in the tray; **Quit Glance** in the tray ends it. With **Open at login** on, it starts in the tray.

If the engine does not start, the window says so with **Start the engine**. **Use another engine** connects to one on another computer by its address and token (`control.json` there); the token crosses the network unencrypted, so do that on a network you trust.

## First run

With no board yet, the window shows one next step: **Plug in a board**. Connect a board with a USB cable that carries data and it shows up by itself. A board that does not answer as a Glance board needs the firmware once: the window says so and offers the [browser flasher](https://unxsist.github.io/glance/flash/), and the **Flash** view does the same from the app.

No board to hand? **Open a virtual one** adds a board on screen that the engine drives like a real one.

## Boards

Your boards side by side along the top, each with its live picture, how it is connected (USB, Wi-Fi or virtual), what it shows and how many things wait for you on it. Click one to put it on the stage:

- **Its live picture**, large. Click it to tap the board, drag across it to swipe.
- **Its pages**, underneath, in the order a swipe goes through them; the one on screen says so. Click a page to show it. Drag a page to move it, or press Alt and an arrow key on it. The × (or Delete) takes a page off the board.
- **Not on this board**: the shelf of pages the board does not go through. Click one to add it at the end, or drag it into its place. A page dragged onto the shelf comes off. The agents page and the agent canvas stay on every board, since agents expect them. **Back to the default list** gives the board the default list again (Pages, The default list).
- **Beside it**: its name (click it to rename the board), **Brightness**, **Upside down** and its own colours (**Global** follows Settings). Under **Light**: **Follow the room's light** (the board's light sensor), **Dim at night**, **Dim while you are away** (while this computer is locked or idle; a request still lights it), and **LED for what waits** (amber while something waits for you, red for ten seconds after a run failed). Under **Connection**: the port and rate, or the Wi-Fi signal, network and address, and trouble on the line. Under **Board**: the firmware, with **Update** when the app carries a newer one for a board on USB, the model and panel, frames and data a second, and its id. A virtual board has its BOOT button there (**Press** shows the next page, **Hold** turns the picture round) and **Remove this virtual board**.

**A picture or a video.** Drop one on a board's picture, or **Choose a file…**. **Colour** sends it as a full-colour photo; **Holo** posterises it into the theme's colours, which costs the link least. It stays on the board's canvas page until something else draws there; **Clear** (or **Stop** for a video) gives the page back.

**Add a board**, the last place along the top, lists the three ways. A board on USB adds itself; a port that looks like a board without Glance gets a link to **Flash**. **On Wi-Fi** sets up a board that is on USB now. **Virtual** opens one on screen that the engine drives like a real board.

**Wi-Fi.** A board set up once over USB runs from any charger on the same network ([wireless.md](wireless.md)). Pick the board, then **Set up** under **Connection** (or **Set up** under **Add a board**), type the network name and the password, and press **Send to** the board: the password goes over the cable to the board and is not kept on the computer. A board on Wi-Fi shows its signal, state, network, address and pairing there, with **Refresh**, **Forget network** (the board turns Wi-Fi off) and **Unpair** (for a lost board: this computer stops accepting it). A paired board that is switched off or out of reach stays along the top as **Away**, so it can still be unpaired. **Add a board** also shows this computer's side: the port it listens on and what it has seen. If your system asks whether Glance may use the network, allow it on private networks.

## Wall

Two to four boards next to each other act as one screen ([wall.md](wall.md)). Without a wall, pick the boards and make one. With one, the view shows the wall as the boards draw it:

- **Spacing** with the **Test card**: move the slider until the card's lines run straight across the bezels.
- **Arrange by tapping**: every board shows TAP; tap them left to right, top row first. **Use this order** hangs them as listed, without tapping. **Identify** shows each board's name and place.
- **Wall pages**: the pages a swipe goes through, from **Each board its own** to the panoramic clock, the wall pulse, wall rain and wall media.
- Per board: **Upright** or **Turned**, and **Pin** to keep its own pages.
- **Together**: a session's detail on the board next door, a permission request on a free board, and one sweep across the wall when an agent waits.

**Take the wall apart** ends it.

![The Wall view](img/desktop/wall.png)

## Agents

What your coding agents are doing and what they need ([agents.md](agents.md)):

- **Needs you**: each waiting request in full, with **Allow**, **Deny** and, where the agent offers one, an always-allow rule. A request that hides characters (shown as `?`) can only be denied here, as on the board. A question is answered on a board, or in the agent's own window.
- **Running**: the agent sessions Glance sees, with the machine they run on.
- **Reporting to Glance**: which agents report. **Install**, **Update** and **Remove** show the exact change to the agent's settings as a diff first, leave the rest of your settings alone and keep a backup next to each file. T3 Code needs nothing installed; its row says whether Glance reads its threads, and if not, why: not running, signing in, or what is in the way ([t3.md](t3.md)).
- **Machines**: this computer and the others. **Pair another machine** follows OpenCode on another computer ([opencode.md](opencode.md#pairing-another-machine)): let its server listen on the network, get a pairing code there, and enter its address and the code here.

![The Agents view, adding Glance's hooks to Codex](img/desktop/agents.png)

## Pages

Three tabs:

- **Make a page.** Describe a page and your own coding agent (Claude Code or Codex, with your own sign-in) writes it ([make.md](make.md)). Choose the agent and the board and press **Make it**. While it works you see its steps and its latest draft; when it is ready, the page in all three themes, what the code does and the code itself. Nothing runs as a page until you press **Install**, which approves exactly that code; code that needs care asks you to tick that you read it. **Discard** throws it away. Under **Made pages**, **Change** asks for a change and **Show** puts the page on a board.
- **Widgets.** Every script in the widget folder is a page ([widgets.md](widgets.md)). Each widget with its state and last error, **Show on a board** and **Reveal**; the folder (**Open folder**), the runtimes found, and **Install examples**, which copies the bundled examples into your folder.
- **The default list.** The pages a board without a list of its own goes through, in order. A board gets a list of its own when you change its pages under **Boards**.

![A page waiting to be installed](img/desktop/pages-make.png)

## Deck

The keys of the deck page ([deck.md](deck.md)), a tab per deck page, with a live board that shows the deck. Select a key to change its label, colour and icon, what a tap does (run a command, show a page, go to another deck page, open a link, file or folder, start an app, press keys, type text, a media key, call a web address, launch an agent, or several steps), and what lights it up: the result of its own command, or a check of its own. Drag keys to swap them; **+ Page** adds a page. Changes are written to `deck.json` and show on your boards at once.

A key that runs something waits for your **Allow** before a board will run it, here or on the board. The view shows exactly what it runs. A key you change asks again.

![The Deck view](img/desktop/deck.png)

## Flash

Puts the Glance firmware on a board ([serial.md](serial.md)). Every board on USB is listed: one that already runs Glance says which board it is, and gets new firmware the same way. For a board that runs something else, choose the 2.4" ESP32-2432S024 or the 2.8" ESP32-2432S028; the model is printed on the back. The firmware comes with the app: **Stable**, what most boards run, and **Preview**, the newest, when the app carries one. **Erase and flash** writes it and shows the progress and what the flasher says. If the board does not connect: hold BOOT, tap RST, let go of BOOT, and try again.

## Settings

**General.** The colours (neon, amber or matrix) for every board without its own and for the app's window, the night (from, until and how bright), **Open at login**, the media and widget folders, **Open to this network** for the control API and the studio (the token still guards it, but it travels unencrypted), the engine's version, **Show the engine's log** and **Restart the engine**.

**Agent access.** How agents and scripts reach the boards ([agent-api.md](agent-api.md)):

- the control API's address, and where `glancectl` finds it and the token;
- `glancectl` and `glanced`, linked into a folder on your PATH with **Link here**, or the line to do it by hand (on Windows, the folder to add to your PATH);
- the MCP set-ups for OpenCode, Claude Code and Codex, ready to copy;
- **Send a test card**.

![Agent access](img/desktop/settings-access.png)

**Screen mirror.** The `screen-mirror` page shows a screen or a window of this computer on a board. **Share a screen**: on Linux and Windows the system asks which screen or window; on macOS it is the main display, after you allow Screen Recording. Choose **Holo** (posterised into the theme's colours, and it keeps up) or **Colour** (a full-colour photo, about a second each over USB), the rate, and which boards show it. Tapping the page on the board switches between the two looks. **Stop sharing** ends it.

**Self-test.** The engine's checks, line by line: the system, the config, the assets and firmware, the command-line tools, serial ports and boards, Wi-Fi, the control API, the agents and the widgets. **Copy the report** puts it on the clipboard, to send along with what you saw.

## The tray

Glance keeps an icon in the tray (the menu bar on macOS) while it runs. Its menu, on all three systems: what is going on, what needs you, each board with its pages, **Open Glance** and **Quit Glance**. On macOS and Windows a click opens a small window instead: the waiting request with **Allow** and **Deny**, a page being made or waiting to be installed, machines that are not reached, and every board with its quick pages. On Linux a click shows the menu.

![The tray window](img/desktop/tray.png)

## Building it

How the app is built and tested, and how it fits together with the engine, is in the [`desktop/`](../desktop/) folder of the repository.
