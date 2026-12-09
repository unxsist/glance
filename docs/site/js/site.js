// The page's own behaviour: things rise into view, cards catch the light of the
// pointer, the boards play their pages, and the three live cases load when you
// reach them. Without this file the page is complete and still.

import { ScreenPlayer, watch, calm } from "./screens.js";

const $ = (sel, root = document) => root.querySelector(sel);
const $$ = (sel, root = document) => [...root.querySelectorAll(sel)];

// ---- rise into view
const seen = new IntersectionObserver((entries) => {
  for (const e of entries) if (e.isIntersecting) { e.target.classList.add("in"); seen.unobserve(e.target); }
}, { rootMargin: "0px 0px -8% 0px", threshold: 0.05 });
$$(".rv").forEach((el) => seen.observe(el));
// A jump (a link to a section, a fast flick) can carry a block from below the window to above it
// without it ever crossing into view; reveal whatever is already above the bottom of the window.
let rvQueued = false;
addEventListener("scroll", () => {
  if (rvQueued) return;
  rvQueued = true;
  requestAnimationFrame(() => {
    rvQueued = false;
    for (const el of document.querySelectorAll(".rv:not(.in)")) if (el.getBoundingClientRect().top < innerHeight) { el.classList.add("in"); seen.unobserve(el); }
  });
}, { passive: true });

// ---- where you are, in the bar
const links = new Map($$('.top nav a[href^="#"]').map((a) => [a.getAttribute("href").slice(1), a]));
if (links.size) {
  const here = new IntersectionObserver((entries) => {
    for (const e of entries) {
      if (!e.isIntersecting) continue;
      for (const [id, a] of links) a.toggleAttribute("aria-current", false), id === e.target.id && a.setAttribute("aria-current", "true");
    }
  }, { rootMargin: "-40% 0px -55% 0px" });
  for (const id of links.keys()) { const s = document.getElementById(id); if (s) here.observe(s); }
  // back at the top, above the first section: nothing is current
  const hero = document.querySelector(".hero");
  if (hero) new IntersectionObserver((es) => { if (es[0].isIntersecting) for (const a of links.values()) a.removeAttribute("aria-current"); }, { rootMargin: "-40% 0px -55% 0px" }).observe(hero);
}

// ---- get the app: light the visitor's own system, and name it on the buttons
{
  const ua = navigator.userAgent;
  const plat = (navigator.userAgentData && navigator.userAgentData.platform) || navigator.platform || "";
  const touchMac = /Mac/i.test(plat) && navigator.maxTouchPoints > 1;          // an iPad asking for the desktop site
  const os = /Android|iPhone|iPad/i.test(ua) || touchMac ? null
    : /Win/i.test(plat) || /Windows/i.test(ua) ? "windows"
    : /Mac/i.test(plat) || /Macintosh/i.test(ua) ? "mac"
    : /Linux|X11|CrOS/i.test(plat + " " + ua) ? "linux" : null;
  const names = { mac: "macOS", windows: "Windows", linux: "Linux" };
  if (os) {
    const card = document.querySelector(`.os[data-os="${os}"]`);
    if (card) card.classList.add("mine");
    for (const l of $$("[data-get-label]")) l.textContent = `Get Glance for ${names[os]}`;
  }
  for (const b of $$("button[data-copy]")) {
    b.addEventListener("click", async () => {
      const text = b.dataset.copy;
      let ok = false;
      try { await navigator.clipboard.writeText(text); ok = true; } catch {
        const code = b.parentElement && b.parentElement.querySelector("code");
        if (code) { const r = document.createRange(); r.selectNodeContents(code); const sel = getSelection(); sel.removeAllRanges(); sel.addRange(r); }
      }
      b.textContent = ok ? "Copied" : "Selected: copy it";
      clearTimeout(b._t);
      b._t = setTimeout(() => { b.textContent = "Copy"; }, 1800);
    });
  }
}

// ---- the pointer is a lamp: each card is lit from where it is
let lampAt = null, lampQueued = false;
document.addEventListener("pointermove", (e) => {
  if (e.pointerType !== "mouse") return;
  lampAt = e;
  if (lampQueued) return;
  lampQueued = true;
  requestAnimationFrame(() => {
    lampQueued = false;
    const card = lampAt.target.closest && lampAt.target.closest(".card");
    if (!card) return;
    const b = card.getBoundingClientRect();
    card.style.setProperty("--mx", (lampAt.clientX - b.left).toFixed(0) + "px");
    card.style.setProperty("--my", (lampAt.clientY - b.top).toFixed(0) + "px");
  });
}, { passive: true });

// ---- flat boards: the real pages, playing while they are in view
// (their frames are fetched when a board comes near, not before: until then its still picture shows)
const boards = new IntersectionObserver((entries) => {
  for (const e of entries) {
    if (!e.isIntersecting) continue;
    const slot = e.target;
    boards.unobserve(slot);
    const canvas = document.createElement("canvas");
    canvas.width = 640; canvas.height = 480;
    canvas.setAttribute("aria-hidden", "true");
    const player = new ScreenPlayer(canvas, slot.dataset.screen.trim().split(/\s+/), { dwell: 9000 });
    player.ready.then(() => { player.tick(performance.now()); slot.appendChild(canvas); watch(player, slot); }).catch(() => {});
  }
}, { rootMargin: "400px 0px" });
$$("[data-screen]").forEach((slot) => boards.observe(slot));

// ---- films play while they are in view
const films = $$("video");
const filmWatch = new IntersectionObserver((entries) => {
  for (const e of entries) {
    const v = e.target;
    v.dataset.inview = e.isIntersecting ? "1" : "";
    if (e.isIntersecting && !calm.matches) { const p = v.play(); if (p && p.catch) p.catch(() => {}); } else v.pause();
  }
}, { threshold: 0.35 });
films.forEach((v) => { filmWatch.observe(v); v.addEventListener("playing", () => v.classList.add("on"), { once: true }); });

// ---- the three live cases, each for the 2.4" and the 2.8" board
const stages = $$(".stage");
const live = new Map();                            // stage -> the model in view
const built = new Map();                           // stage -> { "24": api, "28": api }
const SIZES = { "24": "", "28": "-2.8in" };
const sizeOf = (stage) => stage.dataset.size || "24";
function glOk() {
  try { const c = document.createElement("canvas"); return !!c.getContext("webgl2"); } catch { return false; }
}
function say(stage, html) { const t = $("[data-state]", stage); if (t) t.innerHTML = html; }
function chipsOf(stage) { return $$(".chips button", stage.closest(".station")); }
function mark(stage, index) { chipsOf(stage).forEach((b, i) => b.setAttribute("aria-pressed", String(i === index))); }

function still(stage, why) {
  // No 3D: the picture stays, and the pages play on a flat screen in its corner.
  stage.classList.add("no-gl");
  const gl = $("canvas.stage-gl", stage);
  if (gl) gl.hidden = true;                       // nothing to turn: keep it out of the tab order
  say(stage, `<i class="dot off"></i> Still picture · ${why}`);
  const inset = $(".inset", stage);
  const canvas = document.createElement("canvas");
  canvas.width = 640; canvas.height = 480;
  canvas.setAttribute("aria-hidden", "true");
  inset.appendChild(canvas);
  const player = new ScreenPlayer(canvas, stage.dataset.pages.trim().split(/\s+/));
  player.onpage = (i) => mark(stage, i);
  player.ready.then(() => watch(player, inset)).catch(() => {});
  chipsOf(stage).forEach((b, i) => b.addEventListener("click", () => player.pick(i)));
}

let queue = Promise.resolve(), room = null;
const LIVE_TAG = `<i class="dot beat"></i> Live 3D · drag to turn · tap the screen`;
function openPressed(stage, open) { $$('[data-view="open"]', stage).forEach((v) => v.setAttribute("aria-pressed", String(open))); }
// Each size is its own model on its own canvas; the 2.8" one loads the first time someone picks it.
function load(stage, size) {
  const have = built.get(stage) || {};
  built.set(stage, have);
  if (have[size]) return have[size];
  let canvas = $(`canvas.stage-gl[data-size="${size}"]`, stage);
  if (!canvas) {
    const first = $("canvas.stage-gl", stage);
    canvas = first.cloneNode(false);
    canvas.dataset.size = size;
    canvas.hidden = true;                          // shown when its model is ready
    first.after(canvas);
  }
  const ready = queue.then(() => (room ||= import("./showroom.js")))
    .then((r) => r.mount(stage, { canvas, file: stage.dataset.case + SIZES[size] }));
  queue = ready.catch(() => {});
  have[size] = ready;
  return ready;
}
function show(stage, size) {
  // The model in view stays until the other size is ready, then they swap.
  const cur = live.get(stage);
  if (cur && cur.size === size) return Promise.resolve();
  const index = cur?.player.index;
  say(stage, `<i class="dot beat"></i> Loading the ${size === "28" ? "2.8″" : "2.4″"} model…`);
  const ready = load(stage, size);
  const swap = () => { for (const c of $$("canvas.stage-gl", stage)) { c.hidden = c.dataset.size !== size; c.style.zIndex = ""; } };
  if (!cur) { swap(); stage.classList.remove("is-live"); }
  return ready.then(async (api) => {
    api.size = size;
    if (sizeOf(stage) !== size) return;            // picked the other size while this one loaded
    if (index != null && api.player.index !== index) api.player.pick(index);
    if (cur) {
      // show the new canvas under the old one, and take the old one away once the new one has drawn
      api.canvas.hidden = false;
      cur.canvas.style.zIndex = "1";
      await new Promise((done) => { api.canvas.addEventListener("gl:drawn", done, { once: true }); setTimeout(done, 4000); api.redraw(); });
      if (sizeOf(stage) !== size) { api.canvas.hidden = true; cur.canvas.style.zIndex = ""; return; }
    }
    swap();
    live.set(stage, api);
    mark(stage, api.player.index);
    openPressed(stage, api.open);
    api.redraw();
    askFront();
    say(stage, LIVE_TAG);
  }).catch((err) => {
    console.warn("3D", err);
    if (sizeOf(stage) === size) { swap(); still(stage, "the 3D model did not load"); }
  });
}
function bring(stage) {
  if (stage.dataset.asked) return;
  stage.dataset.asked = "1";
  if (!glOk()) { still(stage, "this browser cannot show 3D"); return; }
  // one set of hands for whichever model is in view
  stage.addEventListener("stage:page", (e) => { if (e.target === stage) mark(stage, e.detail.index); });
  chipsOf(stage).forEach((b, i) => b.addEventListener("click", () => { const api = live.get(stage); if (api) { api.player.pick(i); api.redraw(); } }));
  $$("[data-view]", stage).forEach((b) => b.addEventListener("click", () => { const api = live.get(stage); if (api) openPressed(stage, api.view(b.dataset.view)); }));
  show(stage, sizeOf(stage));
}

// ---- the board-size switch: model, still picture, sizes and print link change together
function setSize(station, size) {
  const stage = $(".stage", station);
  if (sizeOf(stage) === size) return;
  stage.dataset.size = size;
  $$(".size button", station).forEach((b) => b.setAttribute("aria-pressed", String(b.dataset.size === size)));
  $$("[data-only]", station).forEach((el) => { el.hidden = el.dataset.only !== size; });
  const pic = $(".stage-still", stage);
  if (pic) {
    pic.dataset["src" + "24"] ||= pic.getAttribute("src");
    pic.src = pic.dataset["src" + size] || pic.getAttribute("src");
    pic.alt = pic.dataset["alt" + size] || pic.alt;
  }
  const print = $("[data-print]", station);
  if (print) print.href = print.dataset.print + "#downloads-" + size;
  if (stage.classList.contains("no-gl") || !stage.dataset.asked) return;   // the picture is all there is (or the 3D has not been asked for yet)
  show(stage, size);
}
for (const station of $$(".station")) {
  const pic = $(".stage-still", station), gl = $("canvas.stage-gl", station);
  if (pic) pic.dataset.alt24 = pic.alt;
  if (gl) gl.dataset.size = "24";
  $$(".size button", station).forEach((b) => b.addEventListener("click", () => setSize(station, b.dataset.size)));
}
const saver = navigator.connection && navigator.connection.saveData;
const near = new IntersectionObserver((entries) => {
  for (const e of entries) if (e.isIntersecting) { near.unobserve(e.target); bring(e.target); }
}, { rootMargin: "300px 0px" });
// Only the case nearest the middle of the window sways by itself; the others hold still until touched.
let frontQueued = false;
function front() {
  frontQueued = false;
  let best = null, bestD = Infinity;
  for (const s of stages) {
    const b = s.getBoundingClientRect();
    if (b.bottom < 0 || b.top > innerHeight) continue;
    const d = Math.abs((b.top + b.bottom) / 2 - innerHeight / 2);
    if (d < bestD) { bestD = d; best = s; }
  }
  for (const s of stages) s.classList.toggle("is-front", s === best);
  const api = best && live.get(best);
  if (api) api.redraw();
}
const askFront = () => { if (!frontQueued) { frontQueued = true; requestAnimationFrame(front); } };
addEventListener("scroll", askFront, { passive: true });
addEventListener("resize", askFront, { passive: true });
front();
for (const stage of stages) {
  if (saver) {
    // Data saver is on: nothing heavy loads until asked.
    say(stage, `<i class="dot off"></i> Still picture · click it to load the 3D model`);
    stage.addEventListener("click", () => bring(stage), { once: true });
    stage.addEventListener("keydown", (e) => { if (e.key === "Enter" || e.key === " ") bring(stage); });
  } else near.observe(stage);
}

// ---- one button that stops everything that moves
const pause = $("#motion");
if (pause) {
  pause.addEventListener("click", () => {
    calm.user = !calm.user;
    document.documentElement.classList.toggle("calm", calm.user);
    pause.setAttribute("aria-pressed", String(calm.user));
    pause.setAttribute("aria-label", calm.user ? "Let the page move again" : "Pause all motion on this page");
    pause.title = calm.user ? "Play motion" : "Pause all motion";
    pause.firstElementChild.className = "ic " + (calm.user ? "i-play" : "i-pause");
    for (const v of films) { if (calm.user) v.pause(); else if (v.dataset.inview) { const p = v.play(); if (p && p.catch) p.catch(() => {}); } }
    for (const api of live.values()) api.redraw();
  });
}

window.glance = { live, built, stages, bring, setSize };
