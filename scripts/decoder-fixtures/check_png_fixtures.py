#!/usr/bin/env python3
"""Confirms that libpng decodes every PNG fixture to its reference.

make_png_fixtures.py writes both the PNGs and the pixels they must decode
to, so on their own the references only prove the generator and the
decoder agree. This script asks libpng, through Netpbm's pngtopnm, for an
independent answer: each fixture is decoded, reduced to 8 bits the same
way (16-bit samples keep their high byte; 1-, 2- and 4-bit gray scales to
0...255; alpha, which pngtopnm leaves out, is dropped) and compared byte
for byte with the .ppm or .pgm next to it.

Usage: python3 check_png_fixtures.py   (needs pngtopnm: apt install netpbm)
Exits non-zero if any fixture differs.
"""
import os
import subprocess
import sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "Tests", "DecoderFixtures", "png")


def read_pnm(data):
    """(magic, width, height, maxval, samples) for a binary P4, P5 or P6
    image; samples are already 8-bit."""
    fields, position = [], 2
    magic = data[:2]
    wanted = 2 if magic == b"P4" else 3
    while len(fields) < wanted:
        while data[position:position + 1].isspace():
            position += 1
        if data[position:position + 1] == b"#":
            position = data.index(b"\n", position)
            continue
        end = position
        while not data[end:end + 1].isspace():
            end += 1
        fields.append(int(data[position:end]))
        position = end
    position += 1  # the single whitespace byte before the raster
    width, height = fields[0], fields[1]
    raster = data[position:]

    if magic == b"P4":
        row_bytes = (width + 7) // 8
        samples = bytearray()
        for y in range(height):
            row = raster[y * row_bytes:(y + 1) * row_bytes]
            # PBM: 1 is black.
            samples += bytes(0 if row[x >> 3] >> (7 - (x & 7)) & 1 else 255 for x in range(width))
        return b"P5", width, height, bytes(samples)

    maxval = fields[2]
    if maxval > 255:
        values = [raster[i] << 8 | raster[i + 1] for i in range(0, len(raster), 2)]
    else:
        values = list(raster)
    if maxval == 65535:
        samples = bytes(v >> 8 for v in values)
    elif 255 % maxval == 0:
        samples = bytes(v * (255 // maxval) for v in values)
    else:
        raise ValueError("unexpected maxval %d" % maxval)
    return magic, width, height, samples


def main():
    names = sorted(name[:-4] for name in os.listdir(ROOT) if name.endswith(".png"))
    failures = 0
    for name in names:
        reference_path = os.path.join(ROOT, name + ".pgm")
        if not os.path.exists(reference_path):
            reference_path = os.path.join(ROOT, name + ".ppm")
        with open(reference_path, "rb") as f:
            magic, width, height, expected = read_pnm(f.read())

        output = subprocess.run(["pngtopnm", os.path.join(ROOT, name + ".png")], capture_output=True, check=True).stdout
        got_magic, got_width, got_height, got = read_pnm(output)
        # pngtopnm writes a palette image whose colors are all gray as PGM.
        if magic == b"P6" and got_magic == b"P5":
            got = bytes(v for v in got for _ in range(3))
        if (got_width, got_height, got) != (width, height, expected):
            failures += 1
            print("MISMATCH %s: libpng gives %dx%d %s" % (name, got_width, got_height, got_magic.decode()))
        else:
            print("ok %s" % name)
    print("%d of %d fixtures match libpng" % (len(names) - failures, len(names)))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
