// Renders each view with the sample engine to a PNG, at the size of the
// mock-ups (1280x800, the tray popover 360x480), for looking at and for
// comparing against the mock-ups' frames.
//
//   npm run build && node scripts/shots.mjs [out-dir]

import fs from "node:fs";
import path from "node:path";
import puppeteer from "puppeteer-core";
import { findBrowser, serveDist } from "./serve.mjs";

const out = path.resolve(process.argv[2] ?? "test-out/shots");
fs.mkdirSync(out, { recursive: true });

const views = [
  { name: "1-boards", page: "/?sample=boards#/boards", width: 1280, height: 800, wait: "[data-board] canvas" },
  { name: "2-first-run", page: "/?sample=empty", width: 1280, height: 800, wait: ".pill" },
  { name: "3-agents", page: "/?sample=boards#/agents", width: 1280, height: 800, wait: "[data-request]" },
  { name: "5-tray", page: "/tray.html?sample=boards", width: 360, height: 480, wait: ".trow canvas" },
  { name: "connect", page: "/", width: 1280, height: 800, wait: ".stage" },
];

const server = await serveDist();
const browser = await puppeteer.launch({ executablePath: findBrowser(), headless: true, args: ["--no-sandbox", "--disable-gpu", "--hide-scrollbars", "--force-device-scale-factor=1"] });
try {
  for (const view of views) {
    const page = await browser.newPage();
    await page.setViewport({ width: view.width, height: view.height, deviceScaleFactor: 1 });
    page.on("pageerror", (error) => console.error(`${view.name}: ${error.message}`));
    await page.goto(server.url + view.page, { waitUntil: "networkidle0" });
    await page.waitForSelector(view.wait, { timeout: 10000 });
    await page.evaluate(() => document.fonts.ready);
    await new Promise((r) => setTimeout(r, 400));
    const file = path.join(out, `${view.name}.png`);
    await page.screenshot({ path: file });
    console.log(file);
    await page.close();
  }
} finally {
  await browser.close();
  await server.close();
}
