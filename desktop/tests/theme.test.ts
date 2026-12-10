import { describe, expect, it } from "vitest";
import { artIn, themeOf, toneNameIn } from "../src/app/themes";

describe("the window's themes", () => {
  it("are the boards' themes, neon for anything else", () => {
    expect(themeOf("amber")).toBe("amber");
    expect(themeOf("matrix")).toBe("matrix");
    expect(themeOf(null)).toBe("neon");
    expect(themeOf("no-such-theme")).toBe("neon");
  });

  it("bring the painted art and the key tones' names in each theme", () => {
    expect(artIn("neon", "emblem-accent")).toMatch(/emblem-accent/);
    expect(artIn("neon", "emblem-accent")).not.toMatch(/amber|matrix/);
    expect(artIn("amber", "emblem-accent")).toMatch(/amber\/emblem-accent/);
    expect(artIn("matrix", "avatar-3-dim")).toMatch(/matrix\/avatar-3-dim/);
    expect(artIn("amber", "no-such-picture")).toBe("");
    expect(toneNameIn("neon", "accent")).toBe("Cyan");
    expect(toneNameIn("amber", "warn")).toBe("Yellow");
    expect(toneNameIn("matrix", "accent")).toBe("Green");
  });
});
