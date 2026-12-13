"use strict";

// The device supplies both the pixels and hit testing. The preview only converts
// RGB565 to canvas pixels, scales touch coordinates and mirrors the soft keys.
function createPreview(display) {
  const panel = display.querySelector("canvas");
  const [still, report] = display.querySelectorAll(".sc img");
  const ctx = panel.getContext("2d");
  const keys = document.querySelector(".sim-keys");
  const name = document.getElementById("screen-name");
  const hint = document.querySelector(".sample-caption .js-only");
  const samples = [
    ["screen", "Printing"], ["printlet-paused", "Paused"], ["printlet-error", "Fault"],
    ["printlet-stale", "Stale"], ["printlet-done", "Complete"], ["printlet-cat", "Cat bot"]
  ];
  const labels = [
    ["Next", "Pause", "Timer"], ["5 min", "15 min", "25 min", "Back"],
    ["End timer", "Back"], ["Done", "Again"], ["Stop", "Pause"], ["Stop", "Play"],
    ["Next", "Play", "Timer"], ["Next", "Timer"]
  ];
  let device, image, mode = 0, index = 0, timer, visible = false, previousKeys;
  let started = !matchMedia("(prefers-reduced-motion: reduce)").matches;
  const now = () => Math.floor(performance.now());
  function controls(id, options, activate) {
    if (previousKeys === id) return;
    previousKeys = id;
    const focus = [...keys.children].indexOf(document.activeElement);
    keys.replaceChildren(...options.map((label, i) => {
      const button = document.createElement("button");
      button.type = "button";
      button.textContent = label;
      button.onclick = () => activate(i);
      return button;
    }));
    keys.hidden = false;
    if (focus !== -1) keys.children[Math.min(focus, options.length - 1)].focus({preventScroll:true});
  }
  function tap(x, y) {
    if (!device || mode) return;
    device.tap(x, y, now());
    refresh();
  }
  function draw() {
    const ptr = device.draw(now());
    const pixels = new Uint16Array(device.memory.buffer, ptr, 320 * 240);
    const out = image.data;
    for (let i = 0, j = 0; i < pixels.length; i++) {
      const v = pixels[i];
      out[j++] = ((v >> 11) * 255 / 31) | 0;
      out[j++] = (((v >> 5) & 63) * 255 / 63) | 0;
      out[j++] = ((v & 31) * 255 / 31) | 0;
      out[j++] = 255;
    }
    ctx.putImageData(image, 0, 0);
    const state = device.controls();
    const row = labels[state];
    controls(state, row, i => tap(Math.floor((i + 0.5) * 320 / row.length), 216));
  }
  function refresh() {
    clearTimeout(timer);
    if (!mode && device && started && visible && !document.hidden) {
      draw();
      timer = setTimeout(refresh, 83);
    }
  }
  function sample() {
    const [file, description] = samples[index];
    report.src = "./" + file + ".png";
    report.alt = "Sample Bambu Lab status. " + description;
    name.textContent = "Sample · " + description;
  }
  function begin() {
    started = true;
    device.reset(now());
    select(0);
  }
  function select(indexMode) {
    mode = indexMode;
    panel.hidden = !!mode || !device || !started;
    still.hidden = !!mode || !panel.hidden;
    report.hidden = !mode;
    display.disabled = !mode && !device;
    if (mode) {
      sample();
      display.setAttribute("aria-label", "Show the next sample printer report");
      hint.textContent = "Tap for next report";
      controls("reports", ["Previous report", "Next report"], i => {
        index = (index + (i ? 1 : -1) + samples.length) % samples.length;
        sample();
      });
    } else {
      name.textContent = device && started ? "Live simulator" : "Standalone preview";
      hint.textContent = !device ? "Still image" : started ? "Touch to play" : "Start demo";
      display.setAttribute("aria-label", started ? "Tap the simulated touchscreen. Use the controls below for keyboard access." : "Start demo");
      if (device && !started) controls("start", ["Start demo"], begin);
      if (!device) keys.hidden = true;
      if (device && started) draw();
    }
    refresh();
  }
  display.addEventListener("click", event => {
    if (mode) { index = (index + 1) % samples.length; sample(); return; }
    if (!started) return begin();
    if (event.detail === 0) return tap(160, 96);
    const r = panel.getBoundingClientRect();
    tap(Math.floor((event.clientX - r.left) * 320 / r.width),
        Math.floor((event.clientY - r.top) * 240 / r.height));
  });
  const observer = new IntersectionObserver(([entry]) => {
    visible = entry.isIntersecting;
    refresh();
  });
  observer.observe(display);
  document.addEventListener("visibilitychange", refresh);
  async function load() {
    if (!ctx) return;
    const bytes = window.printletImage || await (await fetch("./printlet.wasm")).arrayBuffer();
    const {instance} = await WebAssembly.instantiate(bytes);
    instance.exports._initialize();
    instance.exports.reset(now());
    image = ctx.createImageData(320, 240);
    device = instance.exports;
    select(mode);
  }
  load().catch(() => { device = null; select(mode); });
  return {select};
}
