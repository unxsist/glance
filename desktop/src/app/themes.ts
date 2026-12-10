// The themes the window can wear, and what each brings: the painted art and
// the names of the deck's key tones. No signals here, so tests can load it;
// `theme.ts` follows the engine.

export type ThemeID = "neon" | "amber" | "matrix";

/** A theme id from the engine's settings; neon for anything else. */
export function themeOf(id: string | null | undefined): ThemeID {
  return id === "amber" || id === "matrix" ? id : "neon";
}

const pictures = import.meta.glob<string>("../assets/img/art/b/**/*.png", { eager: true, query: "?url", import: "default" });

/** A painted picture of `art/b` (`emblem-accent`, `avatar-3-dim`) in `theme`. */
export function artIn(theme: ThemeID, name: string): string {
  return (theme !== "neon" ? pictures[`../assets/img/art/b/${theme}/${name}.png`] : undefined) ?? pictures[`../assets/img/art/b/${name}.png`] ?? "";
}

/** The deck's key tones by the names the board's theme gives them. */
const toneNames: Record<ThemeID, Record<string, string>> = {
  neon: { accent: "Cyan", accent2: "Magenta", ok: "Green", warn: "Amber", danger: "Red", dim: "Grey" },
  amber: { accent: "Amber", accent2: "Orange", ok: "Lime", warn: "Yellow", danger: "Red", dim: "Grey" },
  matrix: { accent: "Green", accent2: "Lime", ok: "Signal green", warn: "Yellow", danger: "Red", dim: "Grey" },
};

export function toneNameIn(theme: ThemeID, tone: string): string {
  return toneNames[theme][tone] ?? tone;
}
