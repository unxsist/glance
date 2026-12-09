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

// ---- the three live cases
const stages = $$(".stage");
const live = new Map();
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
function bring(stage) {
  if (stage.dataset.asked) return;
  stage.dataset.asked = "1";
  if (!glOk()) { still(stage, "this browser cannot show 3D"); return; }
  say(stage, `<i class="dot beat"></i> Loading the live model…`);
  queue = queue.then(async () => {
    try {
      room ||= await import("./showroom.js");
      const api = await room.mount(stage);
      live.set(stage, api);
      askFront();
      stage.addEventListener("stage:page", (e) => mark(stage, e.detail.index));
      mark(stage, api.player.index);
      chipsOf(stage).forEach((b, i) => b.addEventListener("click", () => { api.player.pick(i); api.redraw(); }));
      const views = $$("[data-view]", stage);
      views.forEach((b) => b.addEventListener("click", () => {
        const open = api.view(b.dataset.view);
        views.forEach((v) => v.dataset.view === "open" && v.setAttribute("aria-pressed", String(open)));
      }));
      say(stage, `<i class="dot beat"></i> Live 3D · drag to turn · tap the screen`);
    } catch (err) {
      console.warn("3D", err);
      still(stage, "the 3D model did not load");
    }
  });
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

window.glance = { live, stages, bring };
