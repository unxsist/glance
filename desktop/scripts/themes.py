"""The window's colours for each board theme, and the painted art in them.

The window wears the boards' theme, as the boards do: neon is look B as it
was drawn, and amber and matrix move its hues to theirs, keeping every
colour's lightness and saturation. The accent goes to the theme's accent,
"needs you" to the theme's warning colour (what lights a board's request),
the greys and near-blacks to the theme's own tint, and the deck's six key
tones to the board's tones. The painted art (portraits, emblem, knobs, keys)
and the city glow behind the window are recoloured the same way.

    uv run --with pillow python scripts/themes.py

Writes src/theme/palette.css, src/assets/img/art/b/<theme>/ and
src/assets/img/<theme>/city-blur.jpg. Run it again after changing a colour
here or a picture in art/b; neon's files are the sources and are not touched.
"""

import colorsys
import pathlib

from PIL import Image

HERE = pathlib.Path(__file__).resolve().parent.parent / "src"

# Look B's colours, as drawn (neon), by token (`--p-<name>`), with the hue family each follows.
# The look's own names (--acc, --soft, ...) stay where it set them, on .B, now as these tokens.
TOKENS = [
    ("acc", "#4fd8ee", "accent"), ("acc-hi", "#74e4f5", "accent"), ("acc-lo", "#3fc6dc", "accent"), ("on-acc", "#04222a", "accent"),
    ("att", "#f0b94a", "warn"), ("att-hi", "#f7cd6f", "warn"), ("att-lo", "#e3a73a", "warn"), ("on-att", "#2a1a02", "warn"),
    ("txt", "#eef4f8", "grey"), ("dim", "#7d8c9b", "grey"), ("faint", "#536171", "grey"), ("soft", "#a9b7c4", "grey"),
    ("body", "#c9d4de", "grey"), ("body2", "#c3ced8", "grey"), ("base", "#d9dce2", "grey"), ("btn-txt", "#dce6ee", "grey"),
    ("nav", "#8494a4", "grey"), ("mute", "#617182", "grey"), ("label", "#6f8296", "grey"),
    ("bg", "#0a0d12", "grey"), ("well", "#080b10", "grey"), ("bg-cut", "#0b0f15", "grey"), ("inset", "#0c1016", "grey"),
    ("inset2", "#0d1218", "grey"), ("rule", "#1b2430", "grey"),
]
# Colours with an alpha in the stylesheets: rgba(var(--p-<name>-rgb), a).
TRIPLETS = [
    ("acc", (79, 216, 238), "accent"), ("att", (240, 185, 74), "warn"), ("line", (150, 180, 210), "grey"),
    ("shade", (8, 11, 15), "grey"), ("shade2", (6, 8, 11), "grey"), ("card-hi", (21, 28, 38), "grey"), ("card-lo", (15, 20, 28), "grey"),
]
# The deck's key tones as they look here, in the board's order.
TONES = ["accent", "accent2", "ok", "warn", "danger", "dim"]

# Neon is the look as drawn. The other themes give each family a hue in
# degrees (the hue of the board theme's own colour: amber's accent FFA400,
# its warning FFE14D and its edges 5C3D0A) and their key tones, the board's
# tones softened as look B softened neon's (about 70 % saturation, 63 %
# lightness).
THEMES = {
    "neon": None,
    "amber": {
        "name": "amber",
        "hue": {"accent": 38, "warn": 51, "grey": 34},
        "tones": {"accent": 38, "accent2": 16, "ok": 79, "warn": 51, "danger": 8},
    },
    "matrix": {
        "name": "matrix",
        "hue": {"accent": 137, "warn": 51, "grey": 140},
        "tones": {"accent": 137, "accent2": 80, "ok": 137, "warn": 51, "danger": 0},
    },
}
KEYS = ["key-dim", "key-lit-accent", "key-pressed-accent"]
NEON_TONES = {"accent": "#4fd8ee", "accent2": "#d86fd0", "ok": "#6fd89a", "warn": "#f0b94a", "danger": "#e8697a", "dim": "#7d8c9b"}


def rgb(hexv):
    return tuple(int(hexv[i : i + 2], 16) for i in (1, 3, 5))


def hexof(c):
    return "#" + "".join(f"{round(v):02x}" for v in c)


def rehue(c, degrees):
    """The colour with its hue set to `degrees`, lightness and saturation kept."""
    _, light, sat = colorsys.rgb_to_hls(*(v / 255 for v in c))
    return tuple(v * 255 for v in colorsys.hls_to_rgb(degrees / 360, light, sat))


def tone(degrees):
    return tuple(v * 255 for v in colorsys.hls_to_rgb(degrees / 360, 0.63, 0.7))


def palette(spec):
    lines = []
    for name, value, family in TOKENS:
        lines.append(f"--p-{name}:{value if spec is None else hexof(rehue(rgb(value), spec['hue'][family]))}")
    for name, value, family in TRIPLETS:
        c = value if spec is None else tuple(round(v) for v in rehue(value, spec["hue"][family]))
        lines.append(f"--p-{name}-rgb:{c[0]},{c[1]},{c[2]}")
    for name in TONES:
        if spec is None:
            value = NEON_TONES[name]
        elif name == "dim":
            value = hexof(rehue(rgb(NEON_TONES["dim"]), spec["hue"]["grey"]))
        else:
            value = hexof(tone(spec["tones"][name]))
        lines.append(f"--p-tone-{name}:{value}")
    # The deck's key frames, which the stylesheets paint as border images.
    folder = "" if spec is None else f"{spec['name']}/"
    for name in KEYS:
        lines.append(f"--p-art-{name}:url(../assets/img/art/b/{folder}{name}.png)")
    return ";".join(lines)


def recolour(source, target, degrees):
    """Sets every pixel's hue (HSV keeps the same chroma and value as HLS would)."""
    image = Image.open(source)
    alpha = image.getchannel("A") if image.mode in ("RGBA", "LA") else None
    _, s, v = image.convert("RGB").convert("HSV").split()
    h = Image.new("L", image.size, round(degrees / 360 * 255) % 256)
    out = Image.merge("HSV", (h, s, v)).convert("RGB")
    if alpha is not None:
        out.putalpha(alpha)
    target.parent.mkdir(parents=True, exist_ok=True)
    if target.suffix == ".jpg":
        out.save(target, quality=90, optimize=True)
    else:
        out.save(target, optimize=True)


def main():
    css = [
        "/* Generated by scripts/themes.py: the window's colours in each board theme. Neon is look B",
        "   as drawn; amber and matrix move its hues to theirs. Change the script, not this file. */",
        f":root{{{palette(None)}}}",
    ]
    for name, spec in THEMES.items():
        if spec is None:
            continue
        css.append(f':root[data-theme="{name}"]{{{palette(spec)}}}')
        css.append(f':root[data-theme="{name}"] .B::before{{background-image:url(../assets/img/{name}/city-blur.jpg)}}')
        recolour(HERE / "assets/img/city-blur.jpg", HERE / f"assets/img/{name}/city-blur.jpg", spec["hue"]["accent"])
        for art in sorted((HERE / "assets/img/art/b").glob("*.png")):
            family = "grey" if art.stem.endswith("-dim") else "accent"
            recolour(art, HERE / f"assets/img/art/b/{name}/{art.name}", spec["hue"][family])
    (HERE / "theme/palette.css").write_text("\n".join(css) + "\n")


if __name__ == "__main__":
    main()
