"""A small baseline JPEG encoder for decoder fixtures Pillow can't write.

Any sampling factors, one scan for all components or one scan per component,
an optional restart interval, an optional Adobe marker and custom component
IDs. Chroma is box-downsampled. Only used to generate test fixtures; the
reference pixels always come from libjpeg-turbo, never from this encoder.
"""
import math

ZIGZAG = [
    0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5,
    12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51,
    58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63,
]
LUMA_Q = [16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55, 14, 13, 16, 24, 40, 57, 69, 56,
          14, 17, 22, 29, 51, 87, 80, 62, 18, 22, 37, 56, 68, 109, 103, 77, 24, 35, 55, 64, 81, 104, 113, 92,
          49, 64, 78, 87, 103, 121, 120, 101, 72, 92, 95, 98, 112, 100, 103, 99]
CHROMA_Q = [17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99, 24, 26, 56, 99, 99, 99, 99, 99,
            47, 66, 99, 99, 99, 99, 99, 99] + [99] * 32
# Standard Huffman tables (T.81 K.3)
DC_L_COUNTS = [0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0]
DC_L_SYMS = list(range(12))
DC_C_COUNTS = [0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0]
DC_C_SYMS = list(range(12))
AC_L_COUNTS = [0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 0x7d]
AC_L_SYMS = [
    0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61, 0x07,
    0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xa1, 0x08, 0x23, 0x42, 0xb1, 0xc1, 0x15, 0x52, 0xd1, 0xf0,
    0x24, 0x33, 0x62, 0x72, 0x82, 0x09, 0x0a, 0x16, 0x17, 0x18, 0x19, 0x1a, 0x25, 0x26, 0x27, 0x28,
    0x29, 0x2a, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49,
    0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69,
    0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89,
    0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa7,
    0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3, 0xc4, 0xc5,
    0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda, 0xe1, 0xe2,
    0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf1, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8,
    0xf9, 0xfa]
AC_C_COUNTS = [0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 0x77]
AC_C_SYMS = [
    0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, 0x51, 0x07, 0x61, 0x71,
    0x13, 0x22, 0x32, 0x81, 0x08, 0x14, 0x42, 0x91, 0xa1, 0xb1, 0xc1, 0x09, 0x23, 0x33, 0x52, 0xf0,
    0x15, 0x62, 0x72, 0xd1, 0x0a, 0x16, 0x24, 0x34, 0xe1, 0x25, 0xf1, 0x17, 0x18, 0x19, 0x1a, 0x26,
    0x27, 0x28, 0x29, 0x2a, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48,
    0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68,
    0x69, 0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87,
    0x88, 0x89, 0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3, 0xa4, 0xa5,
    0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3,
    0xc4, 0xc5, 0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda,
    0xe2, 0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8,
    0xf9, 0xfa]


def codes(counts, syms):
    table = {}
    code = 0
    k = 0
    for length in range(1, 17):
        for _ in range(counts[length - 1]):
            table[syms[k]] = (code, length)
            code += 1
            k += 1
        code <<= 1
    return table


def scaled(q, quality):
    s = 5000 // quality if quality < 50 else 200 - 2 * quality
    return [max(1, min(255, (v * s + 50) // 100)) for v in q]


class Bits:
    def __init__(self):
        self.out = bytearray()
        self.acc = 0
        self.n = 0

    def put(self, code, length):
        for i in range(length - 1, -1, -1):
            self.acc = (self.acc << 1) | ((code >> i) & 1)
            self.n += 1
            if self.n == 8:
                self.out.append(self.acc)
                if self.acc == 0xFF:
                    self.out.append(0)
                self.acc = 0
                self.n = 0

    def flush(self):
        if self.n:
            self.put((1 << (8 - self.n)) - 1, 8 - self.n)


def fdct(block):
    out = [0.0] * 64
    for v in range(8):
        for u in range(8):
            s = 0.0
            for y in range(8):
                for x in range(8):
                    s += block[y * 8 + x] * math.cos((2 * x + 1) * u * math.pi / 16) * math.cos((2 * y + 1) * v * math.pi / 16)
            cu = 1 / math.sqrt(2) if u == 0 else 1
            cv = 1 / math.sqrt(2) if v == 0 else 1
            out[v * 8 + u] = 0.25 * cu * cv * s
    return out


def magnitude(v):
    a = abs(v)
    s = a.bit_length()
    bits = v if v >= 0 else v + (1 << s) - 1
    return s, bits


def encode(planes, width, height, sampling, quality=85, per_component_scans=False, restart=0,
           adobe=None, component_ids=None):
    """planes: list of full-resolution component planes (lists of 0..255), one per component.
    sampling: list of (h, v). Chroma is box-downsampled."""
    nc = len(planes)
    hmax = max(h for h, v in sampling)
    vmax = max(v for h, v in sampling)
    qtabs = [scaled(LUMA_Q, quality), scaled(CHROMA_Q, quality)]
    mcux = (width + 8 * hmax - 1) // (8 * hmax)
    mcuy = (height + 8 * vmax - 1) // (8 * vmax)
    comp = []
    for i, (h, v) in enumerate(sampling):
        fx, fy = hmax // h, vmax // v
        cw = (width * h + hmax - 1) // hmax
        ch = (height * v + vmax - 1) // vmax
        pw, ph = mcux * h * 8, mcuy * v * 8
        plane = [0] * (pw * ph)
        for y in range(ph):
            for x in range(pw):
                sx, sy = min(x, cw - 1), min(y, ch - 1)
                tot = 0
                cnt = 0
                for dy in range(fy):
                    for dx in range(fx):
                        X, Y = min(sx * fx + dx, width - 1), min(sy * fy + dy, height - 1)
                        tot += planes[i][Y * width + X]
                        cnt += 1
                plane[y * pw + x] = tot / cnt
        q = qtabs[0 if i == 0 else 1]
        blocks = {}
        for by in range(ph // 8):
            for bx in range(pw // 8):
                blk = [plane[(by * 8 + y) * pw + bx * 8 + x] - 128 for y in range(8) for x in range(8)]
                d = fdct(blk)
                blocks[(bx, by)] = [int(round(d[ZIGZAG[k]] / q[ZIGZAG[k]])) for k in range(64)]
        comp.append(dict(h=h, v=v, cw=cw, ch=ch, blocks=blocks, q=0 if i == 0 else 1))
    dc = [codes(DC_L_COUNTS, DC_L_SYMS), codes(DC_C_COUNTS, DC_C_SYMS)]
    ac = [codes(AC_L_COUNTS, AC_L_SYMS), codes(AC_C_COUNTS, AC_C_SYMS)]

    def seg(marker, payload):
        return bytes([0xFF, marker, (len(payload) + 2) >> 8, (len(payload) + 2) & 255]) + bytes(payload)

    out = bytearray([0xFF, 0xD8])
    if adobe is not None:
        out += seg(0xEE, b"Adobe" + bytes([0, 100, 0, 0, 0, 0, adobe]))
    for t in range(2):
        out += seg(0xDB, bytes([t]) + bytes(qtabs[t][ZIGZAG[k]] for k in range(64)))
    ids = component_ids or list(range(1, nc + 1))
    sof = bytes([8, height >> 8, height & 255, width >> 8, width & 255, nc])
    for i, c in enumerate(comp):
        sof += bytes([ids[i], (c['h'] << 4) | c['v'], c['q']])
    out += seg(0xC0, sof)
    for tc, tabs in ((0, (DC_L_COUNTS, DC_L_SYMS, DC_C_COUNTS, DC_C_SYMS)), (1, (AC_L_COUNTS, AC_L_SYMS, AC_C_COUNTS, AC_C_SYMS))):
        out += seg(0xC4, bytes([tc << 4 | 0]) + bytes(tabs[0]) + bytes(tabs[1]) + bytes([tc << 4 | 1]) + bytes(tabs[2]) + bytes(tabs[3]))
    if restart:
        out += seg(0xDD, bytes([restart >> 8, restart & 255]))

    def block_bits(bits, c, blk, pred):
        t = 0 if c['q'] == 0 else 1
        diff = blk[0] - pred
        s, b = magnitude(diff)
        bits.put(*dc[t][s])
        if s:
            bits.put(b, s)
        run = 0
        for k in range(1, 64):
            v = blk[k]
            if v == 0:
                run += 1
                continue
            while run > 15:
                bits.put(*ac[t][0xF0])
                run -= 16
            s, b = magnitude(v)
            bits.put(*ac[t][(run << 4) | s])
            bits.put(b, s)
            run = 0
        if run:
            bits.put(*ac[t][0x00])
        return blk[0]

    def scan(indices):
        hdr = bytes([len(indices)])
        for i in indices:
            t = 0 if comp[i]['q'] == 0 else 1
            hdr += bytes([ids[i], (t << 4) | t])
        hdr += bytes([0, 63, 0])
        data = bytearray()
        bits = Bits()
        preds = [0] * nc
        if len(indices) == 1:
            c = comp[indices[0]]
            bw, bh = (c['cw'] + 7) // 8, (c['ch'] + 7) // 8
            units = [[(indices[0], bx, by)] for by in range(bh) for bx in range(bw)]
        else:
            units = []
            for my in range(mcuy):
                for mx in range(mcux):
                    u = []
                    for i in indices:
                        c = comp[i]
                        for v in range(c['v']):
                            for h in range(c['h']):
                                u.append((i, mx * c['h'] + h, my * c['v'] + v))
                    units.append(u)
        rst = 0
        for n, u in enumerate(units):
            if restart and n > 0 and n % restart == 0:
                bits.flush()
                data += bits.out
                bits = Bits()
                data += bytes([0xFF, 0xD0 + rst])
                rst = (rst + 1) % 8
                preds = [0] * nc
            for (i, bx, by) in u:
                preds[i] = block_bits(bits, comp[i], comp[i]['blocks'][(bx, by)], preds[i])
        bits.flush()
        data += bits.out
        return seg(0xDA, hdr) + bytes(data)

    if per_component_scans:
        for i in range(nc):
            out += scan([i])
    else:
        out += scan(list(range(nc)))
    out += bytes([0xFF, 0xD9])
    return bytes(out)


def rgb_to_ycc(r, g, b):
    y = 0.299 * r + 0.587 * g + 0.114 * b
    cb = -0.168736 * r - 0.331264 * g + 0.5 * b + 128
    cr = 0.5 * r - 0.418688 * g - 0.081312 * b + 128
    c = lambda v: max(0, min(255, int(round(v))))
    return c(y), c(cb), c(cr)
