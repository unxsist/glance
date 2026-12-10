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
  { name: "boards", page: "/?sample=boards#/boards", wait: ".bpic canvas" },
  { name: "first-run", page: "/?sample=empty#/boards", wait: ".pill" },
  { name: "agents", page: "/?sample=boards#/agents", wait: "[data-request]" },
  { name: "deck", page: "/?sample=deck#/deck?page=2&key=3", wait: ".keys .key" },
  { name: "agents-hook", page: "/?sample=boards#/agents", wait: "[data-request]", act: ['[data-hook="codex"] [data-action="install-hook"]'], settle: 700 },
  { name: "agents-pair", page: "/?sample=boards#/agents", wait: "[data-request]", script: "away", scriptFirst: true, act: ['[data-action="pair"]'], settle: 700 },
  { name: "boards-shelf", page: "/?sample=boards#/boards", wait: ".bpic canvas", act: ['.btile[data-board="240ac4d35e02"]'], settle: 700 },
  { name: "boards-add", page: "/?sample=boards#/boards", wait: ".bpic canvas", act: ['[data-action="add"]'], settle: 900 },
  { name: "boards-wifi", page: "/?sample=boards#/boards", wait: ".bpic canvas", act: ['[data-action="wifi-setup"]'], settle: 700 },
  { name: "boards-wall", page: "/?sample=wall#/boards", wait: ".bpic canvas" },
  { name: "boards-drop", page: "/?sample=boards#/boards", wait: ".bpic canvas", script: "drag" },
  { name: "boards-picture", page: "/?sample=boards#/boards", wait: ".bpic canvas", script: "drop", settle: 1200 },
  { name: "pages", page: "/?sample=boards#/pages", wait: '[data-panel="describe"]' },
  { name: "pages-working", page: "/?sample=boards#/pages", wait: '[data-panel="describe"]', script: "make", settle: 3500 },
  { name: "pages-ready", page: "/?sample=make#/pages", wait: '[data-panel="ready"]', act: ['[data-action="source"]'], settle: 900 },
  { name: "pages-widgets", page: "/?sample=boards#/pages", wait: '[data-panel="describe"]', act: ['[data-tab="widgets"]'], settle: 700 },
  { name: "pages-default", page: "/?sample=boards#/pages", wait: '[data-panel="describe"]', act: ['[data-tab="default"]'] },
  { name: "pages-refused", page: "/?sample=refuse#/pages", wait: ".refusal" },
  { name: "pages-refused-widgets", page: "/?sample=refuse#/pages", wait: ".refusal", act: ['[data-tab="widgets"]'], settle: 700 },
  { name: "wall", page: "/?sample=wall#/wall", wait: ".wallpic canvas" },
  { name: "wall-test-card", page: "/?sample=wall#/wall", wait: ".wallpic canvas", act: ['[data-action="test-card"]'], settle: 900 },
  { name: "wall-arrange", page: "/?sample=wall#/wall", wait: ".wallpic canvas", act: ['[data-action="arrange"]', '.wsc[data-board="240ac4d35e01"]'], settle: 900 },
  { name: "wall-make", page: "/?sample=boards#/wall", wait: ".wchoose canvas" },
  { name: "flash", page: "/?sample=flash#/flash", wait: '[data-action="flash"]' },
  { name: "flash-running", page: "/?sample=flash#/flash", wait: '[data-action="flash"]', act: ['[data-port="/dev/ttyUSB1"]', '[data-model="2432s028"]', '[data-action="flash"]', '[data-action="flash-confirm"]'], settle: 1900 },
  { name: "flash-which", page: "/?sample=flash#/flash", wait: '[data-action="flash"]', act: ['[data-port="/dev/ttyUSB1"]'] },
  { name: "settings", page: "/?sample=boards#/settings", wait: ".theme" },
  { name: "settings-access", page: "/?sample=boards#/settings", wait: ".theme", act: ['[data-tab="access"]'], settle: 900 },
  { name: "settings-mirror", page: "/?sample=boards#/settings", wait: ".theme", script: "screen", scriptFirst: true, act: ['[data-tab="mirror"]', '[data-action="share"]', '[data-board="240ac4d35e01"] [data-action="show-mirror"]'], settle: 2500 },
  { name: "settings-doctor", page: "/?sample=boards#/settings", wait: ".theme", act: ['[data-tab="doctor"]'], settle: 900 },
  { name: "tray", page: "/tray.html?sample=boards", wait: ".trow canvas", window: false, width: 360, height: 480 },
  { name: "tray-making", page: "/tray.html?sample=make", wait: ".trow canvas", window: false, width: 360, height: 600 },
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

/** What some views need done in the page before the still: a file dragged over a board, dropped, a page asked for. */
const scripts = {
  // The system's screen picker, standing in: a desktop with an editor on it.
  screen: async () => {
    const c = document.createElement("canvas");
    c.width = 1280;
    c.height = 800;
    const g = c.getContext("2d");
    const paint = () => {
      g.fillStyle = "#20283a";
      g.fillRect(0, 0, 1280, 800);
      g.fillStyle = "#11161f";
      g.fillRect(90, 70, 1100, 660);
      g.fillStyle = "#2b3446";
      g.fillRect(90, 70, 1100, 36);
      const colours = ["#7fd1ff", "#f6c177", "#c4a7e7", "#9ccfd8", "#ebbcba", "#e0def4"];
      for (let i = 0; i < 26; i++) {
        g.fillStyle = colours[i % colours.length];
        g.fillRect(130 + (i % 4) * 28, 130 + i * 22, 160 + ((i * 97) % 520), 10);
      }
    };
    paint();
    const stream = c.captureStream(10);
    setInterval(paint, 100);
    const track = stream.getVideoTracks()[0];
    track.getSettings = () => ({ displaySurface: "monitor" });
    navigator.mediaDevices.getDisplayMedia = async () => stream;
  },
  away: async () => {
    const sample = window.__glanceSample;
    sample.hosts.push({ id: "studio", name: "Studio", connection: "Unreachable", live: false, detail: "No answer at 192.168.0.20:49374", url: "http://192.168.0.20:49374" });
    sample.changed([]);
  },
  drag: async () => {
    const zone = document.querySelector(".bpic .dropzone");
    const data = new DataTransfer();
    data.items.add(new File([new Uint8Array(8)], "desk.png", { type: "image/png" }));
    const box = zone.getBoundingClientRect();
    zone.dispatchEvent(new DragEvent("dragenter", { bubbles: true, cancelable: true, dataTransfer: data, clientX: box.left + box.width * 0.3, clientY: box.top + box.height / 2 }));
  },
  drop: async () => {
    const zone = document.querySelector(".bpic .dropzone");
    const c = document.createElement("canvas");
    c.width = 640;
    c.height = 480;
    const g = c.getContext("2d");
    const sky = g.createLinearGradient(0, 0, 0, 480);
    sky.addColorStop(0, "#1b2a4a");
    sky.addColorStop(0.6, "#e0785a");
    sky.addColorStop(1, "#f6c27a");
    g.fillStyle = sky;
    g.fillRect(0, 0, 640, 480);
    g.fillStyle = "#ffe9b0";
    g.beginPath();
    g.arc(420, 300, 70, 0, Math.PI * 2);
    g.fill();
    g.fillStyle = "#14202c";
    g.beginPath();
    g.moveTo(0, 480);
    g.lineTo(0, 340);
    g.lineTo(160, 250);
    g.lineTo(300, 330);
    g.lineTo(470, 230);
    g.lineTo(640, 320);
    g.lineTo(640, 480);
    g.fill();
    const blob = await new Promise((r) => c.toBlob(r, "image/png"));
    const data = new DataTransfer();
    data.items.add(new File([blob], "evening.png", { type: "image/png" }));
    const box = zone.getBoundingClientRect();
    const at = { bubbles: true, cancelable: true, dataTransfer: data, clientX: box.left + box.width * 0.3, clientY: box.top + box.height / 2 };
    zone.dispatchEvent(new DragEvent("dragenter", at));
    zone.dispatchEvent(new DragEvent("drop", at));
  },
  make: async () => {
    const area = document.querySelector('[data-field="prompt"]');
    area.value = "my open pull requests and whether their checks pass";
    area.dispatchEvent(new Event("input", { bubbles: true }));
    await new Promise((r) => setTimeout(r, 50));
    document.querySelector('[data-action="make"]').click();
  },
};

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
      if (view.script && view.scriptFirst) await page.evaluate(scripts[view.script]);
      for (const target of view.act ?? []) {
        await page.waitForSelector(target, { timeout: 5000 });
        await page.click(target);
      }
      if (view.script && !view.scriptFirst) await page.evaluate(scripts[view.script]);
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
