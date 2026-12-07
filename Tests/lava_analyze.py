#!/usr/bin/env python3
"""Numeric analysis of the fluid in lava frames — nothing is looked at, only
measured (the pictures are never opened in a chat).

Usage:
  lava_analyze.py --frame <png> [...]            widget frames: 120 × 30pt panel at 2x
  lava_analyze.py --ref <x,y,w,h> <png> [...]    reference: a VERTICAL 80 × 200 CSS px
                                                vial rendered at 2x; x,y,w,h = vial
                                                rect in CSS px. It is rotated 90°
                                                clockwise in memory, so the bottom
                                                end is on the LEFT, like the widget
                                                (bottom pool → left end, top → right).

Per image it prints: fluid size; hue; which way the colour changes along the
long axis (x) and across it (y); steps in the per-column colour profile;
hard colour seams between neighbouring fluid pixels; and for every blob that
is not a pool: area, mean colour, left/right and top/bottom colour difference
and the direction of its cyan→blue gradient.

"blueness" m = B − G: cyan #00ffcc → −51, blue #0066ff → +153; it still grows
along cyan→blue after a hue-rotate, so it tracks the gradient direction."""
import colorsys, math, sys
from png_check import decode_png

def load_widget(path):
    w, h, ch, rows = decode_png(path)
    px = [[None] * w for _ in range(h)]
    for y in range(h):
        for x in range(w):
            i = x * ch
            px[y][x] = (rows[y][i], rows[y][i + 1], rows[y][i + 2], rows[y][i + 3] if ch == 4 else 255)
    return w, h, px

def load_ref(path, rect):
    x0, y0, rw, rh = rect
    w, h, ch, rows = decode_png(path)
    W, H = rh * 2, rw * 2                       # after the turn: height becomes width
    px = [[None] * W for _ in range(H)]
    for yy in range(rh * 2):
        for xx in range(rw * 2):
            ox, oy = x0 * 2 + xx, y0 * 2 + yy
            if ox >= w or oy >= h:
                continue
            i = ox * ch
            px[xx][rh * 2 - 1 - yy] = (rows[oy][i], rows[oy][i + 1], rows[oy][i + 2], rows[oy][i + 3] if ch == 4 else 255)
    return W, H, px

def pearson(a, b):
    n = len(a)
    if n < 3:
        return 0.0
    ma, mb = sum(a) / n, sum(b) / n
    sa = math.sqrt(sum((v - ma) ** 2 for v in a))
    sb = math.sqrt(sum((v - mb) ** 2 for v in b))
    if sa == 0 or sb == 0:
        return 0.0
    return sum((x - ma) * (y - mb) for x, y in zip(a, b)) / (sa * sb)

def analyse(name, w, h, px):
    fluid = [[False] * w for _ in range(h)]
    pts = []
    for y in range(h):
        for x in range(w):
            r, g, b, a = px[y][x]
            if a >= 250 and b >= 150 and max(r, g, b) >= 100:
                fluid[y][x] = True
                pts.append((x, y, r, g, b))
    if len(pts) < 20:
        print(f"[{name}] fluid: {len(pts)} px — nothing to analyse")
        return
    sx = sy = violet = cyan = 0
    for x, y, r, g, b in pts:
        hue = colorsys.rgb_to_hsv(r / 255, g / 255, b / 255)[0] * 2 * math.pi
        sx += math.cos(hue); sy += math.sin(hue)
        violet += r > g + 20
        cyan += g >= 200 and r < 40
    xs = [p[0] for p in pts]; ys = [p[1] for p in pts]
    gs = [p[3] for p in pts]; ms = [p[4] - p[3] for p in pts]
    print(f"[{name}] {w}x{h}px, fluid {len(pts)} px | mean hue {math.degrees(math.atan2(sy, sx)) % 360:.0f}°, "
          f"cyan share {100 * cyan / len(pts):.0f}%, violet share {100 * violet / len(pts):.0f}%")
    print(f"   colour vs position: corr(x, blueness) = {pearson(xs, ms):+.2f}, corr(y, blueness) = {pearson(ys, ms):+.2f} "
          f"(long axis = x; + = cyan→blue going right)")

    # per-column profile of the green channel over the fluid
    col = {}
    for x, y, r, g, b in pts:
        col.setdefault(x, []).append(g)
    cols = sorted(x for x in col if len(col[x]) >= 4)
    steps = [abs(sum(col[b]) / len(col[b]) - sum(col[a]) / len(col[a])) for a, b in zip(cols, cols[1:]) if b == a + 1]
    signs = [math.copysign(1, sum(col[b]) / len(col[b]) - sum(col[a]) / len(col[a]))
             for a, b in zip(cols, cols[1:]) if b == a + 1
             and abs(sum(col[b]) / len(col[b]) - sum(col[a]) / len(col[a])) > 8]
    turns = sum(1 for a, b in zip(signs, signs[1:]) if a != b)
    print(f"   column profile: {len(steps)} adjacent column pairs, max |ΔG| {max(steps) if steps else 0:.0f}, "
          f"|ΔG| > 20 in {sum(1 for s in steps if s > 20)} of them, direction turns {turns}")

    # Same profile over INTERIOR pixels only (fluid 2 px above and below):
    # blob rims sit under the inset shadows, so they would add noise.
    inner = {}
    for x, y, r, g, b in pts:
        if 2 <= y < h - 2 and all(fluid[y + d][x] for d in (-2, -1, 1, 2)):
            inner.setdefault(x, []).append(g)
    cols = sorted(x for x in inner if len(inner[x]) >= 4)
    deltas = [sum(inner[b]) / len(inner[b]) - sum(inner[a]) / len(inner[a]) for a, b in zip(cols, cols[1:]) if b == a + 1]
    if deltas:
        rises = sum(1 for d in deltas if d > 0)
        print(f"   interior column profile: {len(deltas)} pairs, max |ΔG| {max(abs(d) for d in deltas):.1f}, "
              f"rising {rises} / falling {len(deltas) - rises} (green should grow to the right), "
              f"sign changes {sum(1 for a, b in zip(deltas, deltas[1:]) if a * b < 0)}")

    # seams between neighbouring fluid pixels
    def seams(dx, dy):
        jumps = []
        for x, y, r, g, b in pts:
            xn, yn = x + dx, y + dy
            if 0 <= xn < w and 0 <= yn < h and fluid[yn][xn]:
                r2, g2, b2, _ = px[yn][xn]
                jumps.append(abs(r2 - r) + abs(g2 - g) + abs(b2 - b))
        return jumps
    for label, (dx, dy) in (("horizontal", (1, 0)), ("vertical", (0, 1))):
        j = seams(dx, dy)
        j.sort()
        print(f"   seams {label}: {len(j)} pairs, jump ≥ 60: {sum(1 for v in j if v >= 60)}, "
              f"≥ 120: {sum(1 for v in j if v >= 120)}, max {j[-1] if j else 0}, median {j[len(j) // 2] if j else 0}, "
              f"density ≥ 120 per 1000 pairs: {1000 * sum(1 for v in j if v >= 120) / max(1, len(j)):.1f}")

    # STRAIGHT seams: 6+ neighbouring pixels in a row/column with a jump ≥ 60 —
    # the signature of hard edges between rectangular colour patches (a
    # colour discontinuity that follows a blob boundary is curved, not straight).
    def straight(dx, dy):
        runs, longest = 0, 0
        for x, y, r, g, b in pts:
            if dx and x > 0 and fluid[y][x - 1]:
                continue                        # count a horizontal run from its first pixel only
            if dy and y > 0 and fluid[y - 1][x]:
                continue
            length, cx, cy = 0, x, y
            while True:
                nx, ny = cx + dx, cy + dy
                if not (0 <= nx < w and 0 <= ny < h and fluid[ny][nx]):
                    break
                r2, g2, b2, _ = px[ny][nx]
                if abs(r2 - r) + abs(g2 - g) + abs(b2 - b) < 60:
                    break
                length += 1
                cx, cy, (r, g, b) = nx, ny, px[ny][nx][:3]
            if length >= 6:
                runs += 1
                longest = max(longest, length)
        return runs, longest
    print("   straight seams (≥ 6 px in a line with jump ≥ 60): "
          f"horizontal {straight(1, 0)[0]} (longest {straight(1, 0)[1]}), vertical {straight(0, 1)[0]} (longest {straight(0, 1)[1]})")

    # blobs = connected components that are not the pools at the two ends
    seen = [[False] * w for _ in range(h)]
    blobs = []
    for x0, y0, *_ in pts:
        if seen[y0][x0]:
            continue
        stack, comp = [(x0, y0)], []
        seen[y0][x0] = True
        while stack:
            x, y = stack.pop()
            comp.append((x, y) + px[y][x][:3])
            for xn, yn in ((x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)):
                if 0 <= xn < w and 0 <= yn < h and fluid[yn][xn] and not seen[yn][xn]:
                    seen[yn][xn] = True
                    stack.append((xn, yn))
        minx = min(c[0] for c in comp); maxx = max(c[0] for c in comp)
        if len(comp) >= 40 and minx > w * 0.12 and maxx < w * 0.88:
            blobs.append(comp)
    print(f"   blobs away from the pools: {len(blobs)}")
    for index, comp in enumerate(sorted(blobs, key=lambda c: sum(p[0] for p in c) / len(c))):
        n = len(comp)
        cx = sum(p[0] for p in comp) / n; cy = sum(p[1] for p in comp) / n
        mean = [sum(p[2 + k] for p in comp) / n for k in range(3)]
        xs2 = [p[0] - cx for p in comp]; ys2 = [p[1] - cy for p in comp]
        m = [p[4] - p[3] for p in comp]
        sxx = sum(v * v for v in xs2); syy = sum(v * v for v in ys2); sxy = sum(a * b for a, b in zip(xs2, ys2))
        smx = sum(a * v for a, v in zip(xs2, m)); smy = sum(a * v for a, v in zip(ys2, m))
        det = sxx * syy - sxy * sxy
        if det:
            gx = (smx * syy - smy * sxy) / det; gy = (smy * sxx - smx * sxy) / det
        else:
            gx = gy = 0.0
        angle = math.degrees(math.atan2(gy, gx))
        left = [p for p in comp if p[0] < cx - (maxx - minx) / 6]
        right = [p for p in comp if p[0] > cx + (maxx - minx) / 6]
        top = [p for p in comp if p[1] < cy - 2]
        bottom = [p for p in comp if p[1] > cy + 2]
        avg = lambda c, k: (sum(p[k] for p in c) / len(c)) if c else float('nan')
        print(f"     #{index + 1}: area {n} px, centre ({cx:.0f},{cy:.0f}), mean ({mean[0]:.0f},{mean[1]:.0f},{mean[2]:.0f}), "
              f"ΔG right−left {avg(right, 3) - avg(left, 3):+.0f}, top−bottom {avg(top, 3) - avg(bottom, 3):+.0f}, "
              f"cyan→blue direction {angle:.0f}° at {math.hypot(gx, gy):.1f}/px (0° = right, 90° = down)")

def main(argv):
    if argv and argv[0] == "--ref":
        rect = [int(float(v)) for v in argv[1].split(",")]
        for path in argv[2:]:
            analyse(path.split("/")[-1], *load_ref(path, rect))
        return 0
    if argv and argv[0] == "--frame":
        rest = argv[1:]
    else:
        rest = argv
    for path in rest:
        analyse(path.split("/")[-1], *load_widget(path))
    return 0

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
