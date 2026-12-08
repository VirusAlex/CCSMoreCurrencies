"""The shared colour palette of all currency packs: one key colour per bill (pack band stripe, scanner badge,
the colour the drawings are tinted to).

Usage: python -I palette.py <within> <across> <out.json> [<pillowLibDir> <preview.png>]
Starts from ANCHORS (colours of the real notes) and pushes the colours apart in OKLab until every two bills
of one currency are at least <within> apart and bills of different currencies at least <across>, while
each colour is pulled back to its anchor. Lightness is kept in 0.42-0.76 so the stripe shows on the cream
band. Prints the result, how far each colour moved and the closest pairs; writes {code: {n: hex}} and,
with a Pillow dir, a swatch sheet (paper tint, key colour, band). The palette of 2026-11-16: 0.16 0.09.
FIXED holds the colours already in use (drawings are tinted to them): they do not move, only the new
currencies are placed around them. A new currency: add its anchors and run again.
"""
import itertools
import json
import math
import sys

ANCHORS = {
    'RUB': {5: '4E8A5C', 10: '8A7A3A', 50: '4A8AA8', 100: 'A8783E', 200: '6AAE3E', 500: '8A5A8A',
            1000: '2E8A78', 2000: '2E6EC0', 5000: 'C0503A'},
    'PLN': {10: '8A4A3E', 20: '8A4A8E', 50: '3A62A0', 100: '5A8048', 200: 'B08840', 500: '7A6C62'},
    'AMD': {1000: '3C7E78', 2000: '9C5A66', 5000: 'D0705A', 10000: '74488C', 20000: '62AA7E',
            50000: 'BE9040', 100000: '3A5E9A'},
    'KZT': {200: '4FA090', 500: '5BA8C8', 1000: 'C8925A', 2000: '5CA060', 5000: '9C5240', 10000: '5A70B8',
            20000: '7A3040'},
    # the hryvnia (2026-11-19): hues of the scans (Volodymyr ochre, Yaroslav terracotta, Khmelnytsky steel blue,
    # Mazepa crimson, Franko green, Hrushevsky violet, Shevchenko brick, Lesya Ukrainka mauve, Skovoroda peach,
    # Vernadsky grey violet, the 2000 note blue violet)
    'UAH': {1: 'B8A040', 2: 'B07050', 5: '4A84A8', 10: 'B84858', 20: '5A9A60', 50: '7A5A9A', 100: 'A0604A',
            200: '9A5A8A', 500: 'B88A60', 1000: '6A6A9A', 2000: '5A60A0'},
}
# The palette of 2026-11-16 (RUB, PLN, AMD): fixed, the drawings already follow it.
FIXED = {
    'RUB': {5: '009C6F', 10: '876D08', 50: '7099C4', 100: 'C38A6A', 200: '8BB600', 500: '925C98',
            1000: '00695A', 2000: '086EBB', 5000: 'C53F35'},
    'PLN': {10: '88401E', 20: '9A3382', 50: '4850AA', 100: '3E8133', 200: 'B28000', 500: '7C7482'},
    'AMD': {1000: '3F8074', 2000: '97555D', 5000: 'E56861', 10000: '76399F', 20000: '4FB68B',
            50000: 'CA9D24', 100000: '005585'},
    # 2026-11-16, in use since (20000 wine by hand instead of the computed grey)
    'KZT': {200: '0B98A6', 500: '84B6E7', 1000: 'EF9964', 2000: '759B34', 5000: 'A85400', 10000: '6A6DCD',
            20000: '7B2F4A'},
}
L_MIN, L_MAX = 0.42, 0.76
BAND = 'F6EDBC'


def lin(c):
    c /= 255
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


def gam(c):
    c = min(1, max(0, c))
    return 255 * (12.92 * c if c <= 0.0031308 else 1.055 * c ** (1 / 2.4) - 0.055)


def to_lab(h):
    r, g, b = (lin(int(h[i:i + 2], 16)) for i in (0, 2, 4))
    l = (0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b) ** (1 / 3)
    m = (0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b) ** (1 / 3)
    s = (0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b) ** (1 / 3)
    return [0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s]


def to_rgb(lab):
    L, a, b = lab
    l = (L + 0.3963377774 * a + 0.2158037573 * b) ** 3
    m = (L - 0.1055613458 * a - 0.0638541728 * b) ** 3
    s = (L - 0.0894841775 * a - 1.2914855480 * b) ** 3
    return (4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
            -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
            -0.0041960863 * l - 0.7034186147 * m + 1.7076127010 * s)


def hexc(lab):
    return ''.join('%02X' % round(gam(c)) for c in to_rgb(lab))


def tint(h, L=0.93, k=0.30):
    """Light paper tint of a key colour (same hue, 30% of its chroma)."""
    lab = to_lab(h)
    return hexc([L, lab[1] * k, lab[2] * k])


def clamp(lab):
    lab[0] = min(L_MAX, max(L_MIN, lab[0]))
    for _ in range(30):  # pull chroma in until the colour is inside sRGB
        if all(-0.001 <= c <= 1.001 for c in to_rgb(lab)):
            break
        lab[1] *= 0.97
        lab[2] *= 0.97
    return lab


def spread(within, across):
    keys = [(c, n) for c in ANCHORS for n in ANCHORS[c]]
    anchor = {k: to_lab(ANCHORS[k[0]][k[1]]) for k in keys}
    pos = {k: list(v) for k, v in anchor.items()}
    fixed = {(c, n) for c in FIXED for n in FIXED[c]}
    for k in fixed:
        pos[k] = to_lab(FIXED[k[0]][k[1]])
    for _ in range(4000):
        force = {k: [0.0, 0.0, 0.0] for k in keys}
        for p, q in itertools.combinations(keys, 2):
            need = within if p[0] == q[0] else across
            d = math.dist(pos[p], pos[q])
            if d < need:
                if p in fixed and q in fixed:
                    continue
                push = (need - d) / (1 if p in fixed or q in fixed else 2) + 1e-4
                v = [(pos[p][i] - pos[q][i]) / (d or 1e-6) for i in range(3)]
                for i in range(3):
                    force[p][i] += v[i] * push
                    force[q][i] -= v[i] * push
        for k in keys:
            if k in fixed:
                continue
            for i in range(3):
                pos[k][i] += 0.5 * force[k][i] + 0.02 * (anchor[k][i] - pos[k][i])
            clamp(pos[k])
    return keys, anchor, pos


def preview(pal, lib, out):
    sys.path.insert(0, lib)
    from PIL import Image, ImageDraw, ImageFont
    rgb = lambda h: tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))  # noqa: E731
    W, H, PAD = 150, 150, 10
    order = list(pal)
    cols = max(len(pal[c]) for c in order)
    img = Image.new('RGB', (PAD + cols * (W + PAD) + 60, PAD + len(order) * (H + 40 + PAD)), (34, 36, 44))
    d = ImageDraw.Draw(img)
    f = ImageFont.truetype('C:/Windows/Fonts/arialbd.ttf', 22)
    fs = ImageFont.truetype('C:/Windows/Fonts/arial.ttf', 15)
    for r, c in enumerate(order):
        y = PAD + r * (H + 40 + PAD)
        d.text((PAD, y + H / 2), c, font=f, fill=(255, 255, 255), anchor='lm')
        for i, (n, h) in enumerate(sorted(pal[c].items(), key=lambda kv: int(kv[0]))):
            x = 60 + i * (W + PAD)
            d.rectangle((x, y, x + W, y + H), fill=rgb(tint(h)))            # paper
            d.rectangle((x + 12, y + 12, x + W - 12, y + 80), fill=rgb(h))  # key colour
            d.text((x + W / 2, y + 46), str(n), font=f, fill=(255, 255, 255), anchor='mm')
            d.rectangle((x, y + 98, x + W, y + 128), fill=rgb(BAND))        # band
            d.rectangle((x, y + 106, x + W, y + 120), fill=rgb(h))          # band stripe
            d.text((x + W / 2, y + H + 14), '#' + h, font=fs, fill=(220, 220, 220), anchor='mm')
    img.save(out)
    print('preview', out)


def main():
    within, across, out = float(sys.argv[1]), float(sys.argv[2]), sys.argv[3]
    keys, anchor, pos = spread(within, across)
    pairs = list(itertools.combinations(keys, 2))
    print('min within %.3f, min across %.3f' % (
        min(math.dist(pos[p], pos[q]) for p, q in pairs if p[0] == q[0]),
        min(math.dist(pos[p], pos[q]) for p, q in pairs if p[0] != q[0])))
    pal = {}
    for k in keys:
        pal.setdefault(k[0], {})[str(k[1])] = hexc(pos[k])
        print(k[0], k[1], ANCHORS[k[0]][k[1]], 'to', hexc(pos[k]), 'moved %.3f' % math.dist(pos[k], anchor[k]),
              'paper', tint(hexc(pos[k])))
    for d, p, q in sorted((math.dist(pos[p], pos[q]), p, q) for p, q in pairs)[:6]:
        print('  closest %.3f %s %s' % (d, p, q))
    json.dump(pal, open(out, 'w'), indent=1)
    if len(sys.argv) > 5:
        preview(pal, sys.argv[4], sys.argv[5])


if __name__ == '__main__':
    main()
