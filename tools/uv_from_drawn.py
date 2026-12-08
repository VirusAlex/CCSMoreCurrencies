"""Build the UV pictures of drawn bills: glowing numerals cut from the printed ones, the drawn UV strip moved
off the numerals, the drawn fibres kept.

Usage: python -I uv_from_drawn.py <pillowLibDir> <srcDir> <outDir> <uv_spec.json> [previewPng]
srcDir holds <side>.png (colour, e.g. 2000a.png) and <side>_UV.png (UV drawn without numerals: a vertical
strip and fibres on black). Writes <outDir>/<side>_UV.png, the same size.
uv_spec.json: {"colors": {"2000": [r, g, b]}, "sides": {"2000a": {"numerals": [[x0, y0, x1, y1], ...],
"strip": "auto" | [x0, yTop, x1]}}}. Each box holds one printed numeral and may have a 5th element
{"dark": 30, "close": 7, "color": 95, "repeat": [x0, x1, dx]}: how much darker than the background the
ink is, the closing size that joins hatching or a pattern inside the digits, how far the ink may vary in
colour, and for a last digit that runs into a picture a copy of its twin digit at x0..x1 moved by the
digit pitch dx. The numeral's pixels are the ones that differ from the box's background (its border) in
colour and are darker, cleaned up and closed so the hatching inside the digits glows as one shape.
'auto' puts the strip at the nearest place where it crosses no numeral box and no box of "avoid". A side with an empty
numeral list keeps only the strip and fibres (numerals on busy striped backgrounds mask badly).
"""
import json
import os
import sys

if __name__ == '__main__':
    sys.path.insert(0, sys.argv[1])
from PIL import Image, ImageChops, ImageDraw, ImageEnhance, ImageFilter  # noqa: E402



def numeral_mask(img, box, dark=30, close=7, spread=95):
    """L-mode mask (0/255) of the printed numeral inside box."""
    crop = img.crop(tuple(box[:4]))
    w, h = crop.size
    px = list(crop.getdata())
    ring = [px[y * w + x] for y in range(h) for x in (0, 1, 2, w - 3, w - 2, w - 1)]
    ring += [px[y * w + x] for x in range(w) for y in (0, 1, 2, h - 3, h - 2, h - 1)]
    bg = tuple(sorted(c[i] for c in ring)[len(ring) // 2] for i in range(3))
    lum = lambda c: 0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2]  # noqa: E731
    bg_l = lum(bg)
    cand = [i for i, c in enumerate(px)
            if sum((c[k] - bg[k]) ** 2 for k in range(3)) > 55 ** 2 and lum(c) < bg_l - dark]
    if not cand:
        return Image.new('L', crop.size, 0)
    # the numeral's own ink colour: drop candidates of a clearly different colour (pictures behind)
    ink = tuple(sorted(px[i][k] for i in cand)[len(cand) // 2] for k in range(3))
    keep = set(i for i in cand if sum((px[i][k] - ink[k]) ** 2 for k in range(3)) < spread ** 2)
    mask = Image.new('L', crop.size, 0)
    mask.putdata([255 if i in keep else 0 for i in range(w * h)])
    mask = mask.filter(ImageFilter.MinFilter(3)).filter(ImageFilter.MaxFilter(3))  # specks away
    if close >= 3:
        mask = mask.filter(ImageFilter.MaxFilter(close)).filter(ImageFilter.MinFilter(close))  # hatching closed
    return mask


def glow(mask, color):
    core = mask
    halo = mask.filter(ImageFilter.MaxFilter(5)).filter(ImageFilter.GaussianBlur(5))
    halo = halo.point(lambda v: int(v * 0.65))
    level = ImageChops.lighter(core.filter(ImageFilter.GaussianBlur(0.8)), halo)
    out = Image.new('RGB', mask.size, (0, 0, 0))
    out.paste(Image.new('RGB', mask.size, tuple(color)), (0, 0), level)
    return out


def strip_band(uv):
    """Columns of the drawn strip: bright in most rows."""
    g = uv.convert('L')
    w, h = g.size
    rows = range(0, h, 10)
    core = [x for x in range(w) if sum(1 for y in rows if g.getpixel((x, y)) > 60) > 0.6 * len(rows)]
    if not core:
        return None
    # widen to the strip's faint edges (thin dashed borders) next to the bright core
    faint = lambda x: sum(1 for y in rows if g.getpixel((x, y)) > 20) > 0.25 * len(rows)  # noqa: E731
    x0, x1 = core[0], core[-1]
    while x0 > 0 and (faint(x0 - 1) or any(faint(x0 - k) for k in range(2, 12) if x0 - k >= 0)):
        x0 -= 1
    while x1 < w - 1 and (faint(x1 + 1) or any(faint(x1 + k) for k in range(2, 12) if x1 + k < w)):
        x1 += 1
    return x0, x1 + 1


def place_strip(width, x_now, boxes, img_w):
    boxes = [b[:4] for b in boxes]
    best = None
    for x in range(40, img_w - 40 - width, 5):
        cost = sum(max(0, min(x + width, b[2] + 25) - max(x, b[0] - 25)) for b in boxes)
        key = (cost, abs(x - x_now))
        if best is None or key < best[0]:
            best = (key, x)
    return best[1]


def main():
    global SPEC
    src, out_dir = sys.argv[2], sys.argv[3]
    SPEC = json.load(open(sys.argv[4], encoding='utf-8'))
    preview = sys.argv[5] if len(sys.argv) > 5 else None
    os.makedirs(out_dir, exist_ok=True)
    previews = []
    for side, cfg in SPEC['sides'].items():
        denom = side.rstrip('ab')
        img = Image.open(os.path.join(src, side + '.png')).convert('RGB')
        uv_in = Image.open(os.path.join(src, side + '_UV.png')).convert('RGB')
        uv = uv_in.copy()
        band = strip_band(uv_in)
        if band:
            x0, x1 = max(0, band[0] - 3), min(uv.width, band[1] + 3)
            strip = uv_in.crop((x0, 0, x1, uv.height))
            ImageDraw.Draw(uv).rectangle((x0, 0, x1 - 1, uv.height), fill=(0, 0, 0))
            where = cfg.get('strip', 'auto')
            if where == 'auto':
                nx, top = place_strip(x1 - x0, x0, cfg['numerals'] + cfg.get('avoid', []), uv.width), 0
            else:
                nx, top = where[0], where[1]
            if top:
                ImageDraw.Draw(strip).rectangle((0, 0, strip.width, top), fill=(0, 0, 0))
            layer = Image.new('RGB', uv.size, (0, 0, 0))
            layer.paste(strip, (nx, 0))
            uv = ImageChops.lighter(uv, layer)
            moved = f'strip {x0}-{x1} to {nx}-{nx + x1 - x0}' + (f' below y {top}' if top else '')
        else:
            moved = 'no strip found'
        for box in cfg['numerals']:
            opts = box[4] if len(box) > 4 else {}
            m = numeral_mask(img, box, opts.get('dark', 30), opts.get('close', 7), opts.get('color', 95))
            if 'repeat' in opts:  # a digit hidden by a picture: copy its twin by the digit pitch
                sx0, sx1, dx = opts['repeat']
                bx = box[0]
                twin = m.crop((sx0 - bx, 0, sx1 - bx, m.height))
                ImageDraw.Draw(m).rectangle((sx0 + dx - bx, 0, m.width, m.height), fill=0)
                m.paste(twin, (sx0 + dx - bx, 0))
            g = Image.new('RGB', uv.size, (0, 0, 0))
            g.paste(glow(m, SPEC['colors'][denom]), tuple(box[:2]))
            uv = ImageChops.lighter(uv, g)
        uv.save(os.path.join(out_dir, side + '_UV.png'))
        print(side, moved, f'{len(cfg["numerals"])} numerals')
        if preview:
            p = ImageChops.screen(ImageEnhance.Brightness(img).enhance(0.35), uv)
            p.thumbnail((585, 250))  # portrait sides (tenge fronts) keep their shape
            previews.append(p)
    if preview:
        sheet = Image.new('RGB', (590 * 2, 255 * ((len(previews) + 1) // 2)), (255, 0, 255))
        for i, p in enumerate(previews):
            sheet.paste(p, ((i % 2) * 590, (i // 2) * 255))
        sheet.save(preview)
        print('preview', preview)


if __name__ == '__main__':
    main()
