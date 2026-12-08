"""Hide flat one-colour patches (left where something was cut out of a drawing) under the texture around them.

Usage: python -I fill_patches.py <pillowLibDir> <in.png> <out.png> [--preview <png>] [--detect] [--box x0,y0,x1,y1[,dx,dy]] ...
--detect finds flat patches itself (30x30 cells with almost no variation, grouped, at least 6 cells).
For each patch: pixels close to the patch's own colour are replaced (text or drawing inside it stays), by
  - the low frequencies: the colours around the patch diffused into it (no hard edge, follows gradients),
  - plus the high frequencies (lines, pattern, grain) of a same-size patch next to it: dx,dy if given, else
    the neighbour (left, right, above, below) that is the least flat and closest in colour to the ring;
blended in with a soft mask.
"""
import sys

sys.path.insert(0, sys.argv[1])
from PIL import Image, ImageChops, ImageFilter, ImageStat  # noqa: E402

src_path, out_path = sys.argv[2], sys.argv[3]
args = sys.argv[4:]
preview = args[args.index('--preview') + 1] if '--preview' in args else None
boxes = []
for i, a in enumerate(args):
    if a == '--box':
        v = [int(x) for x in args[i + 1].split(',')]
        boxes.append(v)
im = Image.open(src_path).convert('RGB')
W, H = im.size
g = im.convert('L')
CELL = 30


def flat_cells():
    cells = set()
    for y in range(0, H - CELL + 1, CELL):
        for x in range(0, W - CELL + 1, CELL):
            if ImageStat.Stat(g.crop((x, y, x + CELL, y + CELL))).stddev[0] < 1.6:
                cells.add((x // CELL, y // CELL))
    return cells


cells = flat_cells()
if '--detect' in args:
    seen = set()
    for c in sorted(cells):
        if c in seen:
            continue
        stack, comp = [c], []
        seen.add(c)
        while stack:
            a = stack.pop()
            comp.append(a)
            for d in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                b = (a[0] + d[0], a[1] + d[1])
                if b in cells and b not in seen:
                    seen.add(b)
                    stack.append(b)
        if len(comp) >= 6:
            xs = [p[0] for p in comp]
            ys = [p[1] for p in comp]
            boxes.append([min(xs) * CELL, min(ys) * CELL, (max(xs) + 1) * CELL, (max(ys) + 1) * CELL])


def flatness(box):
    x0, y0, x1, y1 = box
    n = f = 0
    for cy in range(y0 // CELL, (y1 - 1) // CELL + 1):
        for cx in range(x0 // CELL, (x1 - 1) // CELL + 1):
            n += 1
            f += (cx, cy) in cells
    return f / max(1, n)


def mean(box):
    return ImageStat.Stat(im.crop(box)).mean


def ring_mean(box, r=10):
    x0, y0, x1, y1 = box
    parts = [(max(0, x0 - r), max(0, y0 - r), min(W, x1 + r), y0), (max(0, x0 - r), y1, min(W, x1 + r), min(H, y1 + r)),
             (max(0, x0 - r), y0, x0, y1), (x1, y0, min(W, x1 + r), y1)]
    vals = [ImageStat.Stat(im.crop(p)).mean for p in parts if p[2] > p[0] and p[3] > p[1]]
    return [sum(v[i] for v in vals) / len(vals) for i in range(3)] if vals else mean(box)


out = im.copy()
report = []
for b in boxes:
    x0, y0, x1, y1 = b[:4]
    x0, y0, x1, y1 = max(0, x0 - 4), max(0, y0 - 4), min(W, x1 + 4), min(H, y1 + 4)
    w, h = x1 - x0, y1 - y0
    box = (x0, y0, x1, y1)
    # source of the texture
    if len(b) >= 6:
        dx, dy = b[4], b[5]
    else:
        ring = ring_mean(box)
        best = None
        for dx, dy in ((-w - 6, 0), (w + 6, 0), (0, -h - 6), (0, h + 6), (-w // 2 - 6, 0), (w // 2 + 6, 0)):
            s = (x0 + dx, y0 + dy, x1 + dx, y1 + dy)
            if s[0] < 0 or s[1] < 0 or s[2] > W or s[3] > H:
                continue
            m = mean(s)
            score = flatness(s) * 100 + sum(abs(m[i] - ring[i]) for i in range(3)) / 3
            if best is None or score < best[0]:
                best = (score, dx, dy)
        if best is None:
            dx, dy = 0, 0
        else:
            dx, dy = best[1], best[2]
    # what to replace: pixels close to the patch colour
    crop = im.crop(box)
    med = [sorted(c)[len(c) // 2] for c in zip(*list(crop.getdata()))]
    mask = Image.new('L', (w, h), 0)
    mask.putdata([255 if max(abs(p[i] - med[i]) for i in range(3)) < 14 else 0 for p in crop.getdata()])
    mask = mask.filter(ImageFilter.MaxFilter(3))
    # low frequencies: diffuse the surroundings in, at 1/4 scale
    pad = 24
    big = (max(0, x0 - pad), max(0, y0 - pad), min(W, x1 + pad), min(H, y1 + pad))
    reg = im.crop(big)
    known = Image.new('L', reg.size, 255)
    known.paste(mask.point(lambda v: 0 if v else 255), (x0 - big[0], y0 - big[1]))
    small = reg.resize((max(1, reg.width // 4), max(1, reg.height // 4)), Image.BOX)
    ksmall = known.resize(small.size, Image.BOX).point(lambda v: 255 if v > 250 else 0)
    work = small.copy()
    for _ in range(200):
        work = Image.composite(work, work.filter(ImageFilter.GaussianBlur(1.5)), ksmall)
    low = work.resize(reg.size, Image.BILINEAR).filter(ImageFilter.GaussianBlur(2)).crop((x0 - big[0], y0 - big[1], x0 - big[0] + w, y0 - big[1] + h))
    # high frequencies from the source
    srcp = im.crop((x0 + dx, y0 + dy, x1 + dx, y1 + dy))
    high = ImageChops.subtract(srcp, srcp.filter(ImageFilter.GaussianBlur(4)), 1, 128)
    fill = ImageChops.add(low, high, 1, -128)
    soft = mask.filter(ImageFilter.GaussianBlur(2))
    out.paste(Image.composite(fill, crop, soft), box[:2])
    report.append(f'{box} from ({dx},{dy}) replaced {sum(1 for v in mask.getdata() if v)} px')
out.save(out_path)
print('\n'.join(report) or 'no patches')
if preview:
    t = Image.new('RGB', (W * 2 + 10, H), (255, 0, 255))
    t.paste(im, (0, 0))
    t.paste(out, (W + 10, 0))
    t.thumbnail((1600, 1600))
    t.save(preview)
