// The picture each live case shows before its 3D model has loaded: the model itself, at rest, on nothing.
//
//   node docs/site/tools/stage_stills.mjs http://127.0.0.1:8000/ OUT_DIR [28]
//
// Serve docs/ first (any static server). Needs `npm install puppeteer-core` and a Chromium
// (CHROMIUM=/path/to/chromium; software rendering is enough). Writes OUT_DIR/<case>.png
// (with 28: the 2.8" models, OUT_DIR/<case>-2.8in.png),
// 1200x900 with a clear background; README.md has the line that turns them into the WebP files.
import puppeteer from "puppeteer-core";
import fs from "node:fs";

const [url, outdir, size = "24"] = process.argv.slice(2);
const suffix = size === "28" ? "-2.8in" : "";
if (!url || !outdir) { console.error("usage: stage_stills.mjs URL OUT_DIR"); process.exit(2); }
fs.mkdirSync(outdir, { recursive: true });
const browser = await puppeteer.launch({
  executablePath: process.env.CHROMIUM || "/usr/bin/chromium", headless: true,
  args: ["--no-sandbox", "--use-angle=swiftshader", "--enable-unsafe-swiftshader", "--ignore-gpu-blocklist", "--hide-scrollbars", "--force-color-profile=srgb"],
});
const page = await browser.newPage();
await page.setViewport({ width: 1440, height: 900, deviceScaleFactor: 2 });
page.on("pageerror", (e) => console.error("page error: " + e.message));
await page.goto(url, { waitUntil: "networkidle0", timeout: 90000 });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
await page.evaluate((size) => {
  for (const st of document.querySelectorAll(".station")) window.glance.setSize(st, size);
  window.glance.stages.forEach((s) => window.glance.bring(s));
}, size);
await page.waitForFunction((size) => window.glance.live.size === window.glance.stages.length && [...window.glance.live.values()].every((a) => a.size === size), { timeout: 180000 }, size);
const names = await page.evaluate(() => window.glance.stages.map((s) => s.dataset.case));
// Only the model: no room, no frame, no page behind it.
await page.addStyleTag({ content: `html,body{background:transparent!important}body>*{visibility:hidden!important}
 #still-host{visibility:visible!important;position:fixed;left:0;top:0;width:600px;height:450px;z-index:99999}
 #still-host .stage-view{background:transparent!important;border-radius:0}
 #still-host .stage-view::before,#still-host .stage-view::after,#still-host .room,#still-host .stage-still,#still-host .inset{display:none!important}
 #still-host canvas{visibility:visible!important;opacity:1!important}` });
for (const name of names) {
  await page.evaluate((name) => {
    document.getElementById("still-host")?.remove();
    const host = document.createElement("div"); host.id = "still-host"; host.className = "stage is-live";
    const stage = window.glance.stages.find((s) => s.dataset.case === name);
    host.append(stage.querySelector(".stage-view")); document.body.append(host);
    const api = window.glance.live.get(stage);
    api.player.setPlaying(false); api.player.pick(0); api.pose({ az: 0 });   // first page, resting view
  }, name);
  await sleep(2500);
  await page.screenshot({ path: `${outdir}/${name}${suffix}.png`, clip: { x: 0, y: 0, width: 600, height: 450 }, omitBackground: true });
  console.log(name);
}
await browser.close();
