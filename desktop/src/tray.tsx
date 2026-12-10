// The tray popover: its own small page in its own borderless window. It
// connects to the engine only while it is showing.

import { render } from "preact";
import "./theme/palette.css";
import "./theme/look-common.css";
import "./theme/look-b.css";
import "./theme/app.css";
import "./theme/motion.css";
import { host } from "./app/host";
import "./app/theme";
import { boot, disconnect } from "./app/session";
import { Popover, popoverOpened } from "./views/Popover";

document.body.classList.add("look-b");
render(
  <div class="frame">
    <Popover />
  </div>,
  document.getElementById("app")!,
);

let showing = false;
host.onPopover((visible) => {
  if (visible === showing) return;
  showing = visible;
  if (visible) popoverOpened.value += 1;
  if (visible) void boot({ start: false });
  else disconnect();
});
window.addEventListener("keydown", (event) => {
  if (event.key === "Escape") host.hidePopover();
});
