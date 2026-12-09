// The pixel check: each view the mock-ups draw, rendered with the sample
// engine (which holds exactly the mock-up's data) at the mock-up's size, and
// compared with the mock-up's frame in tests/frames.
//
//   npm run build && npm run test:pixels             # all views; fails over budget
//   node scripts/pixels.mjs --out dir --only b-3-agents --scale 2
//
// Per view it writes the result, the reference, a diff picture and numbers
// (pixels.json):
//   mean   the average difference per colour channel, in percent of full scale
//   off    the share of pixels that differ visibly (more than 16 of 255 in a channel)
//   rest   the same share, leaving out the board screens (a live canvas here,
//          a scaled <img> in the mock-up, so their pixels never match exactly)
// The budgets below are what is left after the exact pass, with room for
// another Chromium's font rendering. Motion is switched off for the check:
// the resting state is what the mock-ups show.

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import puppeteer from "puppeteer-core";
import { findBrowser, serveDist } from "./serve.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));
const frames = path.join(here, "..", "tests", "frames");

/** The popover inside the mock-up's 560x560 desktop strip. */
const POP = { x: 140, y: 38, width: 360 };
/** The desktop shows through the popover's round corners; that part is the system's. */
const corners = (h) => [
  { x: 0, y: 0, width: 6, height: 6 },
  { x: 354, y: 0, width: 6, height: 6 },
  { x: 0, y: h - 6, width: 6, height: 6 },
  { x: 354, y: h - 6, width: 6, height: 6 },
];

export const views = [
  { name: "b-1-boards", page: "/?sample=boards#/boards", width: 1280, height: 800, wait: ".card canvas", budget: { mean: 0.6, rest: 0.6 } },
  { name: "b-2-first-run", page: "/?sample=empty#/boards", width: 1280, height: 800, wait: ".pill", budget: { mean: 0.6, rest: 0.6 } },
  { name: "b-3-agents", page: "/?sample=boards#/agents", width: 1280, height: 800, wait: "[data-request]", budget: { mean: 0.6, rest: 0.6 } },
  { name: "b-4-deck", page: "/?sample=deck#/deck?page=2&key=3", width: 1280, height: 800, wait: ".keys .key", budget: { mean: 0.6, rest: 0.6 } },
  { name: "b-5-tray", page: "/tray.html?sample=boards", width: 360, height: 480, wait: ".trow canvas", crop: { ...POP, height: 480 }, mask: corners(480), budget: { mean: 0.8, rest: 0.8 } },
  { name: "b-5-tray-quiet", page: "/tray.html?sample=quiet", width: 360, height: 314, wait: ".trow canvas", crop: { ...POP, height: 314 }, mask: corners(314), budget: { mean: 0.8, rest: 0.8 } },
];

/** Runs in the page: compares two PNGs (base64), returns numbers and a diff picture. */
async function compare(a, b, crop, mask, screens) {
  const load = async (b64) => {
    const bytes = Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
    return createImageBitmap(new Blob([bytes], { type: "image/png" }), { colorSpaceConversion: "none", premultiplyAlpha: "none" });
  };
  const [got, ref] = await Promise.all([load(a), load(b)]);
  const w = got.width;
  const h = got.height;
  const scale = crop ? w / crop.width : w / ref.width;
  const pixels = (bitmap, sx, sy) => {
    const canvas = new OffscreenCanvas(w, h);
    const context = canvas.getContext("2d", { willReadFrequently: true, colorSpace: "srgb" });
    context.imageSmoothingEnabled = false;
    context.drawImage(bitmap, sx, sy, w / (bitmap === ref ? scale : 1), h / (bitmap === ref ? scale : 1), 0, 0, w, h);
    return context.getImageData(0, 0, w, h);
  };
  const A = pixels(got, 0, 0).data;
  const refData = pixels(ref, crop ? crop.x : 0, crop ? crop.y : 0);
  const B = refData.data;
  const inAny = (rects, x, y) => rects.some((r) => x >= r.x * scale && x < (r.x + r.width) * scale && y >= r.y * scale && y < (r.y + r.height) * scale);
  const out = new ImageData(w, h);
  let sum = 0;
  let counted = 0;
  let off = 0;
  let restCounted = 0;
  let restOff = 0;
  let max = 0;
  // Where it differs, on a coarse grid, so the places can be named.
  const CELL = 16;
  const gw = Math.ceil(w / CELL);
  const gh = Math.ceil(h / CELL);
  const grid = new Uint32Array(gw * gh);
  for (let y = 0; y < h; y += 1) {
    for (let x = 0; x < w; x += 1) {
      const i = (y * w + x) * 4;
      const masked = mask.length > 0 && inAny(mask, x, y);
      const dr = Math.abs(A[i] - B[i]);
      const dg = Math.abs(A[i + 1] - B[i + 1]);
      const db = Math.abs(A[i + 2] - B[i + 2]);
      const d = masked ? 0 : Math.max(dr, dg, db);
      // The result, dimmed to grey, with what differs burnt in: amber for a little, red for a lot.
      const grey = (A[i] * 0.3 + A[i + 1] * 0.59 + A[i + 2] * 0.11) * 0.45 + 10;
      if (d > 3) {
        const t = Math.min(1, d / 96);
        out.data[i] = 255;
        out.data[i + 1] = Math.round(200 * (1 - t));
        out.data[i + 2] = Math.round(40 * (1 - t));
      } else {
        out.data[i] = out.data[i + 1] = out.data[i + 2] = grey;
      }
      out.data[i + 3] = 255;
      if (masked) continue;
      counted += 1;
      sum += dr + dg + db;
      if (d > max) max = d;
      if (d > 16) off += 1;
      if (d > 16) grid[Math.floor(y / CELL) * gw + Math.floor(x / CELL)] += 1;
      if (!inAny(screens, x, y)) {
        restCounted += 1;
        if (d > 16) restOff += 1;
      }
    }
  }
  // Neighbouring cells that differ become one place.
  const places = [];
  const seen = new Uint8Array(gw * gh);
  for (let start = 0; start < grid.length; start += 1) {
    if (grid[start] === 0 || seen[start]) continue;
    const place = { x0: gw, y0: gh, x1: 0, y1: 0, pixels: 0 };
    const todo = [start];
    seen[start] = 1;
    while (todo.length > 0) {
      const cell = todo.pop();
      const cx = cell % gw;
      const cy = Math.floor(cell / gw);
      place.pixels += grid[cell];
      place.x0 = Math.min(place.x0, cx);
      place.y0 = Math.min(place.y0, cy);
      place.x1 = Math.max(place.x1, cx);
      place.y1 = Math.max(place.y1, cy);
      for (const [dx, dy] of [[1, 0], [-1, 0], [0, 1], [0, -1]]) {
        const nx = cx + dx;
        const ny = cy + dy;
        if (nx < 0 || ny < 0 || nx >= gw || ny >= gh) continue;
        const next = ny * gw + nx;
        if (grid[next] > 0 && !seen[next]) {
          seen[next] = 1;
          todo.push(next);
        }
      }
    }
    places.push({ x: (place.x0 * CELL) / scale, y: (place.y0 * CELL) / scale, width: ((place.x1 - place.x0 + 1) * CELL) / scale, height: ((place.y1 - place.y0 + 1) * CELL) / scale, pixels: place.pixels });
  }
  places.sort((p, q) => q.pixels - p.pixels);
  const canvas = new OffscreenCanvas(w, h);
  canvas.getContext("2d").putImageData(out, 0, 0);
  const refCanvas = new OffscreenCanvas(w, h);
  refCanvas.getContext("2d").putImageData(refData, 0, 0);
  const b64 = async (c) => {
    const buffer = new Uint8Array(await (await c.convertToBlob({ type: "image/png" })).arrayBuffer());
    let text = "";
    for (let i = 0; i < buffer.length; i += 0x8000) text += String.fromCharCode(...buffer.subarray(i, i + 0x8000));
    return btoa(text);
  };
  return {
    mean: (sum / (counted * 3) / 255) * 100,
    off: (off / counted) * 100,
    rest: (restOff / Math.max(1, restCounted)) * 100,
    max,
    places,
    diff: await b64(canvas),
    ref: await b64(refCanvas),
  };
}

/** Renders one view and returns its screenshot and where its board screens are. */
export async function render(browser, url, view, scale = 1) {
  const page = await browser.newPage();
  try {
    await page.setViewport({ width: view.width, height: view.height, deviceScaleFactor: scale });
    await page.emulateMediaFeatures([{ name: "prefers-reduced-motion", value: "reduce" }]);
    page.on("pageerror", (error) => console.error(`${view.name}: ${error.message}`));
    await page.goto(url + view.page, { waitUntil: "networkidle0" });
    await page.waitForSelector(view.wait, { timeout: 10000 });
    await page.evaluate(() => document.fonts.ready);
    // Every live canvas has its picture.
    await page.waitForFunction(() => [...document.querySelectorAll("canvas[data-board]")].every((c) => c.width > 0), { timeout: 10000 });
    await new Promise((r) => setTimeout(r, 300));
    const screens = await page.evaluate(() =>
      [...document.querySelectorAll(".board .sc, .scr")].map((e) => {
        const r = e.getBoundingClientRect();
        return { x: Math.floor(r.left), y: Math.floor(r.top), width: Math.ceil(r.width) + 1, height: Math.ceil(r.height) + 1 };
      }),
    );
    const shot = await page.screenshot({ type: "png" });
    return { shot: Buffer.from(shot), screens };
  } finally {
    await page.close();
  }
}

async function main() {
  const args = process.argv.slice(2);
  const arg = (name) => {
    const i = args.indexOf(name);
    return i >= 0 ? args[i + 1] : undefined;
  };
  const out = path.resolve(arg("--out") ?? "test-out/pixels");
  const only = arg("--only");
  const scale = Number(arg("--scale") ?? 1);
  fs.mkdirSync(out, { recursive: true });

  const server = await serveDist();
  const browser = await puppeteer.launch({
    executablePath: findBrowser(),
    headless: true,
    args: ["--no-sandbox", "--disable-gpu", "--hide-scrollbars", "--force-device-scale-factor=1"],
  });
  const results = {};
  let failed = 0;
  try {
    const bench = await browser.newPage();
    await bench.goto(`${server.url}/`, { waitUntil: "domcontentloaded" });
    for (const view of views) {
      if (only && view.name !== only) continue;
      const { shot, screens } = await render(browser, server.url, view, scale);
      const reference = fs.readFileSync(path.join(frames, `${view.name}.png`));
      const result = await bench.evaluate(compare, shot.toString("base64"), reference.toString("base64"), view.crop ?? null, view.mask ?? [], screens);
      fs.writeFileSync(path.join(out, `${view.name}.png`), shot);
      fs.writeFileSync(path.join(out, `${view.name}.ref.png`), Buffer.from(result.ref, "base64"));
      fs.writeFileSync(path.join(out, `${view.name}.diff.png`), Buffer.from(result.diff, "base64"));
      const numbers = { mean: +result.mean.toFixed(3), off: +result.off.toFixed(3), rest: +result.rest.toFixed(3), max: result.max };
      const over = scale === 1 && (numbers.mean > view.budget.mean || numbers.rest > view.budget.rest);
      if (over) failed += 1;
      results[view.name] = { ...numbers, budget: view.budget, ok: !over, places: result.places.slice(0, 12) };
      console.log(
        `${over ? "FAIL" : "ok  "}  ${view.name.padEnd(15)} mean ${numbers.mean.toFixed(3)}%  off ${numbers.off.toFixed(3)}%  without screens ${numbers.rest.toFixed(3)}%  max ${numbers.max}` +
          (over ? `   (budget: mean ${view.budget.mean}%, without screens ${view.budget.rest}%)` : ""),
      );
      if (args.includes("--where")) for (const p of result.places.slice(0, 14)) console.log(`        ${String(p.pixels).padStart(6)} px  at ${p.x},${p.y}  ${p.width}x${p.height}`);
    }
  } finally {
    await browser.close();
    await server.close();
  }
  fs.writeFileSync(path.join(out, "pixels.json"), `${JSON.stringify(results, null, 2)}\n`);
  if (failed > 0) {
    console.error(`${failed} view${failed === 1 ? "" : "s"} over budget; see the diff pictures in ${path.relative(process.cwd(), out)}`);
    process.exit(1);
  }
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) await main();
