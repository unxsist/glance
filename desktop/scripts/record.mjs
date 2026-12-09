// Records how the app moves: one short video per kind of motion in MOTION.md
// and a tour, from the sample engine in a headless browser.
//
//   npm run build && npm run record                  # frames, then videos, into test-out/record
//   node scripts/record.mjs --only request,tour      # some scenes
//   node scripts/record.mjs --frames-only            # only the pictures (test-out/record/frames)
//   node scripts/record.mjs --encode-only            # videos from pictures already there
//
// The two halves can run on two machines: the pictures are made where the
// fonts and the browser are the ones the pixel check knows, the encoding
// wherever there is a processor to spare (copy test-out/record/frames over).
//
// How it stays exact on a slow or busy machine: the page's clock is not the
// wall clock. The page's timers run on a clock of the script's (installed
// before the app loads); each frame the script moves that clock on by one
// sixtieth of a second, sets every running animation and transition to that
// same moment by hand, and only then takes the picture. A frame that takes a
// second to capture is still one sixtieth in the video. (Chromium's own
// virtual time cannot be used: it holds back the pointer and the keys.)
//
// The videos are WebM (VP9), encoded by the browser itself (WebCodecs), so
// nothing but Node and a Chromium is needed.

import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";
import puppeteer from "puppeteer-core";
import { scenes } from "./scenes.mjs";
import { findBrowser, serveDist } from "./serve.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));
const FPS = 60;
const FRAME = 1000 / FPS;

/** Runs in the page before anything else: timers on a clock the script turns (`__clock.advance`). Until `__clock.manual()` it follows the wall clock. */
function installClock() {
  const real = { setInterval: setInterval.bind(window), clearInterval: clearInterval.bind(window), now: performance.now.bind(performance) };
  let now = 0;
  let seq = 1;
  const timers = new Map();
  const add = (fn, ms, args, repeat) => {
    const id = seq++;
    const delay = Math.max(0, Number(ms) || 0);
    timers.set(id, { fn, at: now + delay, args, every: repeat ? Math.max(1, delay) : 0 });
    return id;
  };
  window.setTimeout = (fn, ms, ...args) => add(fn, ms, args, false);
  window.setInterval = (fn, ms, ...args) => add(fn, ms, args, true);
  window.clearTimeout = window.clearInterval = (id) => void timers.delete(id);
  const advance = (ms) => {
    const end = now + ms;
    for (;;) {
      let next = null;
      for (const [id, timer] of timers) if (timer.at <= end && (!next || timer.at < next[1].at)) next = [id, timer];
      if (!next) break;
      const [id, timer] = next;
      now = Math.max(now, timer.at);
      if (timer.every) timer.at += timer.every;
      else timers.delete(id);
      try {
        if (typeof timer.fn === "function") timer.fn(...timer.args);
      } catch (error) {
        console.error(error);
      }
    }
    now = end;
  };
  let last = real.now();
  const driver = real.setInterval(() => {
    const at = real.now();
    advance(at - last);
    last = at;
  }, 4);
  window.__clock = { advance, manual: () => real.clearInterval(driver) };
}

/** Runs in the page each frame: every animation to the moment `now`, and the drawn pointer to where the mouse is. */
function syncPage(now, frame, pointer) {
  const born = (window.__born ??= new WeakMap());
  for (const animation of document.getAnimations()) {
    if (!born.has(animation)) born.set(animation, now - frame);
    const at = now - born.get(animation);
    const end = animation.effect ? animation.effect.getComputedTiming().endTime : 0;
    try {
      if (at >= end) animation.finish();
      else {
        if (animation.playState !== "paused") animation.pause();
        animation.currentTime = at;
      }
    } catch {
      // An animation that went away between the list and here.
    }
  }
  let arrow = document.getElementById("rec-pointer");
  if (!arrow) {
    arrow = document.createElement("div");
    arrow.id = "rec-pointer";
    arrow.innerHTML =
      '<svg width="22" height="22" viewBox="0 0 22 22"><path d="M3 2 L3 17.5 L7.2 13.8 L10 20 L12.6 18.8 L9.9 12.8 L15.5 12.6 Z" fill="#f4f7fa" stroke="#05080c" stroke-width="1.3" stroke-linejoin="round"/></svg>';
    arrow.style.position = "fixed";
    arrow.style.left = "0";
    arrow.style.top = "0";
    arrow.style.zIndex = "2147483647";
    arrow.style.pointerEvents = "none";
    arrow.style.transformOrigin = "3px 2px";
    document.body.appendChild(arrow);
  }
  arrow.style.display = pointer.shown ? "block" : "none";
  arrow.style.transform = `translate(${pointer.x - 3}px,${pointer.y - 2}px) scale(${pointer.down ? 0.86 : 1})`;
}

const ease = (t) => (t < 0.5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2);

/** What a scene is written against: time that passes in frames, a pointer, a keyboard, and the sample engine's ear. */
class Stage {
  constructor(page, cdp, sink, speed) {
    this.page = page;
    this.cdp = cdp;
    this.sink = sink;
    this.speed = speed;
    this.now = 0;
    this.count = 0;
    this.pointer = { x: -30, y: -30, shown: false, down: false };
    this.sent = [];
  }

  /**
   * Mouse and keys are answered by the page only once its time moves on, so an
   * input is sent without waiting and collected after the next frame.
   */
  send(input) {
    this.sent.push(input.catch((error) => console.error(`input: ${error.message}`)));
  }

  /** Lets the page's timers run up to `ms` later, and whatever they started settle. */
  async advance(ms) {
    await this.page.evaluate((step) => window.__clock.advance(step), ms);
  }

  /** One frame of video. */
  async frame() {
    const step = FRAME * this.speed;
    await this.advance(step);
    this.now += step;
    await this.page.evaluate(syncPage, this.now, step, this.pointer);
    const shot = await this.cdp.send("Page.captureScreenshot", { format: "png", optimizeForSpeed: true });
    this.count += 1;
    await this.sink(this.count, Buffer.from(shot.data, "base64"));
    await Promise.all(this.sent.splice(0));
  }

  /** Lets this much time pass (in the video's own time). */
  async wait(ms) {
    for (let i = Math.max(1, Math.round(ms / FRAME)); i > 0; i -= 1) await this.frame();
  }

  /** The middle of what `target` names: a selector, or a point. */
  async point(target) {
    if (typeof target !== "string") return target;
    const box = await this.page.evaluate((selector) => {
      const element = document.querySelector(selector);
      if (!element) return null;
      const r = element.getBoundingClientRect();
      return { x: r.left + r.width / 2, y: r.top + r.height / 2 };
    }, target);
    if (!box) throw new Error(`nothing matches ${target}`);
    return box;
  }

  /** Moves the pointer there, as a hand does: off slowly, fast in the middle, settling. */
  async move(target, ms = 420) {
    const to = await this.point(target);
    const from = this.pointer.shown ? { x: this.pointer.x, y: this.pointer.y } : { x: to.x + 120, y: to.y + 160 };
    this.pointer.shown = true;
    const steps = Math.max(2, Math.round(ms / FRAME));
    for (let i = 1; i <= steps; i += 1) {
      const k = ease(i / steps);
      this.pointer.x = from.x + (to.x - from.x) * k;
      this.pointer.y = from.y + (to.y - from.y) * k;
      this.send(this.page.mouse.move(this.pointer.x, this.pointer.y));
      await this.frame();
    }
  }

  /** Goes there, rests a moment, presses and lets go. */
  async click(target, { rest = 180, held = 110, after = 0 } = {}) {
    await this.move(target);
    await this.wait(rest);
    await this.down();
    await this.wait(held);
    await this.up();
    if (after) await this.wait(after);
  }

  async down() {
    this.pointer.down = true;
    this.send(this.page.mouse.down());
    await this.frame();
  }

  async up() {
    this.pointer.down = false;
    this.send(this.page.mouse.up());
    await this.frame();
  }

  /** Drags from where the pointer is to `target` with the button down. */
  async drag(target, ms = 600) {
    await this.down();
    await this.wait(80);
    await this.move(target, ms);
    await this.wait(80);
    await this.up();
  }

  /** Types into whatever has the caret, a key at a time. */
  async type(text, per = 75) {
    for (const key of text) {
      this.send(this.page.keyboard.type(key));
      await this.wait(per);
    }
  }

  /** A key, or keys held together: "Tab", "Shift+Tab", "Control+A". */
  async key(name, after = 260) {
    const keys = name.split("+");
    const keyboard = this.page.keyboard;
    this.send(
      (async () => {
        for (const key of keys.slice(0, -1)) await keyboard.down(key);
        await keyboard.press(keys[keys.length - 1]);
        for (const key of keys.slice(0, -1).reverse()) await keyboard.up(key);
      })(),
    );
    await this.wait(after);
  }

  hide() {
    this.pointer.shown = false;
  }

  /** Runs in the page; `window.__glanceSample` is the sample engine. */
  run(fn, ...args) {
    return this.page.evaluate(fn, ...args);
  }
}

async function capture(browser, url, scene, dir) {
  fs.rmSync(dir, { recursive: true, force: true });
  fs.mkdirSync(dir, { recursive: true });
  const page = await browser.newPage();
  try {
    const width = scene.width ?? 1280;
    const height = scene.height ?? 800;
    await page.setViewport({ width, height, deviceScaleFactor: 1 });
    await page.evaluateOnNewDocument(installClock);
    page.on("pageerror", (error) => console.error(`${scene.name}: ${error.message}`));
    await page.goto(url + scene.page, { waitUntil: "networkidle0" });
    await page.waitForSelector(scene.ready, { timeout: 15000 });
    await page.evaluate(() => document.fonts.ready);
    await page.waitForFunction(() => [...document.querySelectorAll("canvas[data-board]")].every((c) => c.width > 0), { timeout: 15000 });
    // Whatever played while it loaded is over; the clock starts here.
    await new Promise((resolve) => setTimeout(resolve, 900));
    const cdp = await page.createCDPSession();
    await page.evaluate(() => window.__clock.manual());
    const stage = new Stage(page, cdp, (index, png) => fs.promises.writeFile(path.join(dir, `${String(index).padStart(5, "0")}.png`), png), scene.speed ?? 1);
    await scene.play(stage);
    fs.writeFileSync(path.join(dir, "scene.json"), JSON.stringify({ name: scene.name, title: scene.title, width, height, fps: FPS, frames: stage.count }));
    return stage.count;
  } finally {
    await page.close();
  }
}

/** Runs in the encoder page: starts a video. */
async function startVideo(width, height, fps) {
  const { Muxer, ArrayBufferTarget } = window.WebMMuxer;
  const muxer = new Muxer({ target: new ArrayBufferTarget(), video: { codec: "V_VP9", width, height, frameRate: fps }, type: "webm" });
  const encoder = new VideoEncoder({ output: (chunk, meta) => muxer.addVideoChunk(chunk, meta), error: (error) => (window.__failed = String(error)) });
  const config = { codec: "vp09.00.40.08", width, height, framerate: fps, bitrate: Math.round(width * height * 9), latencyMode: "quality" };
  const support = await VideoEncoder.isConfigSupported(config);
  if (!support.supported) throw new Error("this browser cannot encode VP9");
  encoder.configure(config);
  window.__video = { muxer, encoder, fps, index: 0 };
}

/** Runs in the encoder page: one more picture (base64 PNG). */
async function addPicture(b64) {
  const video = window.__video;
  const bytes = Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
  const bitmap = await createImageBitmap(new Blob([bytes], { type: "image/png" }));
  const frame = new VideoFrame(bitmap, { timestamp: Math.round((video.index * 1e6) / video.fps), duration: Math.round(1e6 / video.fps) });
  video.encoder.encode(frame, { keyFrame: video.index % (video.fps * 2) === 0 });
  frame.close();
  bitmap.close();
  video.index += 1;
  // Do not let pictures pile up in front of a slow encoder.
  while (video.encoder.encodeQueueSize > 8) await new Promise((resolve) => setTimeout(resolve, 5));
  if (window.__failed) throw new Error(window.__failed);
}

/** Runs in the encoder page: the finished file, in pieces of base64. */
async function finishVideo() {
  const video = window.__video;
  await video.encoder.flush();
  video.muxer.finalize();
  const bytes = new Uint8Array(video.muxer.target.buffer);
  const pieces = [];
  for (let at = 0; at < bytes.length; at += 3 * 1024 * 1024) {
    let text = "";
    const part = bytes.subarray(at, at + 3 * 1024 * 1024);
    for (let i = 0; i < part.length; i += 0x8000) text += String.fromCharCode(...part.subarray(i, i + 0x8000));
    pieces.push(btoa(text));
  }
  window.__video = null;
  return pieces;
}

async function encode(browser, url, dir, file) {
  const info = JSON.parse(fs.readFileSync(path.join(dir, "scene.json"), "utf8"));
  const page = await browser.newPage();
  try {
    // Any address of this server will do: WebCodecs wants a secure context, and 127.0.0.1 is one.
    await page.goto(`${url}/encoder`, { waitUntil: "domcontentloaded" });
    const require = createRequire(import.meta.url);
    await page.addScriptTag({ path: require.resolve("webm-muxer") });
    await page.evaluate(startVideo, info.width, info.height, info.fps);
    for (let index = 1; index <= info.frames; index += 1) {
      const png = await fs.promises.readFile(path.join(dir, `${String(index).padStart(5, "0")}.png`));
      await page.evaluate(addPicture, png.toString("base64"));
    }
    const pieces = await page.evaluate(finishVideo);
    fs.writeFileSync(file, Buffer.concat(pieces.map((piece) => Buffer.from(piece, "base64"))));
    return { seconds: info.frames / info.fps, bytes: fs.statSync(file).size, title: info.title };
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
  const out = path.resolve(arg("--out") ?? path.join(here, "..", "test-out", "record"));
  const only = arg("--only")?.split(",");
  const frames = path.join(out, "frames");
  const chosen = scenes.filter((scene) => !only || only.includes(scene.name));
  if (chosen.length === 0) throw new Error(`no such scene; there are: ${scenes.map((s) => s.name).join(", ")}`);
  fs.mkdirSync(frames, { recursive: true });

  const server = await serveDist();
  const browser = await puppeteer.launch({
    executablePath: findBrowser(),
    headless: true,
    dumpio: process.env.RECORD_DEBUG === "1",
    args: ["--no-sandbox", "--hide-scrollbars", "--force-device-scale-factor=1", ...(args.includes("--gpu") ? [] : ["--disable-gpu"])],
  });
  try {
    if (!args.includes("--encode-only")) {
      for (const scene of chosen) {
        const started = Date.now();
        let count;
        try {
          count = await capture(browser, server.url, scene, path.join(frames, scene.name));
        } catch (error) {
          // One broken scene does not cost the others.
          process.exitCode = 1;
          fs.rmSync(path.join(frames, scene.name), { recursive: true, force: true });
          console.error(`failed    ${scene.name.padEnd(12)} ${error.message}`);
          continue;
        }
        console.log(`pictures  ${scene.name.padEnd(12)} ${count} frames, ${(count / FPS).toFixed(1)} s of video in ${((Date.now() - started) / 1000).toFixed(0)} s`);
      }
    }
    if (!args.includes("--frames-only")) {
      const list = [];
      for (const scene of chosen) {
        const dir = path.join(frames, scene.name);
        if (!fs.existsSync(path.join(dir, "scene.json"))) continue;
        const started = Date.now();
        const made = await encode(browser, server.url, dir, path.join(out, `${scene.name}.webm`));
        list.push({ name: scene.name, file: `${scene.name}.webm`, ...made });
        console.log(`video     ${scene.name.padEnd(12)} ${made.seconds.toFixed(1)} s, ${(made.bytes / 1e6).toFixed(1)} MB in ${((Date.now() - started) / 1000).toFixed(0)} s`);
      }
      fs.writeFileSync(path.join(out, "videos.json"), `${JSON.stringify(list, null, 2)}\n`);
    }
  } finally {
    await browser.close();
    await server.close();
  }
}

await main();
