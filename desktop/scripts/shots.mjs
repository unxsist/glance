// Stills of every view with the sample engine, for looking at: at the
// mock-ups' size, at the smallest window, on a large one and at twice the
// density.
//
//   npm run build && node scripts/shots.mjs [--out dir] [--only name] [--size 1920x1200] [--scale 2]
//
// Without --size and --scale it renders the whole set below.

import fs from "node:fs";
import path from "node:path";
import puppeteer from "puppeteer-core";
import { findBrowser, serveDist } from "./serve.mjs";

const args = process.argv.slice(2);
const arg = (name) => {
  const i = args.indexOf(name);
  return i >= 0 ? args[i + 1] : undefined;
};
const out = path.resolve(arg("--out") ?? "test-out/shots");
fs.mkdirSync(out, { recursive: true });

/** The views; `window` false for the popover, which has its own size. */
export const views = [
  { name: "boards", page: "/?sample=boards#/boards", wait: ".card canvas" },
  { name: "first-run", page: "/?sample=empty#/boards", wait: ".pill" },
  { name: "agents", page: "/?sample=boards#/agents", wait: "[data-request]" },
  { name: "deck", page: "/?sample=deck#/deck?page=2&key=3", wait: ".keys .key" },
  { name: "pages", page: "/?sample=boards#/pages", wait: ".th" },
  { name: "wall", page: "/?sample=boards#/wall", wait: ".th" },
  { name: "flash", page: "/?sample=flash#/flash", wait: '[data-action="flash"]' },
  { name: "flash-running", page: "/?sample=flash#/flash", wait: '[data-action="flash"]', act: ['[data-port="/dev/ttyUSB1"]', '[data-model="2432s028"]', '[data-action="flash"]', '[data-action="flash-confirm"]'], settle: 1900 },
  { name: "flash-which", page: "/?sample=flash#/flash", wait: '[data-action="flash"]', act: ['[data-port="/dev/ttyUSB1"]'] },
  { name: "settings", page: "/?sample=boards#/settings", wait: ".theme" },
  { name: "tray", page: "/tray.html?sample=boards", wait: ".trow canvas", window: false, width: 360, height: 480 },
  { name: "tray-quiet", page: "/tray.html?sample=quiet", wait: ".trow canvas", window: false, width: 360, height: 314 },
  { name: "connect", page: "/", wait: ".stage" },
];

/** The window sizes worth a look: the mock-ups', the smallest, a large one, and the first again at 2x. */
const sizes = [
  { tag: "1280x800", width: 1280, height: 800, scale: 1 },
  { tag: "1040x640-min", width: 1040, height: 640, scale: 1 },
  { tag: "1920x1200", width: 1920, height: 1200, scale: 1 },
  { tag: "1280x800@2x", width: 1280, height: 800, scale: 2 },
];

const size = arg("--size");
const scale = Number(arg("--scale") ?? 1);
const only = arg("--only");
const chosen = size ? [{ tag: `${size}${scale === 1 ? "" : `@${scale}x`}`, width: Number(size.split("x")[0]), height: Number(size.split("x")[1]), scale }] : arg("--scale") ? [{ tag: `1280x800@${scale}x`, width: 1280, height: 800, scale }] : sizes;

const server = await serveDist();
const browser = await puppeteer.launch({ executablePath: findBrowser(), headless: true, args: ["--no-sandbox", "--disable-gpu", "--hide-scrollbars"] });
try {
  for (const s of chosen) {
    for (const view of views) {
      if (only && !only.split(",").includes(view.name)) continue;
      // The popover does not follow the window's size; one still per density is enough.
      if (view.window === false && s.width !== 1280) continue;
      const page = await browser.newPage();
      await page.setViewport({ width: view.width ?? s.width, height: view.height ?? s.height, deviceScaleFactor: s.scale });
      await page.emulateMediaFeatures([{ name: "prefers-reduced-motion", value: "reduce" }]);
      page.on("pageerror", (error) => console.error(`${view.name}: ${error.message}`));
      await page.goto(server.url + view.page, { waitUntil: "networkidle0" });
      await page.waitForSelector(view.wait, { timeout: 10000 });
      await page.evaluate(() => document.fonts.ready);
      for (const target of view.act ?? []) {
        await page.waitForSelector(target, { timeout: 5000 });
        await page.click(target);
      }
      await new Promise((r) => setTimeout(r, view.settle ?? 400));
      const file = path.join(out, `${view.name}-${s.tag}.png`);
      await page.screenshot({ path: file });
      console.log(file);
      await page.close();
    }
  }
} finally {
  await browser.close();
  await server.close();
}
