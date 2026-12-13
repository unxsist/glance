"use strict";

// Keep the case views and demo usable independently of the installer.
function switchViews(group, images, onSelect) {
  const buttons = Array.from(group.querySelectorAll("button"));
  function show(index) {
    buttons.forEach((button, i) => {
      button.setAttribute("aria-pressed", i === index);
      images[i].hidden = i !== index;
    });
    onSelect(images[index], index);
  }
  buttons.forEach((button, index) => {
    button.disabled = false;
    button.addEventListener("click", () => show(index));
  });
}

const product = document.querySelector(".product .frame");
const movie = product.querySelector("video");
switchViews(document.querySelector(".views"), product.querySelectorAll("img,video"), image => {
  if (image === movie) {
    movie.currentTime = 0;
    movie.play().catch(() => { movie.controls = true; });
  } else movie.pause();
  product.href = image.src;
  product.setAttribute("aria-label", "Open full size. " + (image.alt || movie.getAttribute("aria-label")));
});

// Local browsers disallow top-level navigation to an embedded data URL.
document.querySelectorAll(".product .frame, a.parts.shot").forEach(frame => {
  frame.addEventListener("click", event => {
    const link = frame.closest("a");
    if (!link || !link.href.startsWith("data:")) return;
    event.preventDefault();
    const modal = document.createElement("dialog");
    const media = frame.querySelector("img:not([hidden]),video:not([hidden])").cloneNode();
    if (media.tagName === "VIDEO") { media.controls = true; media.autoplay = true; }
    modal.append(media);
    document.body.append(modal);
    modal.onclick = () => modal.close();
    modal.onclose = () => modal.remove();
    modal.showModal();
  });
});

const display = document.querySelector(".sample .board");
const preview = createPreview(display);
switchViews(document.querySelector(".mode-pick"), display.querySelectorAll(".sc img"),
  (_, index) => preview.select(index));
preview.select(0);
document.documentElement.classList.remove("no-js");

const boards = document.querySelectorAll('input[name="board"]');
const consent = document.getElementById("consent");
const pending = document.getElementById("pending");
const statusLine = document.getElementById("installer-status");
const errorLine = document.getElementById("installer-error");
const cable = document.getElementById("cable");
const defaultCable = cable.textContent;
const target = document.getElementById("target");
const supported = window.isSecureContext && typeof navigator.serial?.requestPort === "function";
let selected;
let loading;
let ready = false;
let problem = "";
if (!window.isSecureContext) {
  problem = "Web Serial needs HTTPS. Open the hosted Printlet page or use the manual downloads below.";
} else if (!supported) {
  problem = "This browser lacks Web Serial. Use desktop Chrome or Edge, or download a BIN below.";
}

function updateInstall() {
  const enabled = ready && selected && consent.checked;
  errorLine.textContent = problem;
  errorLine.hidden = !problem;
  document.querySelector(".installer").hidden = !!problem;
  // Each ESP Web Tools button owns a fixed manifest, including during port selection.
  boards.forEach(board => {
    const installer = document.getElementById("install-" + board.value);
    installer.hidden = !(enabled && board === selected);
    installer.querySelector("button").disabled = installer.hidden;
  });
  consent.disabled = !selected || !!problem;
  pending.hidden = !!enabled;
  if (!selected) statusLine.textContent = "Choose your board first.";
  else if (!ready) statusLine.textContent = "Loading ESP Web Tools…";
  else statusLine.textContent = enabled ? "" : "Confirm the erase warning to continue.";
}

function pickBoard() {
  selected = document.querySelector('input[name="board"]:checked');
  consent.checked = false;
  boards.forEach(board => board.closest("label").classList.toggle("on", board === selected));
  target.textContent = selected ? selected.closest("label").querySelector("b").textContent : "the selected board";
  if (!selected) cable.textContent = defaultCable;
  else if (selected.value === "2432s024") cable.textContent = "Connect the board with a USB-C data cable.";
  else cable.textContent = "Use micro-USB or a USB-A to USB-C data cable. USB-C to USB-C won’t work on the two-port board.";

  // The only third-party code on this page is the same pinned installer as /flash/.
  if (selected && supported && !loading) {
    loading = import("https://unpkg.com/esp-web-tools@10.4.0/dist/web/install-button.js?module")
      .then(() => { ready = true; })
      .catch(() => { problem = "ESP Web Tools couldn’t load. Reload to try again, or use the manual downloads below."; })
      .finally(updateInstall);
  }
  updateInstall();
}

boards.forEach(board => board.addEventListener("change", pickBoard));
consent.addEventListener("change", updateInstall);
window.addEventListener("pageshow", event => { if (event.persisted) pickBoard(); });
pickBoard();
