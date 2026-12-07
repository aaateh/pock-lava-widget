#!/usr/bin/env python3
"""Live check of the Lava widget from a Touch Bar screenshot — numbers only,
the picture is never looked at.

Usage: live_check.py <touchbar-shot.png> <offscreen-dir> [<contrast-dir> ...]
  touchbar-shot.png   `screencapture -x -b shot.png` (Display P3 — converted
                      to sRGB here with the system `sips`)
  offscreen-dir       PNG frames of the widget renderer (`PREVIEW=1 ./build/lavatest`)
  contrast-dir        optional: vertical reference renders (x,y,w,h = 8,8,80,200),
                      e.g. the reconstruction of the original — for contrast

1) locate the 240 × 60 px capsule by its shape: non-black inside the pill,
   black around it (the Touch Bar background is black);
2) analyse the crop with the same metrics as the offscreen frames;
3) correlate the hue distribution of the live fluid with every offscreen
   frame (the live moment is unknown, so the best match counts) and with the
   contrast renders."""
import colorsys, math, os, struct, subprocess, sys, tempfile, zlib
import lava_analyze
from png_check import decode_png

WIDGET_W, WIDGET_H = 240, 60
PILL = (0.0, 4.0, 240.0, 56.0, 26.0)          # x, y, w, h, radius (px at 2x)

def to_srgb(path):
    profile = "/System/Library/ColorSync/Profiles/sRGB Profile.icc"
    out = os.path.join(tempfile.gettempdir(), "lava-live-srgb.png")
    r = subprocess.run(["sips", "-m", profile, path, "--out", out], capture_output=True)
    if r.returncode != 0 or not os.path.exists(out):
        raise SystemExit("sips could not convert the screenshot to sRGB: " + r.stderr.decode(errors="replace"))
    return out

def load_rgb(path):
    w, h, ch, rows = decode_png(path)
    return [[(rows[y][x * ch], rows[y][x * ch + 1], rows[y][x * ch + 2]) for x in range(w)] for y in range(h)]

def inside_pill(x, y):
    rx, ry, rw, rh, r = PILL
    cx, cy = rx + rw / 2, ry + rh / 2
    dx = abs(x + 0.5 - cx) - (rw / 2 - r)
    dy = abs(y + 0.5 - cy) - (rh / 2 - r)
    return math.hypot(max(dx, 0), max(dy, 0)) + min(max(dx, dy), 0) <= r - 0.5

def locate(img, w, h):
    lit = [[sum(img[y][x]) > 12 for x in range(w)] for y in range(h)]
    pill_area = sum(1 for y in range(WIDGET_H) for x in range(WIDGET_W) if inside_pill(x, y))
    best, best_x = -1.0, None
    for x0 in range(0, w - WIDGET_W + 1):
        inside = outside = 0
        for y in range(WIDGET_H):
            for x in range(x0, x0 + WIDGET_W):
                if inside_pill(x - x0, y):
                    inside += lit[y][x]
                else:
                    outside += lit[y][x]
        score = inside / pill_area - outside / (WIDGET_W * WIDGET_H - pill_area)
        if score > best:
            best, best_x = score, x0
    return best_x, best

def fluid_pixels(px, w, h):
    return [(x, y, q[0], q[1], q[2]) for y in range(h) for x in range(w) for q in [px[y][x]] if q[2] >= 150 and max(q[:3]) >= 100]

def hue_histogram(points, bins=36):
    hist = [0] * bins
    for x, y, r, g, b in points:
        hist[int(colorsys.rgb_to_hsv(r / 255, g / 255, b / 255)[0] * bins) % bins] += 1
    total = sum(hist) or 1
    return [v / total for v in hist]

def pearson(a, b):
    ma, mb = sum(a) / len(a), sum(b) / len(b)
    sa = math.sqrt(sum((v - ma) ** 2 for v in a)); sb = math.sqrt(sum((v - mb) ** 2 for v in b))
    return sum((x - ma) * (y - mb) for x, y in zip(a, b)) / (sa * sb) if sa and sb else 0.0

def main(argv):
    shot, offscreen = argv[0], argv[1]
    contrast = argv[2:]
    srgb = to_srgb(shot)
    img = load_rgb(srgb)
    h, w = len(img), len(img[0])
    x0, score = locate(img, w, h)
    print(f"screenshot {w}x{h}px → sRGB; capsule found at x = {x0}…{x0 + WIDGET_W - 1} (shape score {score:.3f}; "
          f"{w - (x0 + WIDGET_W)} px remain to the right edge of the bar)")
    crop = [row[x0:x0 + WIDGET_W] for row in img]
    crop_rgba = [[crop[y][x] + (255,) for x in range(WIDGET_W)] for y in range(WIDGET_H)]
    print("--- live crop, same metrics as the offscreen frames ---")
    lava_analyze.analyse("live", WIDGET_W, WIDGET_H, crop_rgba)
    live = fluid_pixels(crop, WIDGET_W, WIDGET_H)
    live_hist = hue_histogram(live)
    print(f"--- hue distribution of the live fluid ({len(live)} px) vs offscreen frames ---")
    correlations = []
    for name in sorted(os.listdir(offscreen)):
        if not name.endswith(".png"):
            continue
        ow, oh, opx = lava_analyze.load_widget(os.path.join(offscreen, name))
        corr = pearson(live_hist, hue_histogram(fluid_pixels(opx, ow, oh)))
        correlations.append((corr, name))
        print(f"   {name:<22} hue-histogram correlation {corr:+.3f}")
    if correlations:
        best = max(correlations)
        print(f"   best match: {best[1]} ({best[0]:+.3f}); mean {sum(c for c, _ in correlations) / len(correlations):+.3f}")
    for directory in contrast:
        for name in sorted(os.listdir(directory)):
            if not name.startswith("ref-") or not name.endswith(".png"):
                continue
            rw, rh, rpx = lava_analyze.load_ref(os.path.join(directory, name), (8, 8, 80, 200))
            print(f"   contrast {name:<19} (original-style per-blob gradients): hue-histogram correlation {pearson(live_hist, hue_histogram(fluid_pixels(rpx, rw, rh))):+.3f}")
    try:
        os.unlink(srgb)
    except OSError:
        pass
    return 0

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
