// The pages that play on the site's boards. Every picture is a frame of the real
// renderer (tools/build_screens.py); this file only decides which frame shows when.
//
// A page is a strip: its different frames one under the other, 320 wide, with a
// list of [frame, milliseconds] that says how they play. A ScreenPlayer draws one
// page at a time on a canvas and slides to the next the way a board does.

const BASE = new URL("../screens/", import.meta.url);
export const W = 320, H = 240;
// Stillness: asked for by the system setting, or by the pause button of the page.
const asked = window.matchMedia("(prefers-reduced-motion: reduce)");
export const calm = { user: false, get matches() { return asked.matches || this.user; } };

let manifest;
export function pages() {
  manifest ||= fetch(new URL("pages.json", BASE)).then((r) => {
    if (!r.ok) throw new Error("pages.json: " + r.status);
    return r.json();
  });
  return manifest;
}

const strips = new Map();
function strip(id) {
  if (!strips.has(id)) {
    strips.set(id, new Promise((resolve, reject) => {
      const im = new Image();
      im.decoding = "async";
      im.onload = () => resolve(im);
      im.onerror = () => reject(new Error("screen " + id));
      im.src = new URL(id + ".webp", BASE).href;
    }));
  }
  return strips.get(id);
}

export class ScreenPlayer {
  /** canvas: where to draw (any size with the 4:3 shape). ids: the pages, in order. */
  constructor(canvas, ids, { dwell = 7000, auto = true } = {}) {
    this.canvas = canvas;
    this.ctx = canvas.getContext("2d", { alpha: false });
    this.ids = ids;
    this.dwell = dwell;
    this.auto = auto;                       // flick on by itself until somebody chooses
    this.playing = true;                    // frames advance (unless the page is asked to be still)
    this.index = -1;
    this.slot = [null, null];               // [showing, arriving] = { id, im, meta, t }
    this.slide = null;                      // { from, dir, start }
    this.last = 0;
    this.shownFor = 0;
    this.dirty = true;
    this.onpage = null;
    this.ready = pages().then((m) => { this.meta = m.pages; return this.show(0, 0, true); });
  }

  async show(i, dir = 1, instant = false) {
    const n = this.ids.length;
    i = ((i % n) + n) % n;
    const id = this.ids[i];
    this.want = i;
    let im;
    try { im = await strip(id); } catch { return; }
    if (this.want !== i) return;                              // somebody chose again while it loaded
    const next = { id, im, meta: this.meta[id], t: 0 };
    if (instant || calm.matches || !this.slot[0]) {
      this.slot[0] = next;
      this.slide = null;
    } else {
      this.slide = { to: next, dir: dir || 1, start: performance.now() };
    }
    this.index = i;
    this.shownFor = 0;
    this.dirty = true;
    if (this.onpage) this.onpage(i, id);
    strip(this.ids[(i + 1) % n]).catch(() => {});             // have the next one ready
  }

  next(byUser) { if (byUser) this.auto = false; return this.show(this.index + 1, 1); }
  prev(byUser) { if (byUser) this.auto = false; return this.show(this.index - 1, -1); }
  pick(i) { this.auto = false; return i === this.index ? null : this.show(i, i > this.index ? 1 : -1); }
  setPlaying(on) { this.playing = on; if (!on) this.auto = false; this.dirty = true; }

  frame(slot) {
    const seq = slot.meta.seq;
    if (!seq) return 0;
    let total = 0;
    for (const s of seq) total += s[1];
    let t = slot.t % total;
    for (const s of seq) { if (t < s[1]) return s[0]; t -= s[1]; }
    return seq[seq.length - 1][0];
  }

  /** Advance to `now` (ms) and draw if anything changed. Returns true when it drew. */
  tick(now) {
    const dt = this.last ? Math.min(now - this.last, 250) : 0;
    this.last = now;
    const cur = this.slot[0];
    if (!cur) return false;
    let draw = this.dirty;
    if (this.playing && !calm.matches) {
      const before = this.frame(cur);
      cur.t += dt;
      if (this.frame(cur) !== before) draw = true;
      this.shownFor += dt;
      if (this.auto && !this.slide && this.shownFor > this.dwell && this.ids.length > 1) this.next(false);
    }
    const { ctx, canvas } = this, cw = canvas.width, ch = canvas.height;
    if (this.slide) {
      const p = Math.min((now - this.slide.start) / 300, 1);
      const e = 1 - Math.pow(1 - p, 3);
      const off = Math.round(e * cw) * this.slide.dir;
      ctx.imageSmoothingEnabled = false;
      ctx.drawImage(cur.im, 0, this.frame(cur) * H, W, H, -off, 0, cw, ch);
      ctx.drawImage(this.slide.to.im, 0, this.frame(this.slide.to) * H, W, H, this.slide.dir * cw - off, 0, cw, ch);
      if (p >= 1) { this.slot[0] = this.slide.to; this.slide = null; }
      this.dirty = false;
      return true;
    }
    if (!draw) return false;
    ctx.imageSmoothingEnabled = false;
    ctx.drawImage(cur.im, 0, this.frame(cur) * H, W, H, 0, 0, cw, ch);
    this.dirty = false;
    return true;
  }

  /** The mean colour of what shows, 0..1 per channel: the light the screen throws. */
  glow() {
    const cur = this.slide ? this.slide.to : this.slot[0];
    if (!cur) return [0.1, 0.3, 0.4];
    if (!this.tiny) {
      const c = document.createElement("canvas");
      c.width = 16; c.height = 12;
      this.tiny = c.getContext("2d", { willReadFrequently: true });
    }
    this.tiny.drawImage(cur.im, 0, this.frame(cur) * H, W, H, 0, 0, 16, 12);
    const d = this.tiny.getImageData(0, 0, 16, 12).data;
    let r = 0, g = 0, b = 0;
    for (let i = 0; i < d.length; i += 4) { r += d[i]; g += d[i + 1]; b += d[i + 2]; }
    const n = d.length / 4 * 255;
    return [r / n, g / n, b / n];
  }
}

// One clock for every flat board on the page; a board only ticks while it is in view.
const live = new Set();
let running = false;
function loop(now) {
  if (!live.size || document.hidden) { running = false; return; }
  for (const p of live) p.tick(now);
  requestAnimationFrame(loop);
}
function start() { if (!running && live.size && !document.hidden) { running = true; requestAnimationFrame(loop); } }
document.addEventListener("visibilitychange", start);

export function watch(player, el) {
  const io = new IntersectionObserver((entries) => {
    for (const e of entries) {
      if (e.isIntersecting) { player.last = 0; live.add(player); start(); } else live.delete(player);
    }
  }, { rootMargin: "80px" });
  io.observe(el);
  return () => { io.disconnect(); live.delete(player); };
}
