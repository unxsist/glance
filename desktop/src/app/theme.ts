// The window wears the boards' theme, as the boards do: the global one from
// Settings. Its colours are tokens on :root (theme/palette.css, made by
// scripts/themes.py), switched by `data-theme` on the document; the painted
// art has a copy per theme (themes.ts).

import { computed, effect } from "@preact/signals";
import { engine } from "./session";
import { type ThemeID, artIn, themeOf, toneNameIn } from "./themes";

/** The global theme; neon until an engine says otherwise. */
export const theme = computed<ThemeID>(() => themeOf(engine.value?.settings.theme));

effect(() => {
  document.documentElement.dataset.theme = theme.value;
});

/** A painted picture of `art/b` in the current theme. */
export function art(name: string): string {
  return artIn(theme.value, name);
}

/** A deck key tone's name in the current theme. */
export function toneName(tone: string): string {
  return toneNameIn(theme.value, tone);
}
