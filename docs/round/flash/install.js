"use strict";

const installer = document.querySelector("esp-web-install-button");
const activate = installer.querySelector("button");
const consent = document.getElementById("consent");
const pending = document.getElementById("pending");
const statusLine = document.getElementById("status");
const download = document.getElementById("download");
let ready = false;
let loading;

function unavailable(message) {
  consent.disabled = true;
  statusLine.className = "warn";
  statusLine.textContent = message;
}

function updateInstall() {
  // Keep the real button inaccessible until both checks have finished, even
  // if the user withdraws consent while the module is loading.
  const enabled = ready && consent.checked;
  installer.hidden = activate.disabled = !enabled;
  pending.hidden = enabled;
  if (consent.disabled) return;
  if (!consent.checked) {
    statusLine.textContent = "Confirm the erase warning to continue.";
  } else if (ready) {
    statusLine.textContent = "Ready to select the USB port.";
  } else {
    statusLine.textContent = "Loading ESP Web Tools…";
    loading ??= import("https://unpkg.com/esp-web-tools@10.4.0/dist/web/install-button.js?module")
      .then(() => { ready = true; updateInstall(); })
      .catch(() => unavailable("ESP Web Tools couldn’t load. Reload to try again or use the manual install."));
  }
}

async function prepare() {
  consent.checked = false;
  if (!window.isSecureContext || location.protocol === "file:") {
    unavailable("Web Serial needs HTTPS. Open the hosted installer or use the manual install.");
    return;
  }
  statusLine.textContent = "Checking the Round firmware…";
  // Check our published target here. ESP Web Tools checks the connected
  // chip against that target when the user selects a port.
  try {
    const response = await fetch(installer.getAttribute("manifest"));
    if (!response.ok) throw new Error();
    const manifest = await response.json();
    const [build] = manifest.builds;
    const [part] = build.parts;
    if (manifest.builds.length !== 1 || build.chipFamily !== "ESP32-C3" ||
        build.parts.length !== 1 || part.offset !== 0 ||
        part.path !== download.getAttribute("href")) throw new Error();
    document.getElementById("version").textContent = "Firmware " + manifest.version;
  } catch {
    download.removeAttribute("href");
    unavailable("The Round firmware is missing or the manifest doesn’t match this board. Reload to check again.");
    return;
  }
  if (typeof navigator.serial?.requestPort !== "function") {
    unavailable("This browser lacks Web Serial. Use desktop Chrome or Edge, or download the BIN below.");
  } else {
    consent.disabled = false;
    updateInstall();
  }
}

consent.addEventListener("change", updateInstall);
window.addEventListener("pageshow", event => {
  if (event.persisted) {
    consent.checked = false;
    updateInstall();
  }
});
prepare();
