#!/usr/bin/env python3
"""Writes the chime sounds in app/Assets/sounds.

The sounds are made here from sine tones, so they are the project's own:
no samples from an operating system, a product or a game. Run it again
after changing a note; the output is the same on every machine.

    python3 scripts/build-sounds.py
"""

import math
import os
import struct
import wave

RATE = 22050
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "app", "Assets", "sounds")


def note(frequency, seconds, level):
    """A soft bell: a sine with a little of its octave, a 6 ms attack and
    an exponential decay."""
    samples = []
    for i in range(int(seconds * RATE)):
        t = i / RATE
        attack = min(1.0, t / 0.006)
        decay = math.exp(-t * 5.0 / seconds)
        tone = math.sin(2 * math.pi * frequency * t) + 0.25 * math.sin(4 * math.pi * frequency * t)
        samples.append(level * attack * decay * tone / 1.25)
    return samples


def mix(parts, seconds):
    """Notes placed at their start times (seconds), added together."""
    out = [0.0] * int(seconds * RATE)
    for start, samples in parts:
        offset = int(start * RATE)
        for i, s in enumerate(samples):
            if offset + i < len(out):
                out[offset + i] += s
    # The last 10 ms fade to nothing, so the end never clicks.
    fade = int(0.010 * RATE)
    for i in range(fade):
        out[-1 - i] *= i / fade
    return out


def write(name, samples):
    os.makedirs(ROOT, exist_ok=True)
    path = os.path.join(ROOT, name + ".wav")
    with wave.open(path, "wb") as f:
        f.setnchannels(1)
        f.setsampwidth(2)
        f.setframerate(RATE)
        f.writeframes(b"".join(struct.pack("<h", int(max(-1.0, min(1.0, s)) * 32767)) for s in samples))
    print(f"{path}: {len(samples) / RATE:.2f} s, peak {max(abs(s) for s in samples):.2f}")


# Needs you: two notes going up a fourth, a question.
write("needs-you", mix([(0.00, note(659.26, 0.30, 0.30)), (0.14, note(880.00, 0.42, 0.30))], 0.56))
# Done: one lower note, a full stop.
write("done", mix([(0.00, note(523.25, 0.45, 0.28))], 0.45))
