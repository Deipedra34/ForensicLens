#!/usr/bin/env python3
"""Writes the end-to-end JPEG fixtures in Tests/DecoderFixtures/scenes.

Three JPEG photos of the same simulated scene, written by libjpeg-turbo
(through Pillow) the way a camera writes them:

  clean.jpg    the capture, saved once at quality 90
  cloned.jpg   the same capture with a 64x64 patch copied from (96, 96)
               to (352, 224) before saving: a copy-move forgery
  spliced.jpg  the same capture with a 96x96 patch from a different photo
               pasted at (288, 160): one taken by another camera (no
               Bayer pattern, no sensor noise) and saved at quality 50
               before it was pasted, so it carries a different
               compression history

The capture is simulated: a scene of gradients, shapes and fine texture is
sampled through an RGGB Bayer mosaic with a fixed per-pixel sensitivity
pattern (PRNU) and sensor noise, then demosaiced bilinearly. That gives
the photos the traces a real camera leaves, which several detectors rely
on, but they're not photographs; ImageEndToEndTests uses them to check
the whole pipeline on real JPEG files, not to measure accuracy.

Usage: python3 make_scene_fixtures.py   (needs Pillow)
"""
import io
import math
import os
import random

from PIL import Image

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "Tests", "DecoderFixtures", "scenes")
WIDTH, HEIGHT = 512, 384


def value_noise(width, height, cell, rnd):
    """Smoothly interpolated random values on a grid of `cell` pixels."""
    columns, rows = width // cell + 2, height // cell + 2
    grid = [[rnd.random() for _ in range(columns)] for _ in range(rows)]
    out = [0.0] * (width * height)
    for y in range(height):
        gy, fy = divmod(y / cell, 1)
        gy = int(gy)
        sy = fy * fy * (3 - 2 * fy)
        for x in range(width):
            gx, fx = divmod(x / cell, 1)
            gx = int(gx)
            sx = fx * fx * (3 - 2 * fx)
            top = grid[gy][gx] + (grid[gy][gx + 1] - grid[gy][gx]) * sx
            bottom = grid[gy + 1][gx] + (grid[gy + 1][gx + 1] - grid[gy + 1][gx]) * sx
            out[y * width + x] = top + (bottom - top) * sy
    return out


def scene(width, height, seed):
    """Three planes of 0...255 values: a lit gradient, a few flat-colored
    shapes, and texture at several scales."""
    rnd = random.Random(seed)
    texture = [value_noise(width, height, cell, rnd) for cell in (48, 12, 3)]
    shapes = []
    for _ in range(9):
        shapes.append((rnd.uniform(0, width), rnd.uniform(0, height), rnd.uniform(25, 110), rnd.uniform(25, 90),
                       [rnd.uniform(30, 220) for _ in range(3)], rnd.random() < 0.5))
    planes = [[0.0] * (width * height) for _ in range(3)]
    for y in range(height):
        for x in range(width):
            i = y * width + x
            color = [90 + 70 * x / width + 30 * y / height, 110 + 40 * y / height, 140 - 50 * x / width]
            for cx, cy, rx, ry, fill, ellipse in shapes:
                dx, dy = (x - cx) / rx, (y - cy) / ry
                if (dx * dx + dy * dy <= 1) if ellipse else (abs(dx) <= 1 and abs(dy) <= 1):
                    color = list(fill)
            detail = 40 * (texture[0][i] - 0.5) + 30 * (texture[1][i] - 0.5) + 18 * (texture[2][i] - 0.5)
            for c in range(3):
                planes[c][i] = color[c] + detail * (1 + 0.2 * c)
    return planes


def capture(planes, width, height, seed, noise=2.0, prnu=0.03):
    """The scene as a camera records it: one color per pixel through an
    RGGB mosaic, scaled by the sensor's fixed sensitivity pattern, plus
    noise, then demosaiced by averaging same-color neighbors."""
    rnd = random.Random(seed)
    sensor = random.Random(1234)  # the camera's own PRNU: the same for every photo it takes
    def channel(x, y):
        return 0 if (x % 2 == 0 and y % 2 == 0) else 2 if (x % 2 == 1 and y % 2 == 1) else 1
    mosaic = [0.0] * (width * height)
    for y in range(height):
        for x in range(width):
            i = y * width + x
            gain = 1 + prnu * sensor.gauss(0, 1)
            mosaic[i] = planes[channel(x, y)][i] * gain + rnd.gauss(0, noise)

    def at(x, y):
        x = -x if x < 0 else 2 * width - 2 - x if x >= width else x
        y = -y if y < 0 else 2 * height - 2 - y if y >= height else y
        return mosaic[y * width + x], channel(x, y)

    pixels = bytearray(width * height * 3)
    near = [(-1, 0), (1, 0), (0, -1), (0, 1)]
    corners = [(-1, -1), (1, -1), (-1, 1), (1, 1)]
    for y in range(height):
        for x in range(width):
            own, own_channel = at(x, y)
            for c in range(3):
                if c == own_channel:
                    value = own
                else:
                    samples = [v for v, k in (at(x + dx, y + dy) for dx, dy in near) if k == c]
                    if not samples:
                        samples = [v for v, k in (at(x + dx, y + dy) for dx, dy in corners) if k == c]
                    value = sum(samples) / len(samples)
                pixels[(y * width + x) * 3 + c] = max(0, min(255, int(round(value))))
    return Image.frombytes("RGB", (width, height), bytes(pixels))


def jpeg(image, quality):
    out = io.BytesIO()
    image.save(out, "JPEG", quality=quality, subsampling=2)  # 4:2:0, as cameras write
    return out.getvalue()


def main():
    os.makedirs(ROOT, exist_ok=True)
    host = capture(scene(WIDTH, HEIGHT, seed=11), WIDTH, HEIGHT, seed=21)

    with open(os.path.join(ROOT, "clean.jpg"), "wb") as f:
        f.write(jpeg(host, 90))

    cloned = host.copy()
    cloned.paste(host.crop((96, 96, 160, 160)), (352, 224))
    with open(os.path.join(ROOT, "cloned.jpg"), "wb") as f:
        f.write(jpeg(cloned, 90))

    # The donor photo: another scene, rendered straight to RGB with almost
    # no noise (no mosaic, no PRNU), and saved at a much lower quality.
    donor_planes = scene(96, 96, seed=77)
    donor = Image.frombytes("RGB", (96, 96), bytes(
        max(0, min(255, int(round(donor_planes[c][i])))) for i in range(96 * 96) for c in range(3)))
    donor = Image.open(io.BytesIO(jpeg(donor, 50))).convert("RGB")
    spliced = host.copy()
    spliced.paste(donor, (288, 160))
    with open(os.path.join(ROOT, "spliced.jpg"), "wb") as f:
        f.write(jpeg(spliced, 90))


if __name__ == "__main__":
    main()
