// Home-only controls. The 3D models live in showroom.js and load separately.
import { ScreenPlayer, watch } from "./screens.js";

// Map the player's rectangle to the four LCD corners in the 895 × 655 Pod image.
// The transform is projective, so the top and bottom can have different widths.
function fitScreen(plane) {
  const [[x0,y0],[x1,y1],[x2,y2],[x3,y3]] = [[228,108], [605,60], [709,344], [324,415]];
  const dx = x0-x1+x2-x3, dy = y0-y1+y2-y3;
  const det = (x1-x2)*(y3-y2) - (x3-x2)*(y1-y2);
  const g = (dx*(y3-y2) - dy*(x3-x2)) / det;
  const h = ((x1-x2)*dy - (y1-y2)*dx) / det;
  new ResizeObserver(([entry]) => {
    const s = entry.contentRect.width / 895;
    const matrix = [
      s*(x1-x0+g*x1)/320, s*(y1-y0+g*y1)/320, 0, g/320,
      s*(x3-x0+h*x3)/240, s*(y3-y0+h*y3)/240, 0, h/240,
      0,0,1,0, s*x0,s*y0,0,1
    ];
    plane.style.transform = "matrix3d(" + matrix.join(",") + ")";
    plane.hidden = false;
  }).observe(plane.parentElement);
}

async function startPod() {
  const pod = document.querySelector(".pod");
  const controls = document.querySelector(".pod-controls");
  const plane = pod.querySelector(".projection");
  fitScreen(plane);
  const canvas = document.createElement("canvas");
  canvas.width = 640;
  canvas.height = 480;
  canvas.setAttribute("aria-hidden", "true");
  const pages = ["pulse", "agents", "deck", "playing", "overhead", "orbital"];
  const player = new ScreenPlayer(canvas, pages, { auto: false });
  await player.ready;
  if (!player.tick(performance.now())) return;
  plane.append(canvas);
  watch(player, pod);
  const buttons = pages.map((id, i) => {
    const button = document.createElement("button");
    button.type = "button";
    button.setAttribute("aria-label", player.meta[id].title);
    button.onclick = () => player.pick(i);
    controls.querySelector(".screen-picker").append(button);
    return button;
  });
  player.onpage = (index, id) => {
    buttons.forEach((b, i) => b.setAttribute("aria-pressed", i === index));
    controls.querySelector(".readout span").textContent = "0" + (index + 1) + " / 0" + pages.length;
    controls.querySelector(".readout b").textContent = player.meta[id].title;
  };
  player.onpage(0, pages[0]);
  pod.disabled = false;
  controls.hidden = false;
  const [prev, next] = controls.querySelectorAll(":scope > button");
  prev.onclick = () => player.prev(true);
  next.onclick = pod.onclick = () => player.next(true);
}

function casePicker() {
  const carousel = document.querySelector(".carousel");
  const items = Array.from(carousel.querySelectorAll(".model"));
  const names = items.map(item => item.querySelector("img").alt);
  let selected = names.indexOf("Terminal");
  const positions = items.map((item, index) => {
    const button = document.createElement("button");
    button.type = "button";
    button.setAttribute("aria-label", names[index]);
    button.onclick = () => select(index);
    document.querySelector(".positions").append(button);
    item.onclick = () => {
      if (selected === index) location.href = "cases/" + item.dataset.case + "/";
      else select(index);
    };
    return button;
  });

  function select(index) {
    const n = items.length, half = Math.floor(n / 2);
    selected = (index + n) % n;
    items.forEach((item, i) => {
      const delta = (n + i - selected + half) % n - half;
      item.dataset.offset = delta;
      item.tabIndex = delta === 0 ? 0 : -1;
      item.setAttribute("aria-label", delta === 0 ? "Open " + names[i] + " print guide" : "Show " + names[i]);
      item.inert = Math.abs(delta) > 1;
      positions[i].setAttribute("aria-pressed", delta === 0);
    });
    const key = items[selected].dataset.case;
    document.querySelector(".case-name .mono").textContent = "0" + (selected + 1) + " / 0" + n;
    document.querySelector(".case-name h3").textContent = names[selected];
    document.querySelector(".case-link").href = "cases/" + key + "/#downloads";
    const view = document.querySelector(".inspect");
    const model = document.getElementById("live-" + key);
    view.href = model ? "#" + model.id : "cases/" + key + "/";
    view.textContent = model ? "Explore in 3D ↓" : "Build guide ↗";
  }

  carousel.querySelector(".prev").onclick = () => select(selected - 1);
  carousel.querySelector(".next").onclick = () => select(selected + 1);
  carousel.addEventListener("keydown", event => {
    if (!["ArrowRight", "ArrowLeft"].includes(event.key)) return;
    event.preventDefault();
    select(selected + (event.key === "ArrowRight" ? 1 : -1));
    if (event.target.classList.contains("model")) items[selected].focus({preventScroll: true});
  });
  let start;
  carousel.addEventListener("touchstart", event => { start = event.touches[0]; }, {passive: true});
  carousel.addEventListener("touchend", event => {
    if (!start) return;
    const dx = event.changedTouches[0].clientX - start.clientX;
    const dy = event.changedTouches[0].clientY - start.clientY;
    if (Math.abs(dx) > Math.max(50, Math.abs(dy) * 1.6)) select(selected + (dx > 0 ? -1 : 1));
    start = null;
  }, {passive: true});
  select(selected);
}

function dialogs() {
  if (!window.HTMLDialogElement) return;
  // Reuse the installer URLs and requirements from the full installation section.
  const list = document.querySelector(".packages");
  for (const os of document.querySelectorAll("#get .os")) {
    const link = document.createElement("a");
    link.href = os.querySelector("a").href;
    const name = document.createElement("b");
    name.textContent = os.querySelector("h3").textContent;
    const requirements = document.createElement("small");
    requirements.textContent = os.querySelector(".req").textContent;
    name.append(requirements);
    link.append(name);
    list.append(link);
  }
  for (const trigger of document.querySelectorAll("[data-get], [data-demo]")) {
    const dialog = document.getElementById(trigger.hasAttribute("data-get") ? "download" : "demo");
    trigger.setAttribute("aria-haspopup", "dialog");
    trigger.addEventListener("click", event => {
      if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return;
      event.preventDefault();
      dialog.showModal();
      dialog.querySelector("video")?.play().catch(() => {});
    });
  }
  for (const dialog of document.querySelectorAll("dialog")) {
    dialog.querySelector("button").onclick = () => dialog.close();
    dialog.addEventListener("close", () => dialog.querySelector("video")?.pause());
    dialog.addEventListener("click", event => {
      const r = dialog.getBoundingClientRect();
      if (event.target.closest("a") || (event.target === dialog &&
          (event.clientX < r.left || event.clientX > r.right || event.clientY < r.top || event.clientY > r.bottom))) dialog.close();
    });
  }
}

casePicker();
dialogs();
startPod().catch(() => {}); // The still frame stays in place if a strip cannot load.
document.documentElement.classList.replace("no-js", "js");
