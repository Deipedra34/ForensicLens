#!/usr/bin/env python3
"""Writes the photos scripts/benchmark/decode.sh times the decoders on.

A 12-megapixel (4000x3000) and a 24-megapixel (6000x4000) image, each as a
baseline JPEG, a progressive JPEG (both quality 90, 4:2:0, as cameras
write) and an 8-bit RGB PNG. The content is gradients with blurred and
fine noise on top: smooth areas and detail, like a photo, so the entropy
coding does a realistic amount of work.

Usage: python3 make_decode_images.py <output directory>   (needs Pillow)
"""
import os
import sys

from PIL import Image, ImageChops, ImageFilter


def photo(width, height):
    gradient = Image.linear_gradient("L").resize((width, height))
    radial = Image.radial_gradient("L").resize((width, height))
    coarse = Image.effect_noise((width // 16, height // 16), 60).resize((width, height), Image.Resampling.BICUBIC)
    channels = []
    for index, base in enumerate([gradient, radial, coarse]):
        fine = Image.effect_noise((width, height), 10 + 4 * index)
        mixed = ImageChops.add(ImageChops.multiply(base, coarse.filter(ImageFilter.GaussianBlur(2))), fine, scale=1.6, offset=-40)
        channels.append(mixed)
    return Image.merge("RGB", channels)


def main():
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    for label, size in [("12mp", (4000, 3000)), ("24mp", (6000, 4000))]:
        image = photo(*size)
        image.save(os.path.join(out, f"{label}-baseline.jpg"), "JPEG", quality=90, subsampling=2)
        image.save(os.path.join(out, f"{label}-progressive.jpg"), "JPEG", quality=90, subsampling=2, progressive=True)
        image.save(os.path.join(out, f"{label}.png"), "PNG", compress_level=6)


if __name__ == "__main__":
    main()
