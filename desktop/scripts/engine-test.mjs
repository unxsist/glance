// The front end against a real engine.
//
// Starts `glanced` with two virtual boards and the sample agents on a
// throwaway config (nothing of yours is read or written: HOME and the config
// paths point into a temporary folder, no serial port is opened), serves the
// built front end, opens it in headless Chromium and checks that the Boards
// view shows those boards live, that picking a page and turning a board
// upside down reach the engine, that Allow answers a waiting permission, that
// Flash shows the one firmware there is, that the Wi-Fi card, the wall, the
// Pages view, a hook's diff, Agent access, the screen mirror and the
// self-test work against it, and that the app says so when the engine goes
// away. No hook is ever applied: the test only looks at the change.
//
//   npm run build && npm run test:engine
//   GLANCED=/path/to/glanced CHROME=/path/to/chromium npm run test:engine

import { spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import puppeteer from "puppeteer-core";
import { findBrowser, serveDist } from "./serve.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));
const app = path.join(here, "..", "..", "app");

function findEngine() {
  // The newest build wins: an engine older than the app lacks what the Agents view needs.
  const exe = process.platform === "win32" ? "glanced.exe" : "glanced";
  const folders = [".build/release", ".build/debug", ".build-desktop/release", ".build-desktop/debug"];
  // Where the newer build system (the default on Windows) puts products.
  for (const build of [".build", ".build-desktop"]) {
    const products = path.join(app, build, "out", "Products");
    if (fs.existsSync(products)) folders.push(...fs.readdirSync(products).map((d) => path.join(build, "out", "Products", d)));
  }
  const built = folders
    .map((d) => path.join(app, d, exe))
    .filter((c) => fs.existsSync(c))
    .sort((a, b) => fs.statSync(b).mtimeMs - fs.statSync(a).mtimeMs);
  const found = process.env.GLANCED || built[0];
  if (!found) throw new Error("no glanced found: build it (cd app && swift build --product glanced) or set GLANCED");
  return found;
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function until(what, check, timeout = 15000) {
  const end = Date.now() + timeout;
  let last;
  while (Date.now() < end) {
    try {
      last = await check();
      if (last) return last;
    } catch (error) {
      last = error;
    }
    await sleep(100);
  }
  throw new Error(`timed out waiting for: ${what}${last instanceof Error ? ` (${last.message})` : ""}`);
}

let failures = 0;
function check(name, ok, detail = "") {
  if (!ok) failures += 1;
  console.log(`${ok ? "ok  " : "FAIL"}  ${name}${detail ? `  ${detail}` : ""}`);
}

const dir = fs.mkdtempSync(path.join(os.tmpdir(), "glance-desktop-test-"));
const out = path.join(here, "..", "test-out");
fs.mkdirSync(out, { recursive: true });
fs.mkdirSync(path.join(dir, "home"), { recursive: true });
// A Windows profile always has these; Foundation's cookie store stops the program without them.
if (process.platform === "win32") for (const sub of ["Local", "Roaming"]) fs.mkdirSync(path.join(dir, "home", "AppData", sub), { recursive: true });
// The config sits where the engine looks for deck.json, so the engine hands the deck out
// (on Windows that is %LOCALAPPDATA%\Glance, pointed into the temporary folder too).
const configDir = process.platform === "win32" ? path.join(dir, "local", "Glance") : path.join(dir, "xdg", "glance");
fs.mkdirSync(configDir, { recursive: true });
const config = path.join(configDir, "config.json");
const firmware = path.join(here, "..", "..", "docs", "flash");
const control = path.join(dir, "control.json");
const engineLog = fs.openSync(path.join(dir, "engine.log"), "a");
const binary = findEngine();
console.log(`engine binary ${path.relative(process.cwd(), binary)}`);
const engine = spawn(
  binary,
  ["run", "--virtual", "2", "--cockpit", "sample", "--no-serial", "--port", "0", "--config", config, "--control-config", control, "--widgets", path.join(dir, "widgets"), "--quiet"],
  {
    stdio: ["ignore", engineLog, engineLog],
    env: { ...process.env, HOME: path.join(dir, "home"), USERPROFILE: path.join(dir, "home"), LOCALAPPDATA: path.join(dir, "local"), APPDATA: path.join(dir, "roaming"), XDG_CONFIG_HOME: path.join(dir, "xdg"), XDG_CACHE_HOME: path.join(dir, "cache"), XDG_DATA_HOME: path.join(dir, "data"), XDG_STATE_HOME: path.join(dir, "state"), GLANCE_CONFIG: config, GLANCE_CONTROL_CONFIG: control, CLAUDE_CONFIG_DIR: path.join(dir, "home", ".claude"), CODEX_HOME: path.join(dir, "home", ".codex"), GLANCE_FIRMWARE: fs.existsSync(firmware) ? firmware : "" },
  },
);
let engineExited = false;
engine.on("exit", () => (engineExited = true));

let browser;
let server;
try {
  const { url, token } = await until("the engine's control.json", () => {
    if (engineExited) throw new Error(`the engine exited: ${fs.readFileSync(path.join(dir, "engine.log"), "utf8").slice(-400)}`);
    return fs.existsSync(control) && JSON.parse(fs.readFileSync(control, "utf8"));
  });
  const api = async (pathname, body) => {
    const response = await fetch(url + pathname, {
      method: body ? "POST" : "GET",
      headers: { Authorization: `Bearer ${token}`, ...(body ? { "Content-Type": "application/json" } : {}) },
      body: body ? JSON.stringify(body) : undefined,
    });
    return response.json();
  };
  const state = () => api("/v1/studio/state");
  await until("two live boards in the engine", async () => (await state()).boards.filter((b) => b.status === "live").length === 2);
  const before = await state();
  // Static pages, so what the test sees only changes when it changes something.
  for (const board of before.boards) await api("/v1/studio/command", { op: "pages", board: board.id, pages: ["cockpit", "clock", "launch"] });
  const names = before.boards.map((b) => b.name);
  console.log(`engine at ${url} with boards ${names.join(", ")}`);

  server = await serveDist({ engine: url });
  browser = await puppeteer.launch({ executablePath: findBrowser(), headless: true, args: ["--no-sandbox", "--disable-gpu", "--hide-scrollbars"] });
  const page = await browser.newPage();
  await page.setViewport({ width: 1280, height: 800 });
  // Screenshots of the resting state, as the stills take them; nothing here waits on motion.
  await page.emulateMediaFeatures([{ name: "prefers-reduced-motion", value: "reduce" }]);
  const errors = [];
  page.on("pageerror", (error) => errors.push(error.message));
  await page.goto(`${server.url}/#token=${token}`);

  // Boards
  await page.waitForSelector(".brail [data-board]", { timeout: 15000 });
  const listed = await until("both boards along the top", async () => {
    const found = await page.$$eval(".brail [data-board] b", (els) => els.map((e) => e.textContent));
    return found.length === 2 && found;
  });
  check("the Boards view shows the engine's boards along the top", JSON.stringify(listed) === JSON.stringify(names), listed.join(", "));
  const lines = await page.$$eval(".brail [data-board] .st:not(.dim)", (els) => els.map((e) => e.textContent.trim()));
  check("each is described in plain words", lines.every((l) => l === "Virtual board"), lines.join(" | "));
  check("the address bar no longer carries the token", !(await page.evaluate(() => location.href)).includes(token));

  const colours = (selector) =>
    page.$eval(selector, (canvas) => {
      if (!canvas.width) return 0;
      const data = canvas.getContext("2d").getImageData(0, 0, canvas.width, canvas.height).data;
      const seen = new Set();
      for (let i = 0; i < data.length; i += 4 * 37) seen.add((data[i] << 16) | (data[i + 1] << 8) | data[i + 2]);
      return seen.size;
    });
  const live = await until("a picture on every board", async () => {
    const counts = [];
    for (const board of before.boards) counts.push(await colours(`.brail [data-board="${board.id}"] canvas`));
    return counts.every((n) => n > 8) && counts;
  });
  check("every board shows its live picture", true, `${live.join(" and ")} colours sampled`);
  // The mirror is drawn from the board's own 320x240 picture, into as many pixels as its box has on this screen.
  const size = await page.$eval(".bpic .board canvas", (c) => ({ picture: c.dataset.picture, drawn: `${c.width}x${c.height}`, box: [c.clientWidth, c.clientHeight] }));
  check("the large mirror shows the board's own 320x240", size.picture === "320x240", `${size.picture} drawn at ${size.drawn}`);
  check("at one pixel per screen pixel", Math.abs(Number(size.drawn.split("x")[0]) - size.box[0]) <= 1, `box ${size.box.join("x")}`);

  // Page picker
  const first = before.boards[0].id;
  const pagesOf = async () => (await state()).boards.find((b) => b.id === first);
  await page.click('.reel .ptile[data-page="clock"] .pshow');
  await until("the engine to show the clock", async () => (await pagesOf()).page === "clock");
  await page.waitForSelector('.reel .ptile.on[data-page="clock"]');
  check("picking a page changes the board", true);
  const line = await until("the row of boards to name the new page", async () => {
    const text = await page.$eval(`.brail [data-board="${first}"] .st.dim`, (e) => e.textContent.trim());
    return text === "Clock" && text;
  });
  check("the row of boards says what the board shows now", line === "Clock", line);

  // Its pages in order: one dragged to the front, one taken off, one added from below, then the default list again.
  const listed0 = (await pagesOf()).pages.map((p) => p.id);
  const moved = listed0.find((id, i) => i > 1 && id !== "clock") ?? listed0[listed0.length - 1];
  const from = await (await page.$(`.reel .ptile[data-page="${moved}"]`)).boundingBox();
  const to = await (await page.$(`.reel .ptile[data-page="${listed0[0]}"]`)).boundingBox();
  await page.mouse.move(from.x + from.width / 2, from.y + from.height / 3);
  await page.mouse.down();
  for (let i = 1; i <= 10; i += 1) {
    await page.mouse.move(from.x + from.width / 2 + (to.x - from.x) * (i / 10), from.y + from.height / 3 + (to.y - from.y) * (i / 10));
    await sleep(20);
  }
  await page.mouse.up();
  const reordered = await until("the engine to take the new order", async () => {
    const b = await pagesOf();
    return b.pages[0]?.id === moved && b.customPages && b.pages.map((p) => p.id);
  });
  check("dragging a page to the front reorders the board", reordered.length === listed0.length, reordered.slice(0, 3).join(", "));
  // The agent feed and canvas stay on every board; another page comes off.
  const agentPages = new Set((await state()).pages.filter((p) => p.source === "agent").map((p) => p.id));
  const last = [...reordered].reverse().find((id) => !agentPages.has(id) && id !== moved);
  const fixedTile = reordered.find((id) => agentPages.has(id));
  if (fixedTile) check("an agent page has no way off the board", !(await page.$(`.reel .ptile[data-page="${fixedTile}"] [data-action="take-off"]`)), fixedTile);
  await page.hover(`.reel .ptile[data-page="${last}"]`);
  await page.click(`.reel .ptile[data-page="${last}"] [data-action="take-off"]`);
  await until("the engine to take the page off", async () => !(await pagesOf()).pages.some((p) => p.id === last));
  await page.waitForSelector(`.shelf .pchip[data-page="${last}"]`);
  check("a page taken off goes to the pages below", true, last);
  await page.click(`.shelf .pchip[data-page="${last}"]`);
  const added = await until("the engine to add it back", async () => {
    const ids = (await pagesOf()).pages.map((p) => p.id);
    return ids.includes(last) && ids;
  });
  check("a page clicked below is added to the board", added.length === listed0.length, added.join(", "));
  await page.click('[data-action="default-pages"]');
  await until("the board to follow the default list again", async () => (await pagesOf()).customPages === false);
  check("back to the default list", true);

  // Upside down
  await page.click('.binsp [data-action="flip"]');
  await until("the engine to turn the board over", async () => (await pagesOf()).flipped === true);
  await page.waitForSelector('.binsp .tg.on[data-action="flip"]');
  check("upside down reaches the engine and comes back", true);

  // Renamed where the name stands.
  await page.$eval('.binsp [data-field="name"]', (e) => (e.focus(), e.select()));
  await page.keyboard.type("Bench");
  await page.keyboard.press("Enter");
  await until("the engine to take the name", async () => (await pagesOf()).name === "Bench");
  await page.waitForFunction((id) => document.querySelector(`.brail [data-board="${id}"] b`)?.textContent === "Bench", {}, first);
  check("a name typed in the inspector renames the board", true);

  // Touch on the mirror: a swipe to the next page, as a finger would.
  const box = await (await page.$(".bpic .board .sc")).boundingBox();
  await page.mouse.move(box.x + box.width * 0.8, box.y + box.height / 2);
  await page.mouse.down();
  for (let i = 1; i <= 8; i += 1) {
    await page.mouse.move(box.x + box.width * (0.8 - 0.07 * i), box.y + box.height / 2);
    await sleep(15);
  }
  await page.mouse.up();
  await until("a drag across the mirror to change the page", async () => (await state()).boards.find((b) => b.id === first).page !== "clock");
  check("dragging across the mirror swipes the board", true);

  await page.screenshot({ path: path.join(out, "engine-boards.png") });

  // Agents: Allow answers the waiting permission.
  const waitingBefore = (await state()).cockpit.list.flatMap((s) => s.waiting);
  const permission = waitingBefore.find((w) => w.kind === "permission");
  check("the engine has a permission waiting", Boolean(permission), permission?.detail ?? "");
  if (!permission?.id) throw new Error("this glanced is older than the app (no request id in its state): rebuild it, or set GLANCED");
  const badge = await page.$eval('[data-place="agents"] .n', (e) => e.textContent.trim());
  check("the rail counts what needs you", badge === String(waitingBefore.length), badge);
  await page.click('[data-place="agents"]');
  await page.waitForSelector(`[data-request="${permission.id}"]`);
  const shown = await page.$eval(`[data-request="${permission.id}"] .code`, (e) => e.textContent.trim());
  check("the request is shown as the engine has it", shown === permission.shown, shown);
  await page.screenshot({ path: path.join(out, "engine-agents.png") });
  await page.click(`[data-request="${permission.id}"] [data-answer="once"]`);
  await until("the engine to take the answer", async () => !(await state()).cockpit.list.flatMap((s) => s.waiting).some((w) => w.id === permission.id));
  await page.waitForSelector(`[data-request="${permission.id}"]`, { hidden: true });
  check("Allow answers it and it leaves the list", true);

  // Deck: a key typed in the editor lands in deck.json.
  const deck = (await state()).deck;
  check("the engine hands out its deck", Boolean(deck?.pages?.length), deck ? `${deck.pages.length} page(s)` : "none");
  await page.click('[data-place="deck"]');
  await page.waitForSelector(".keys .key");
  await page.click('.keys [data-slot="0"]');
  await page.waitForSelector('[data-editor="0"] [data-field="label"]');
  await page.$eval('[data-editor="0"] [data-field="label"]', (e) => (e.focus(), e.select()));
  await page.keyboard.type("Build");
  const written = await until("the engine to take the new label", async () => (await state()).deck?.pages[0]?.keys[0]?.label === "Build");
  check("a label typed in the editor reaches the engine", Boolean(written));
  const file = path.join(configDir, "deck.json");
  check("and is written to deck.json", fs.existsSync(file) && fs.readFileSync(file, "utf8").includes('"Build"'));
  await page.screenshot({ path: path.join(out, "engine-deck.png") });

  // Wi-Fi: this computer's side, where a board is added.
  await page.click('[data-place="boards"]');
  await page.waitForSelector('[data-action="add"]');
  await page.click('[data-action="add"]');
  const wifi = await until("this computer's Wi-Fi side", async () => {
    const text = await page.$eval('[data-panel="add"]', (e) => e.textContent).catch(() => "");
    return /This computer/.test(text) && text;
  });
  check("Add a board shows this computer's Wi-Fi side", Boolean(wifi));
  await page.screenshot({ path: path.join(out, "engine-wifi.png") });

  // Wall: the two boards hung in a row, then the test card.
  await page.click('[data-place="wall"]');
  await page.waitForSelector('[data-action="use-order"]');
  await page.$$eval(".wchoose .wpick:not(.on)", (els) => els.forEach((e) => e.click()));
  await page.click('[data-action="use-order"]');
  const wall = await until("the engine to make a wall", async () => (await state()).wall?.boards?.length === 2 && (await state()).wall);
  check("making a wall reaches the engine", wall.rows === 1 && wall.boards.length === 2, `${wall.columns} x ${wall.rows}`);
  await page.waitForSelector(".wallpic canvas");
  await page.click('[data-action="test-card"]');
  await until("the test card on the wall", async () => (await state()).wall?.page === "wall-align");
  check("the test card shows on the wall", true);
  await page.screenshot({ path: path.join(out, "engine-wall.png") });
  await page.click('[data-action="test-card"]');
  await until("the wall back to its pages", async () => (await state()).wall?.page !== "wall-align");

  // Pages: the runtimes, the example widgets, and making a page.
  await page.click('[data-place="pages"]');
  await page.waitForSelector('[data-panel="describe"]');
  await page.screenshot({ path: path.join(out, "engine-pages.png") });
  const widgetsInfo = await api("/v1/studio/command", { op: "widgetsInfo" });
  check("the engine lists every runtime, found or not", (widgetsInfo.runtimes ?? []).length >= 4, (widgetsInfo.runtimes ?? []).map((r) => `${r.name} ${r.path ? "found" : "missing"}`).join(", "));
  await page.click('[data-tab="widgets"]');
  if (widgetsInfo.examples && !widgetsInfo.refusal) {
    await page.waitForSelector('[data-action="examples"]:not([disabled])');
    await page.click('[data-action="examples"]');
    const widgets = await until("the example widgets as pages", async () => ((await state()).widgets?.length ?? 0) >= 3 && (await state()).widgets);
    await page.waitForSelector(".wdg");
    check("installing the examples gives widget pages", true, `${widgets.length} widgets`);
  } else check("the Pages view shows why there are no examples", true, widgetsInfo.refusal ?? "no examples in this build");
  await page.screenshot({ path: path.join(out, "engine-pages-widgets.png") });

  // Agents: a hook goes in only after its change is shown. The test looks, and cancels.
  await page.click('[data-place="agents"]');
  const install = await page.waitForSelector('[data-action="install-hook"]', { timeout: 4000 }).catch(() => null);
  if (install) {
    await install.click();
    await page.waitForSelector(".hplan pre.diff");
    const planned = await page.$eval(".hplan", (e) => e.textContent);
    check("installing a hook shows the change first", /Adding to/.test(planned) && planned.includes("+"), planned.slice(0, 60));
    await page.screenshot({ path: path.join(out, "engine-agents-hook.png") });
    await page.click('[data-action="cancel-hook"]');
    await page.waitForSelector(".hplan", { hidden: true });
  } else check("installing a hook shows the change first", true, "no agent program without its hook on this computer");

  // Settings: the board colours and the night, for every board.
  await page.click('[data-place="settings"]');
  await page.waitForSelector(".theme");
  const offered = await page.$$eval(".theme", (els) => els.map((e) => e.dataset.theme));
  check("the colours offered are the engine's", offered.length >= 2 && offered.includes("neon"), offered.join(", "));
  const was = (await state()).theme;
  const other = offered.find((t) => t !== was);
  await page.click(`.theme[data-theme="${other}"]`);
  await until("the engine to take the colours", async () => (await state()).theme === other);
  check("picking colours changes every board", true, other);
  await page.$eval('[data-field="night-start"]', (e) => (e.focus(), e.select()));
  await page.keyboard.type("23:30");
  await page.keyboard.press("Enter");
  await until("the engine to take the night", async () => (await state()).night.start === 23 * 60 + 30);
  check("the night starts when it is typed", true);
  await page.screenshot({ path: path.join(out, "engine-settings.png") });

  // Agent access: the token is the app's own, a test card goes through the control API.
  await page.click('[data-tab="access"]');
  await page.waitForSelector("[data-token]");
  const masked = await page.$eval("[data-token]", (e) => e.textContent.trim());
  check("the token is hidden until asked for", !masked.includes(token) && /•/.test(masked));
  await page.click('[data-action="show-token"]');
  check("and shown when asked for", (await page.$eval("[data-token]", (e) => e.textContent.trim())) === token);
  await page.click('[data-action="show-token"]');
  await page.click('[data-action="test-card"]');
  const sent = await until("the test card to be sent", async () => {
    const text = await page.$eval('[data-action="test-card"] + span', (e) => e.textContent).catch(() => "");
    return text && text;
  });
  check("a test card goes through the control API", /^Sent/.test(sent), sent);
  await page.waitForSelector("[data-tool]");
  await page.screenshot({ path: path.join(out, "engine-settings-access.png") });

  // Screen mirror: a stand-in for the system's picker, the mirror page on a board, frames reaching it.
  await page.evaluate(() => {
    const c = document.createElement("canvas");
    c.width = 1280;
    c.height = 800;
    const g = c.getContext("2d");
    setInterval(() => {
      g.fillStyle = "#20283a";
      g.fillRect(0, 0, 1280, 800);
      for (let i = 0; i < 24; i++) {
        g.fillStyle = ["#7fd1ff", "#f6c177", "#c4a7e7", "#9ccfd8"][i % 4];
        g.fillRect(120 + (i % 3) * 30, 90 + i * 26, 200 + ((i * 97) % 600), 12);
      }
    }, 100);
    const stream = c.captureStream(10);
    navigator.mediaDevices.getDisplayMedia = async () => stream;
  });
  await page.click('[data-tab="mirror"]');
  await page.click('[data-action="share"]');
  await page.click(`[data-board="${first}"] [data-action="show-mirror"]`);
  await until("the board to show the mirror", async () => (await state()).boards.find((b) => b.id === first).page === "screen-mirror");
  const mirrorLive = await until("frames to reach the engine", async () => (await state()).mirror?.live === true);
  check("a shared screen reaches the mirror page", mirrorLive);
  await page.screenshot({ path: path.join(out, "engine-mirror.png") });
  await page.click('[data-action="stop-share"]');

  // Self-test: the engine's own checks.
  await page.click('[data-tab="doctor"]');
  const doctorLines = await until("the self-test", async () => {
    const n = await page.$$eval(".hk.doc", (els) => els.length);
    return n > 5 && n;
  }, 60000);
  check("the self-test lists the engine's checks", true, `${doctorLines} lines`);
  await page.screenshot({ path: path.join(out, "engine-doctor.png") });

  // Flash: this engine does not look at USB; it says so, and still knows its firmware.
  await page.click('[data-place="flash"]');
  await page.waitForSelector("[data-ports]");
  const said = await page.$eval("[data-ports]", (e) => e.textContent.trim());
  check("the Flash view says it cannot reach USB here", /does not look at USB/.test(said), said);
  const firmwareState = (await state()).firmware;
  check("the engine names its firmware", !fs.existsSync(firmware) || Boolean(firmwareState?.stable?.version), JSON.stringify(firmwareState));
  if (fs.existsSync(firmware)) {
    // docs/flash has one channel: the view shows that firmware, and no choice.
    check("the engine offers one firmware channel", JSON.stringify(firmwareState?.channels) === '["stable"]' && firmwareState?.preview === null, JSON.stringify(firmwareState));
    const line = await page.$eval('[data-firmware="stable"]', (e) => [...e.children].map((c) => c.textContent.trim()).join(" ")).catch(() => "");
    const choice = await page.$('[data-channel]');
    check("the Flash view shows the firmware without a choice", line === `Firmware ${firmwareState.stable.version}` && choice === null, line);
    const preview = await api("/v1/studio/command", { op: "flash", port: "/dev/ttyNOTHERE", channel: "preview" });
    check("it refuses a preview, saying there is none", preview.ok === false && /no preview firmware, only stable/.test(preview.error ?? ""), preview.error ?? "");
  }
  const refused = await api("/v1/studio/command", { op: "flash", port: "/dev/ttyNOTHERE", channel: "stable" });
  check("it refuses to flash a port that is not there", refused.ok === false, refused.error ?? "");
  await page.screenshot({ path: path.join(out, "engine-flash.png") });

  // The engine goes away.
  engine.kill("SIGTERM");
  await page.waitForSelector(".veil, .stage", { timeout: 30000 });
  const gone = await page.$eval(".veil .pill, .stage h1", (e) => e.textContent.trim());
  check("the app says so when the engine goes away", /engine|answers/i.test(gone), gone);

  check("no errors on the page", errors.length === 0, errors.join(" | "));
} catch (error) {
  failures += 1;
  console.error(`FAIL  ${error.message}`);
} finally {
  // A close that waits for a connection that never ends must not hang the
  // script: Node exits with 13 on a top-level await that never settles.
  await Promise.race([browser?.close().catch(() => {}), sleep(5000)]);
  await Promise.race([server?.close().catch(() => {}), sleep(2000)]);
  if (!engineExited) engine.kill("SIGTERM");
  await sleep(300);
  // On Windows the engine's widgets end with it a moment later; until then
  // their folder is busy. Retry for a few seconds, and never fail the run
  // over a leftover temporary folder.
  try { fs.rmSync(dir, { recursive: true, force: true, maxRetries: 20, retryDelay: 250 }); }
  catch (error) { console.warn(`note  left ${dir}: ${error.code ?? error.message}`); }
}
console.log(failures === 0 ? "\nall checks passed" : `\n${failures} check(s) failed`);
process.exit(failures === 0 ? 0 : 1);
