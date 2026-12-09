"""A small GIF89a writer in plain Python and numpy.

The render PC has Blender but no ffmpeg, ImageMagick or Pillow, and Blender
writes no GIF. Both model sites take animated GIFs in a gallery, so this
makes them: one palette for the whole clip (median cut), ordered dither so
soft backgrounds do not band, LZW by the book.
"""
import numpy as np

BAYER = np.array([[0, 32, 8, 40, 2, 34, 10, 42], [48, 16, 56, 24, 50, 18, 58, 26], [12, 44, 4, 36, 14, 46, 6, 38],
                  [60, 28, 52, 20, 62, 30, 54, 22], [3, 35, 11, 43, 1, 33, 9, 41], [51, 19, 59, 27, 49, 17, 57, 25],
                  [15, 47, 7, 39, 13, 45, 5, 37], [63, 31, 55, 23, 61, 29, 53, 21]], dtype=np.float32) / 64.0 - 0.5


def median_cut(pixels, n=256):
    """`pixels` (N, 3) uint8 -> (n, 3) uint8 palette."""
    boxes = [pixels]
    while len(boxes) < n:
        # Split the box with the widest channel, weighted by how many pixels it holds.
        best, score = None, -1.0
        for i, b in enumerate(boxes):
            if len(b) < 2:
                continue
            spread = float((b.max(0).astype(np.int32) - b.min(0)).max()) * (len(b) ** 0.35)
            if spread > score:
                best, score = i, spread
        if best is None or score <= 0:
            break
        b = boxes.pop(best)
        ch = int(np.argmax(b.max(0).astype(np.int32) - b.min(0)))
        order = np.argsort(b[:, ch], kind="stable")
        b = b[order]
        mid = len(b) // 2
        boxes += [b[:mid], b[mid:]]
    pal = np.array([b.mean(0) for b in boxes]).round().astype(np.uint8)
    if len(pal) < n:
        pal = np.concatenate([pal, np.zeros((n - len(pal), 3), np.uint8)])
    return pal


def lookup(pal):
    """Nearest palette entry for every 5-bit-per-channel colour."""
    g = (np.arange(32, dtype=np.float32) * 8 + 4)
    grid = np.stack(np.meshgrid(g, g, g, indexing="ij"), -1).reshape(-1, 3)
    out = np.empty(len(grid), np.uint8)
    p = pal.astype(np.float32)
    for i in range(0, len(grid), 4096):
        d = ((grid[i:i + 4096, None, :] - p[None, :, :]) ** 2).sum(-1)
        out[i:i + 4096] = d.argmin(1)
    return out.reshape(32, 32, 32)


def lzw(data, min_code=8):
    clear, eoi = 1 << min_code, (1 << min_code) + 1
    out = bytearray()
    buf, bits, size = 0, 0, min_code + 1
    table, nxt = {}, eoi + 1

    buf |= clear << bits
    bits += size
    prefix = data[0]
    for k in data[1:]:
        key = (prefix << 8) | k
        hit = table.get(key)
        if hit is not None:
            prefix = hit
            continue
        buf |= prefix << bits
        bits += size
        while bits >= 8:
            out.append(buf & 255)
            buf >>= 8
            bits -= 8
        if nxt == 4096:
            buf |= clear << bits
            bits += size
            table, nxt, size = {}, eoi + 1, min_code + 1
        else:
            table[key] = nxt
            if nxt == (1 << size):
                size += 1
            nxt += 1
        prefix = k
    for code in (prefix, eoi):
        buf |= code << bits
        bits += size
    while bits > 0:
        out.append(buf & 255)
        buf >>= 8
        bits -= 8
    return bytes(out)


def write_gif(path, frames, fps=12, loop=0, dither=10.0):
    """`frames`: list of (H, W, 3) uint8 arrays, all the same size."""
    h, w = frames[0].shape[:2]
    step = max(1, len(frames) // 12)
    sample = np.concatenate([f[::3, ::3].reshape(-1, 3) for f in frames[::step]])
    pal = median_cut(sample)
    lut = lookup(pal)
    tile = np.tile(BAYER, (h // 8 + 1, w // 8 + 1))[:h, :w, None] * dither
    delay = max(2, round(100 / fps))
    with open(path, "wb") as f:
        f.write(b"GIF89a" + w.to_bytes(2, "little") + h.to_bytes(2, "little") + bytes([0xF7, 0, 0]))
        f.write(pal.tobytes())
        f.write(b"\x21\xFF\x0BNETSCAPE2.0\x03\x01" + loop.to_bytes(2, "little") + b"\x00")
        for fr in frames:
            q = np.clip(fr.astype(np.float32) + tile, 0, 255).astype(np.uint8) >> 3
            idx = lut[q[..., 0], q[..., 1], q[..., 2]]
            f.write(b"\x21\xF9\x04\x00" + delay.to_bytes(2, "little") + b"\x00\x00")
            f.write(b"\x2C\x00\x00\x00\x00" + w.to_bytes(2, "little") + h.to_bytes(2, "little") + b"\x00")
            data = lzw(idx.tobytes())
            f.write(bytes([8]))
            for i in range(0, len(data), 255):
                chunk = data[i:i + 255]
                f.write(bytes([len(chunk)]) + chunk)
            f.write(b"\x00")
        f.write(b"\x3B")
