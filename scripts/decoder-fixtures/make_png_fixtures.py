#!/usr/bin/env python3
"""Writes the PNG decoder fixtures in Tests/DecoderFixtures/png.

Each fixture is a small PNG plus the 8-bit pixels it must decode to, stored
as a binary PPM (color) or PGM (grayscale) of the same name. The PNGs are
written here, byte by byte, so every color type and bit depth can be
covered (no common library writes them all): each row gets a different
filter type in turn, the data is compressed with zlib at several levels and
strategies, and the larger files are split over several IDAT chunks.

The expected pixels come straight from the samples the PNG was built from,
reduced the way ForensicLens (and libpng with png_set_strip_16 and
png_set_strip_alpha) reduces them: 16-bit samples keep their high byte,
1-, 2- and 4-bit gray is scaled to 0...255, palette images expand to RGB,
and alpha is dropped. check_png_fixtures.py confirms independently that
libpng decodes every fixture to the same pixels.

Usage: python3 make_png_fixtures.py   (standard library only)
"""
import os
import random
import struct
import zlib

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "Tests", "DecoderFixtures", "png")

CHANNELS = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}
ADAM7 = [(0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4), (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2)]


def chunk(kind, data):
    body = kind.encode("ascii") + data
    return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)


def pack_row(samples, depth):
    """One row of samples as bytes: big-endian for 16 bits, several to a
    byte (first in the high bits) below 8."""
    if depth == 16:
        return b"".join(struct.pack(">H", s) for s in samples)
    if depth == 8:
        return bytes(samples)
    out, bits, acc = bytearray(), 0, 0
    for s in samples:
        acc = acc << depth | s
        bits += depth
        if bits == 8:
            out.append(acc)
            bits, acc = 0, 0
    if bits:
        out.append(acc << (8 - bits))
    return bytes(out)


def paeth(a, b, c):
    p = a + b - c
    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    return b if pb <= pc else c


def filter_rows(rows, bpp, first_filter):
    """Filters each row with the next filter type in turn, so every type
    meets every position (first row, later rows, short rows)."""
    out = bytearray()
    previous = bytes(len(rows[0])) if rows else b""
    for index, row in enumerate(rows):
        kind = (first_filter + index) % 5
        filtered = bytearray(len(row))
        for i, value in enumerate(row):
            left = row[i - bpp] if i >= bpp else 0
            up = previous[i]
            corner = previous[i - bpp] if i >= bpp else 0
            predictor = [0, left, up, (left + up) >> 1, paeth(left, up, corner)][kind]
            filtered[i] = (value - predictor) & 0xFF
        out.append(kind)
        out += filtered
        previous = row
    return bytes(out)


def image_data(pixels, width, height, color_type, depth, interlaced, first_filter):
    """pixels[y][x] is a tuple of samples; returns the filtered, not yet
    compressed, image data."""
    bpp = max(1, CHANNELS[color_type] * depth // 8)
    passes = ADAM7 if interlaced else [(0, 0, 1, 1)]
    out = b""
    for number, (x0, y0, dx, dy) in enumerate(passes):
        xs, ys = range(x0, width, dx), range(y0, height, dy)
        if not xs or not ys:
            continue
        rows = [pack_row([s for x in xs for s in pixels[y][x]], depth) for y in ys]
        out += filter_rows(rows, bpp, first_filter + number)
    return out


def compress(raw, method):
    if method == "stored":
        return zlib.compress(raw, 0)
    strategies = {"fixed": zlib.Z_FIXED, "huffman": zlib.Z_HUFFMAN_ONLY, "rle": zlib.Z_RLE, "default": zlib.Z_DEFAULT_STRATEGY}
    compressor = zlib.compressobj(9, zlib.DEFLATED, 15, 9, strategies[method])
    return compressor.compress(raw) + compressor.flush()


def reduce(sample, depth):
    if depth == 16:
        return sample >> 8
    if depth < 8:
        return sample * (255 // ((1 << depth) - 1))
    return sample


def expected(pixels, color_type, depth, palette):
    rows = []
    for row in pixels:
        out = []
        for p in row:
            if color_type == 3:
                out += palette[p[0]]
            elif color_type in (0, 4):
                out.append(reduce(p[0], depth))
            else:
                out += [reduce(s, depth) for s in p[:3]]
        rows.append(bytes(out))
    return b"".join(rows)


def samples(width, height, channels, depth, rnd, palette_size=None):
    """Gradients broken up by noise, with the extremes of the range; 16-bit
    samples get arbitrary low bytes so dropping them is checked."""
    top = (palette_size or (1 << depth)) - 1
    pixels = []
    for y in range(height):
        row = []
        for x in range(width):
            p = []
            for c in range(channels):
                if (x + 2 * y + c) % 7 == 0:
                    value = rnd.choice([0, top])
                else:
                    base = (x * (c + 1) * top // max(1, width - 1) + y * top // max(1, height - 1)) % (top + 1)
                    value = max(0, min(top, base + rnd.randint(-top // 6, top // 6)))
                p.append(value)
            row.append(tuple(p))
        pixels.append(row)
    return pixels


def write(name, width, height, color_type, depth, *, interlaced=False, method="default", idat_size=None,
          extra_before=(), extra_after=(), trns=False, seed=0):
    rnd = random.Random(seed or zlib.crc32(name.encode()))
    palette = None
    if color_type == 3:
        size = min(256, 1 << depth) - rnd.randint(0, 1)
        palette = [tuple(rnd.randrange(256) for _ in range(3)) for _ in range(size)]
        pixels = samples(width, height, 1, depth, rnd, palette_size=size)
    else:
        pixels = samples(width, height, CHANNELS[color_type], depth, rnd)

    header = struct.pack(">IIBBBBB", width, height, depth, color_type, 0, 0, 1 if interlaced else 0)
    png = b"\x89PNG\r\n\x1a\n" + chunk("IHDR", header)
    for extra in extra_before:
        png += extra
    if palette:
        png += chunk("PLTE", b"".join(bytes(entry) for entry in palette))
    if trns:
        if color_type == 3:
            png += chunk("tRNS", bytes(rnd.randrange(256) for _ in palette))
        elif color_type == 0:
            png += chunk("tRNS", struct.pack(">H", pixels[0][0][0]))
        elif color_type == 2:
            png += chunk("tRNS", struct.pack(">HHH", *pixels[0][0]))
    stream = compress(image_data(pixels, width, height, color_type, depth, interlaced, rnd.randrange(5)), method)
    size = idat_size or len(stream)
    for start in range(0, len(stream), size):
        png += chunk("IDAT", stream[start:start + size])
    for extra in extra_after:
        png += extra
    png += chunk("IEND", b"")

    os.makedirs(ROOT, exist_ok=True)
    with open(os.path.join(ROOT, name + ".png"), "wb") as f:
        f.write(png)
    gray = color_type in (0, 4)
    with open(os.path.join(ROOT, name + (".pgm" if gray else ".ppm")), "wb") as f:
        f.write(b"%s\n%d %d\n255\n" % (b"P5" if gray else b"P6", width, height))
        f.write(expected(pixels, color_type, depth, palette))


def main():
    for name in os.listdir(ROOT) if os.path.isdir(ROOT) else []:
        os.remove(os.path.join(ROOT, name))

    # Every color type at every bit depth it allows, with odd sizes so rows
    # end partway through a byte.
    for depth in (1, 2, 4, 8, 16):
        write("gray-%d" % depth, 13, 11, 0, depth)
    for depth in (8, 16):
        write("rgb-%d" % depth, 13, 11, 2, depth)
        write("gray-alpha-%d" % depth, 13, 11, 4, depth)
        write("rgba-%d" % depth, 13, 11, 6, depth)
    for depth in (1, 2, 4, 8):
        write("palette-%d" % depth, 13, 11, 3, depth)

    # Adam7, including images too small to fill every pass.
    for depth in (1, 2, 4, 8, 16):
        write("gray-%d-interlaced" % depth, 19, 17, 0, depth, interlaced=True)
    write("rgb-8-interlaced", 19, 17, 2, 8, interlaced=True)
    write("rgb-16-interlaced", 19, 17, 2, 16, interlaced=True)
    write("palette-4-interlaced", 19, 17, 3, 4, interlaced=True)
    write("palette-8-interlaced", 19, 17, 3, 8, interlaced=True)
    write("gray-alpha-8-interlaced", 19, 17, 4, 8, interlaced=True)
    write("rgba-16-interlaced", 19, 17, 6, 16, interlaced=True)
    write("tiny-1x1-interlaced", 1, 1, 2, 8, interlaced=True)
    write("tiny-3x2-interlaced", 3, 2, 0, 4, interlaced=True)
    write("tiny-1x1", 1, 1, 6, 16)

    # Compression and chunk layout.
    write("stored-blocks", 40, 30, 2, 8, method="stored")
    write("fixed-huffman", 40, 30, 2, 8, method="fixed")
    write("huffman-only", 40, 30, 0, 8, method="huffman")
    write("run-length", 40, 30, 6, 8, method="rle")
    write("many-idat-chunks", 40, 30, 2, 16, idat_size=37)
    write("one-byte-idat-chunks", 9, 7, 3, 8, idat_size=1)
    write("transparency-chunks", 13, 11, 3, 4, trns=True)
    write("gray-transparency", 13, 11, 0, 16, trns=True)
    write("rgb-transparency", 13, 11, 2, 8, trns=True)
    write("ancillary-chunks", 13, 11, 2, 8,
          extra_before=[chunk("tEXt", b"Comment\x00written for the decoder tests"), chunk("pHYs", struct.pack(">IIB", 2835, 2835, 1))],
          extra_after=[chunk("tIME", struct.pack(">HBBBBB", 2026, 12, 31, 12, 0, 0))])
    write("wide-rows", 300, 5, 2, 8)
    write("tall-columns", 3, 200, 4, 16, interlaced=True)


if __name__ == "__main__":
    main()
