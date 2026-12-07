#!/usr/bin/env python3
"""Independent pixel check of Lava PNG frames (no PIL: a minimal PNG decoder).
Usage: png_check.py <png> [<png> ...]
A frame must be a 120×30pt panel at 2x (240×60 px) with the capsule at
(0,4)–(240,56) px, radius 26. Reports: size, opaque px, neon share, pixels
with any alpha outside the capsule (beyond a 1px anti-alias band), corners."""
import struct, sys, zlib, math

def decode_png(path):
    data = open(path, 'rb').read()
    assert data[:8] == b'\x89PNG\r\n\x1a\n', 'not a PNG'
    pos, idat, width, height, ctype, bitdepth, interlace = 8, b'', 0, 0, 0, 0, 0
    while pos < len(data):
        length, kind = struct.unpack('>I4s', data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + length]
        if kind == b'IHDR':
            width, height, bitdepth, ctype, _, _, interlace = struct.unpack('>IIBBBBB', body)
        elif kind == b'IDAT':
            idat += body
        elif kind == b'IEND':
            break
        pos += 12 + length
    assert bitdepth == 8 and interlace == 0, 'only 8-bit non-interlaced PNGs are supported'
    channels = {2: 3, 6: 4, 0: 1, 4: 2}[ctype]
    raw = zlib.decompress(idat)
    bpp = channels
    stride = width * bpp
    rows, previous = [], bytearray(stride)
    for y in range(height):
        ftype = raw[y * (stride + 1)]
        line = bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        for i in range(stride):
            a = line[i - bpp] if i >= bpp else 0
            b = previous[i]
            c = previous[i - bpp] if i >= bpp else 0
            if ftype == 1:
                line[i] = (line[i] + a) & 255
            elif ftype == 2:
                line[i] = (line[i] + b) & 255
            elif ftype == 3:
                line[i] = (line[i] + ((a + b) >> 1)) & 255
            elif ftype == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                line[i] = (line[i] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        rows.append(line)
        previous = line
    return width, height, channels, rows

def pixel(rows, ch, x, y):
    i = x * ch
    return rows[y][i], rows[y][i + 1], rows[y][i + 2], (rows[y][i + 3] if ch == 4 else 255)

def capsule_distance(x, y, scale):
    px, py = (x + 0.5) / scale, (y + 0.5) / scale
    cx, cy, r = 60.0, 15.0, 13.0           # capsule (0,2)–(120,28) pt, radius 13
    hw, hh = 60.0 - r, 13.0 - r
    dx, dy = abs(px - cx) - hw, abs(py - cy) - hh
    return math.hypot(max(dx, 0), max(dy, 0)) + min(max(dx, dy), 0) - r

def main(argv):
    ok = True
    for path in argv:
        w, h, ch, rows = decode_png(path)
        scale = w / 120.0
        opaque = neon = outside = anyalpha = 0
        for y in range(h):
            for x in range(w):
                r, g, b, a = pixel(rows, ch, x, y)
                if a == 0:
                    continue
                anyalpha += 1
                if a == 255:
                    opaque += 1
                if a > 200 and b > 150 and b > r + 40:
                    neon += 1
                if capsule_distance(x, y, scale) > 1.0:
                    outside += 1
        corners = [pixel(rows, ch, x, y)[3] for x, y in ((0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1))]
        good = outside == 0 and all(c == 0 for c in corners) and opaque > 0 and neon > 0
        ok &= good
        print(f"{'OK ' if good else 'BAD'} {path.split('/')[-1]}: {w}x{h}px, opaque {opaque} px, neon {neon} px "
              f"({100.0 * neon / opaque:.0f}% of capsule), outside the capsule {outside} px, corner alpha {corners}")
    return 0 if ok else 1

if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
