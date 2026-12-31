#!/usr/bin/env python3
"""Writes the JPEG decoder fixtures in Tests/DecoderFixtures/jpeg.

Each fixture is a small JPEG plus the pixels libjpeg-turbo decodes it to
(through Pillow, with its default settings: islow inverse DCT, fancy
upsampling), stored as a binary PPM (color) or PGM (grayscale) of the same
name. JPEGReferenceTests decodes every JPEG with ForensicLens's own decoder
and compares it with the reference.

Pillow writes the common variants. jpeg_encoder.py, next to this script,
writes the ones Pillow can't: unusual sampling factors, one scan per
component, Adobe markers and RGB component IDs. Unsupported variants go to
unsupported/, with no reference.

Usage: python3 make_jpeg_fixtures.py   (needs Pillow built with libjpeg-turbo)
"""
import io
import os
import random
import sys

from PIL import Image, features

import jpeg_encoder

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "Tests", "DecoderFixtures", "jpeg")


def scene(width, height, seed):
    """Gradients, noise and hard-edged patches, so every coefficient and
    every chroma edge gets exercised."""
    rnd = random.Random(seed)
    img = Image.new("RGB", (width, height))
    px = img.load()
    for y in range(height):
        for x in range(width):
            r = x * 255 // max(1, width - 1) + rnd.randint(-30, 30)
            g = y * 255 // max(1, height - 1) + rnd.randint(-30, 30)
            b = (x ^ y) * 7 + rnd.randint(-60, 60)
            if (x // 6 + y // 5) % 3 == 0:
                r, b = b, r
            px[x, y] = (max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)) % 256)
    return img


def planes(img, ycc=True):
    pixels = list(getattr(img, "get_flattened_data", img.getdata)())
    if ycc:
        pixels = [jpeg_encoder.rgb_to_ycc(*p) for p in pixels]
    return [[p[i] for p in pixels] for i in range(3)]


def write(name, data, directory=ROOT):
    os.makedirs(directory, exist_ok=True)
    with open(os.path.join(directory, name + ".jpg"), "wb") as f:
        f.write(data)
    if directory != ROOT:
        return
    ref = Image.open(io.BytesIO(data))
    ref.load()
    assert ref.mode in ("L", "RGB"), (name, ref.mode)
    ref.save(os.path.join(ROOT, name + (".pgm" if ref.mode == "L" else ".ppm")))
    print(f"{name:32s} {ref.size[0]}x{ref.size[1]} {ref.mode:3s} {len(data)} bytes")


def pillow(img, **options):
    buffer = io.BytesIO()
    img.save(buffer, "JPEG", **options)
    return buffer.getvalue()


def main():
    if not features.check_feature("libjpeg_turbo"):
        sys.exit("Pillow must be built with libjpeg-turbo")
    print("libjpeg-turbo", features.version("libjpeg_turbo"), "via Pillow", Image.__version__)

    img = scene(37, 29, 1)
    gray = img.convert("L")

    # Pillow: the subsampling modes, progressive, restart intervals.
    for subsampling, label in ((0, "444"), (1, "422"), (2, "420")):
        write(f"color-{label}-q90", pillow(img, quality=90, subsampling=subsampling))
        write(f"color-{label}-progressive", pillow(img, quality=90, subsampling=subsampling, progressive=True))
    write("color-420-q50", pillow(img, quality=50, subsampling=2))
    write("color-420-optimized-huffman", pillow(img, quality=75, subsampling=2, optimize=True))
    write("color-420-restart-3-blocks", pillow(img, quality=90, subsampling=2, restart_marker_blocks=3))
    write("color-422-restart-every-row", pillow(img, quality=90, subsampling=1, restart_marker_rows=1))
    write("color-420-progressive-restart", pillow(img, quality=90, subsampling=2, progressive=True, restart_marker_rows=1))
    write("gray-q85", pillow(gray, quality=85))
    write("gray-progressive", pillow(gray, quality=85, progressive=True))
    write("gray-restart-2-blocks", pillow(gray, quality=85, restart_marker_blocks=2))
    write("tiny-1x1-420", pillow(scene(1, 1, 2), quality=90, subsampling=2))
    write("tiny-2x3-420", pillow(scene(2, 3, 3), quality=90, subsampling=2))
    write("odd-17x9-422-progressive", pillow(scene(17, 9, 4), quality=90, subsampling=1, progressive=True))
    write("rgb-keep-rgb", pillow(img, quality=90, keep_rgb=True))

    # jpeg_encoder: what Pillow can't write.
    small = scene(29, 21, 7)
    ycc = planes(small)
    width, height = small.size
    for sampling, label in (([(1, 2), (1, 1), (1, 1)], "440"), ([(4, 1), (1, 1), (1, 1)], "411"),
                            ([(2, 2), (2, 1), (1, 2)], "mixed")):
        write(f"sampling-{label}", jpeg_encoder.encode(ycc, width, height, sampling))
    write("multiscan-420", jpeg_encoder.encode(ycc, width, height, [(2, 2), (1, 1), (1, 1)], per_component_scans=True))
    write("multiscan-422-restart-2", jpeg_encoder.encode(ycc, width, height, [(2, 1), (1, 1), (1, 1)],
                                                         per_component_scans=True, restart=2))
    write("multiscan-mixed", jpeg_encoder.encode(ycc, width, height, [(2, 2), (2, 1), (1, 2)], per_component_scans=True))
    rgb = planes(small, ycc=False)
    write("adobe-rgb", jpeg_encoder.encode(rgb, width, height, [(1, 1)] * 3, adobe=0))
    write("rgb-component-ids", jpeg_encoder.encode(rgb, width, height, [(1, 1)] * 3, component_ids=[0x52, 0x47, 0x42]))
    write("adobe-ycc-420", jpeg_encoder.encode(ycc, width, height, [(2, 2), (1, 1), (1, 1)], adobe=1))

    # Unsupported: decoding must fail with a clear message.
    write("cmyk", pillow(img.convert("CMYK"), quality=90), directory=os.path.join(ROOT, "unsupported"))


if __name__ == "__main__":
    main()
