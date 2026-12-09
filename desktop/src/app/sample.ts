// The sample engine's pictures: the board screens the mock-ups use (renders
// from the simulator with its sample data), by page id.

import type { DemoScreens } from "../engine/demo";

const files = import.meta.glob<string>("../assets/img/screens/*.png", { eager: true, query: "?url", import: "default" });

/** Page id to the file that shows it. */
const names: Record<string, string> = {
  cockpit: "agents",
  playing: "playing",
  deck: "deck",
  clock: "clock",
  pulse: "pulse",
  radar: "radar",
  burn: "burn",
  focus: "focus",
  matrix: "matrix",
  "clock-orbital": "clock-orbital",
  life: "life",
  boot: "boot",
  permission: "permission",
  "widget:git-status": "widget-git-status",
  "widget:world-clock": "widget-world-clock",
  "widget:github-actions": "widget-github-actions",
  "widget:made-weather": "widget-made-weather",
  "widget:made-pomodoro": "widget-made-pomodoro",
  "widget:pull-requests": "widget-pull-requests",
  "widget:pull-requests@amber": "widget-pull-requests-amber",
  "widget:pull-requests@matrix": "widget-pull-requests-matrix",
};

export function sampleScreenURL(page: string): string | null {
  const name = names[page];
  return (name && files[`../assets/img/screens/${name}.png`]) || null;
}

/** Every sample page as a preview picture. */
export function samplePreviews(): Record<string, string> {
  const out: Record<string, string> = {};
  for (const page of Object.keys(names).filter((p) => !p.includes("@"))) {
    const url = sampleScreenURL(page);
    if (url) out[page] = url;
  }
  return out;
}

const cache = new Map<string, Promise<Uint8Array | null>>();

export const sampleScreens: DemoScreens = (page) => {
  let hit = cache.get(page);
  if (!hit) {
    const url = sampleScreenURL(page);
    hit = url
      ? fetch(url)
          .then((r) => r.arrayBuffer())
          .then((b) => new Uint8Array(b))
          .catch(() => null)
      : Promise.resolve(null);
    cache.set(page, hit);
  }
  return hit;
};
