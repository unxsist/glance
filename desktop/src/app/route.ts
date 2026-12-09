// Which view the window shows. The address carries it (`#/agents`), so a
// view can be opened directly, by the tray, a test or a pixel comparison.

import { signal } from "@preact/signals";

export interface Place {
  id: string;
  name: string;
  icon: string;
  /** False for a place of the old app that this app does not have yet. */
  built: boolean;
  /** A gap in the rail before it, as in the mock-up. */
  gap?: boolean;
}

export const places: Place[] = [
  { id: "boards", name: "Boards", icon: "usb", built: true },
  { id: "agents", name: "Agents", icon: "agent", built: true },
  { id: "deck", name: "Deck", icon: "keyboard", built: true },
  { id: "pages", name: "Pages", icon: "sparkle", built: false },
  { id: "wall", name: "Wall", icon: "monitor", built: false },
  { id: "flash", name: "Flash", icon: "bolt", built: false, gap: true },
  { id: "settings", name: "Settings", icon: "settings", built: false },
];

function fromHash(): string {
  const id = location.hash.replace(/^#\/?/, "").split(/[?&]/)[0] ?? "";
  return places.some((p) => p.id === id) ? id : "boards";
}

/** A whole number after the view in the address: `#/deck?page=2&key=3`. */
export function hashParam(name: string): number | null {
  const query = location.hash.split("?")[1] ?? "";
  const value = Number(new URLSearchParams(query).get(name) ?? "");
  return Number.isInteger(value) && value > 0 ? value : null;
}

export const view = signal(fromHash());

window.addEventListener("hashchange", () => (view.value = fromHash()));

export function go(id: string): void {
  if (location.hash !== `#/${id}`) location.hash = `#/${id}`;
  view.value = id;
}
