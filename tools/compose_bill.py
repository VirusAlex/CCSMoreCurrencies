"""Turn a drawn or scanned bill into the game's 1024x1024 bill texture + UV layer.

Usage: python -I compose_bill.py <pillowLibDir> <source> <denomination> <outDir> <templateTexture.png> [adjust.json]
                                 [--back <back image>] [--code <currency code>] [--color RRGGBB]
                                 [--uv-front <image>] [--uv-back <image>] [--no-trim] [--rotate-front 90|270]
Writes <outDir>/<code>_<n>.png and <code>_<n>_UV.png (code RUB by default) and prints what it detected.
One source image: the front above the back, any size. It may have a dark outer frame and a dark
separator between the sides; both are detected and trimmed. Without them the image is simply split in half.
With --back the source is the front only and the back comes from its own file (a scan of each side):
plain white or black scanner margins around each side are trimmed (not with --no-trim: drawings).
--rotate-front turns a vertical front (tenge) to lie in the horizontal front zone: 90 counterclockwise
(its top to the left), 270 clockwise; its UV picture is turned the same way.
Each side is stretched to the game's 1010x431 (aspect 2.34; real notes are often closer to 2.0).
The bottom strip comes from bill_edges.py: pack edges in --color (the denomination's palette colour,
tapeColors) or else in the dominant colour of the front, and the game's band mask unchanged. The
<templateTexture.png> argument is no longer used (kept for old command lines).
UV layer: with --uv-front / --uv-back (drawn over the side pictures of --back mode: same size, light on
black) each side is cut and stretched exactly like its colour side; a side without one stays black.
Without them the UV layer is generated: fluorescent fibres and the glowing denomination.
adjust.json (optional) holds per-denomination colour corrections, e.g.
  {"10": {"greenHueShift": -25, "tint": [255, 236, 150], "tintStrength": 0.3}}
greenHueShift rotates green hues (60..170 degrees) by that many degrees (negative = towards yellow);
hueShifts is a list of {"range": [lo, hi], "deg": d} for any hue range (yellow ~50-60, orange ~30);
tint multiplies the image by a colour, blended with the given strength (whites take on the tint);
saturation scales the colourfulness (1 = as drawn); gamma > 1 deepens light tones, white and black stay.
The key "*" holds corrections of every denomination (a denomination's own key adds to them); inside either,
"front" and "back" hold corrections of one side only, e.g.
  {"*": {"front": {"saturation": 1.5, "gamma": 1.45}, "back": {"saturation": 1.15}}}
"""
import json
import math
import os
import random
import sys

sys.path.insert(0, sys.argv[1])
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from PIL import Image, ImageChops, ImageDraw, ImageEnhance, ImageFilter, ImageFont, ImageOps  # noqa: E402
import bill_edges  # noqa: E402

OPTIONS, ARGS = {}, []
_args = iter(sys.argv[1:])
for _a in _args:
    if _a == '--no-trim':
        OPTIONS['no_trim'] = True
    elif _a in ('--back', '--code', '--color', '--uv-front', '--uv-back', '--rotate-front'):
        OPTIONS[_a[2:].replace('-', '_')] = next(_args)
    else:
        ARGS.append(_a)
SRC, N, OUT, TEMPLATE = ARGS[1], int(ARGS[2]), ARGS[3], ARGS[4]
BACK_SRC, CODE = OPTIONS.get('back'), OPTIONS.get('code', 'RUB')
ADJUST = {}
if len(ARGS) > 5 and os.path.exists(ARGS[5]):
    _all = json.load(open(ARGS[5], encoding='utf-8'))
    ADJUST = dict(_all.get('*', {}))  # "*": corrections of every denomination, its own key adds to them
    ADJUST.update(_all.get(str(N), {}))
FRONT = (8, 6, 1018, 437)
BACK = (8, 446, 1018, 877)
STRIP = (0, 878, 1024, 1024)
SIDE = (FRONT[2] - FRONT[0], FRONT[3] - FRONT[1])  # 1010 x 431


def background(img):
    """Background colour = per-channel median of the four 8x8 corner patches."""
    w, h = img.size
    px = []
    for x0, y0 in ((0, 0), (w - 8, 0), (0, h - 8), (w - 8, h - 8)):
        px += list(img.crop((x0, y0, x0 + 8, y0 + 8)).getdata())
    return tuple(sorted(p[i] for p in px)[len(px) // 2] for i in range(3))


def masks(img):
    bg = background(img)
    diff = ImageChops.difference(img, Image.new('RGB', img.size, bg)).convert('L')
    ink = diff.point(lambda v: 255 if v > 12 else 0)                 # anything unlike the background
    dark = img.convert('L').point(lambda v: 255 if v < 110 else 0)  # frame lines, outlines, separators
    print('background', bg)
    return ink, dark


def fraction(mask, box):
    l, t, r, b = box
    if r <= l or b <= t:
        return 0.0
    return mask.crop(box).histogram()[255] / ((r - l) * (b - t))


def bands(idx):
    out = []
    for i in idx:
        if out and i == out[-1][1] + 1:
            out[-1][1] = i
        else:
            out.append([i, i])
    return out


def split_row(ink, dark, w, h):
    """Row between the sides: middle of a white gap, else of a dark separator, else the half."""
    lo, hi = int(h * 0.3), int(h * 0.7)
    white = bands([y for y in range(lo, hi) if fraction(ink, (0, y, w, y + 1)) < 0.02])
    if white:
        g = max(white, key=lambda b: b[1] - b[0])
        return (g[0] + g[1]) // 2, 'white gap %d-%d' % tuple(g)
    sep = bands([y for y in range(lo, hi) if fraction(dark, (0, y, w, y + 1)) > 0.85])
    if sep:
        return (sep[0][0] + sep[-1][1]) // 2, 'dark separator %d-%d' % (sep[0][0], sep[-1][1])
    return h // 2, 'half'


def side_box(ink, dark, region, margin=2, max_trim=20):
    """Bounding box of the drawing in region, minus a dark outline/frame on its edges."""
    box = ink.crop(region).getbbox() or (0, 0, region[2] - region[0], region[3] - region[1])
    l, t, r, b = box[0] + region[0], box[1] + region[1], box[2] + region[0], box[3] + region[1]
    # Within max_trim px of each edge, cut just past the deepest line that is mostly dark
    # (frame lines can be doubled and separated by light anti-aliased rows).
    rows = lambda y: fraction(dark, (l, y, r, y + 1)) > 0.5  # noqa: E731
    cols = lambda x: fraction(dark, (x, t, x + 1, b)) > 0.5  # noqa: E731
    top = [y for y in range(t, min(b, t + max_trim)) if rows(y)]
    bottom = [y for y in range(max(t, b - max_trim), b) if rows(y)]
    t, b = (top[-1] + 1 if top else t), (bottom[0] if bottom else b)
    left = [x for x in range(l, min(r, l + max_trim)) if cols(x)]
    right = [x for x in range(max(l, r - max_trim), r) if cols(x)]
    l, r = (left[-1] + 1 if left else l), (right[0] if right else r)
    return (l + margin, t + margin, r - margin, b - margin)


def split_sides(img):
    w, h = img.size
    ink, dark = masks(img)
    split, how = split_row(ink, dark, w, h)
    front = side_box(ink, dark, (0, 0, w, split))
    back = side_box(ink, dark, (0, split, w, h))
    print(f'source {w}x{h}: split at {split} ({how}); front {front}, back {back}')
    return img.crop(front), img.crop(back)


def trim_margins(img, limit=0.06):
    """Cut plain white or black rows/columns (scanner margins, thin frames) off each edge, at most
    `limit` of the size per edge. A line is plain when 97% of it is within 14 levels of its mean."""
    g = img.convert('L')
    w, h = g.size

    def plain(box):
        hist = g.crop(box).histogram()
        n = sum(hist)
        mean = int(sum(i * v for i, v in enumerate(hist)) / n)
        near = sum(hist[max(0, mean - 14):mean + 15]) / n
        return near > 0.97 and (mean > 228 or mean < 90)
    l, t, r, b = 0, 0, w, h
    if OPTIONS.get('no_trim'):  # drawings made to size: their white or dark edges are part of the design
        return img.crop((l, t, r, b)), (l, t, r, b), (w, h)
    while l < w * limit and plain((l, 0, l + 1, h)):
        l += 1
    while w - r < w * limit and plain((r - 1, 0, r, h)):
        r -= 1
    while t < h * limit and plain((0, t, w, t + 1)):
        t += 1
    while h - b < h * limit and plain((0, b - 1, w, b)):
        b -= 1
    print(f'{w}x{h}: trimmed left {l}, top {t}, right {w - r}, bottom {h - b}')
    return img.crop((l, t, r, b)), (l, t, r, b), (w, h)


def turned(img, side):
    """The front turned by --rotate-front (a vertical front lies sideways in the texture)."""
    angle = int(OPTIONS.get('rotate_front', 0)) if side == 'front' else 0
    return img.rotate(angle, expand=True) if angle else img


def open_rgb(path):
    src = Image.open(path)
    if src.mode in ('RGBA', 'LA', 'P'):
        src = src.convert('RGBA')
        bg = Image.new('RGBA', src.size, (255, 255, 255, 255))
        src = Image.alpha_composite(bg, src)
    return src.convert('RGB')


def dominant_color(img):
    small = img.resize((64, 64)).convert('RGB')
    best = [p for p in small.getdata() if max(p) - min(p) > 40]  # saturated pixels only
    if not best:
        return (90, 90, 90)
    best.sort(key=lambda p: (max(p) - min(p)))
    mid = best[len(best) // 2:]
    return tuple(sum(c[i] for c in mid) // len(mid) for i in range(3))


def hue_shift(img, lo, hi, shift, edge=20):
    """Rotate hues in [lo, hi] degrees by `shift` degrees, fading out over `edge` degrees at both ends."""
    def lut(h):
        deg = h * 360 / 255
        if not lo <= deg <= hi:
            return h
        weight = min(1.0, (deg - lo) / edge, (hi - deg) / edge)
        return int(round((deg + shift * weight) % 360 * 255 / 360)) % 256
    hh, ss, vv = img.convert('HSV').split()
    return Image.merge('HSV', (hh.point([lut(i) for i in range(256)]), ss, vv)).convert('RGB')


def adjust_colors(img, side):
    a = {k: v for k, v in ADJUST.items() if k not in ('front', 'back')}
    a.update(ADJUST.get(side, {}))  # "front" / "back": corrections of that side only
    shifts = list(a.get('hueShifts', []))  # [{"range": [lo, hi], "deg": d}, ...]
    if a.get('greenHueShift'):
        shifts.append({'range': [60, 170], 'deg': a['greenHueShift']})
    for s in shifts:
        img = hue_shift(img, s['range'][0], s['range'][1], float(s['deg']), s.get('edge', 20))
    tint, strength = a.get('tint'), float(a.get('tintStrength', 0))
    if tint and strength:
        img = Image.blend(img, ImageChops.multiply(img, Image.new('RGB', img.size, tuple(tint))), strength)
    # saturation: factor of ImageEnhance.Color; gamma > 1 deepens light tones (pastel grounds the game's light
    # washes out) and keeps pure white and black
    sat, gamma = float(a.get('saturation', 1)), float(a.get('gamma', 1))
    if sat != 1:
        img = ImageEnhance.Color(img).enhance(sat)
    if gamma != 1:
        img = img.point([round(255 * (v / 255) ** gamma) for v in range(256)] * 3)
    if shifts or (tint and strength) or sat != 1 or gamma != 1:
        print(side, 'colour adjustment', a)
    return img


def uv_layer(color):
    uv = Image.new('RGB', (1024, 1024), (0, 0, 0))
    d = ImageDraw.Draw(uv)
    rnd = random.Random(N)
    for box in (FRONT, BACK):  # fluorescent fibres
        for _ in range(70):
            x, y = rnd.uniform(box[0], box[2]), rnd.uniform(box[1], box[3])
            a, ln = rnd.uniform(0, math.tau), rnd.uniform(15, 40)
            d.line([(x, y), (x + ln * math.cos(a), y + ln * math.sin(a))], fill=rnd.choice([(230, 220, 60), (240, 90, 200)]), width=2)
    text, size = str(N), 120
    font = ImageFont.truetype('C:/Windows/Fonts/georgiab.ttf', size)
    if len(text) > 4:  # long numbers: smaller and kept inside the side
        while size > 40 and d.textlength(text, font=font) > 300:
            size -= 4
            font = ImageFont.truetype('C:/Windows/Fonts/georgiab.ttf', size)
    half = d.textlength(text, font=font) / 2
    for x, y in ((893, 343), (744, 752)):  # glowing denomination on both sides
        if len(text) > 4:
            x = min(x, FRONT[2] - 12 - half)
        d.text((x, y), text, font=font, fill=(60, 235, 170), anchor='mm')
    return uv.filter(ImageFilter.GaussianBlur(0.6))


def drawn_uv(cuts):
    """UV layer from the user's UV pictures of each side, cut and stretched like the colour sides."""
    uv = Image.new('RGB', (1024, 1024), (0, 0, 0))
    for side, box in (('front', FRONT), ('back', BACK)):
        path = OPTIONS.get('uv_' + side)
        if not path:
            continue
        if side not in cuts:
            raise SystemExit('--uv-front / --uv-back work with --back (one picture per side)')
        img = turned(open_rgb(path), side)
        crop, size = cuts[side]
        if img.size != size:
            print(f'UV {side}: {img.size[0]}x{img.size[1]} scaled to the colour picture {size[0]}x{size[1]}')
            img = img.resize(size, Image.LANCZOS)
        uv.paste(img.crop(crop).resize(SIDE, Image.LANCZOS), box[:2])
    print('UV layer from', ', '.join(OPTIONS[k] for k in ('uv_front', 'uv_back') if k in OPTIONS))
    return uv


def main():
    cuts = {}
    if BACK_SRC:
        (front, *cuts['front']), (back, *cuts['back']) = (trim_margins(turned(open_rgb(SRC), 'front')),
                                                          trim_margins(open_rgb(BACK_SRC)))
    else:
        front, back = split_sides(open_rgb(SRC))
    front, back = adjust_colors(front, 'front'), adjust_colors(back, 'back')
    color = tuple(int(OPTIONS['color'][i:i + 2], 16) for i in (0, 2, 4)) if 'color' in OPTIONS else dominant_color(front)
    print('strip colour', color, f'aspect front {front.width / front.height:.3f} back {back.width / back.height:.3f} -> game {SIDE[0] / SIDE[1]:.3f}')
    tex = Image.new('RGB', (1024, 1024), (255, 255, 255))
    tex.paste(front.resize(SIDE, Image.LANCZOS), FRONT[:2])
    tex.paste(back.resize(SIDE, Image.LANCZOS), BACK[:2])
    tex.paste(bill_edges.strip(color), STRIP[:2])  # pack edges in the bill's colours, the game's band mask
    os.makedirs(OUT, exist_ok=True)
    tex.save(os.path.join(OUT, f'{CODE}_{N}.png'))
    uv = drawn_uv(cuts) if ('uv_front' in OPTIONS or 'uv_back' in OPTIONS) else uv_layer(color)
    uv.save(os.path.join(OUT, f'{CODE}_{N}_UV.png'))
    print('wrote', os.path.join(OUT, f'{CODE}_{N}.png'), 'and _UV')


if __name__ == '__main__':
    main()
