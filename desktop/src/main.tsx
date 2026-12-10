import { render } from "preact";
import "./theme/palette.css";
import "./theme/look-common.css";
import "./theme/look-b.css";
import "./theme/app.css";
import "./theme/motion.css";
import { boot } from "./app/session";
import "./app/theme";
import { startTray } from "./app/tray";
import { App } from "./views/App";

document.body.classList.add("look-b");
render(<App />, document.getElementById("app")!);
startTray();
void boot();
