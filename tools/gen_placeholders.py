"""Generate placeholder bill textures for the new currency (original designs, game UV layout).

Usage: python -I gen_placeholders.py <pillowLibDir> <templateTexture.png> <outDir> <placeholders.json> [previewPng]
Writes <CODE>_<n>.png (base colour) and <CODE>_<n>_UV.png (ultraviolet layer) for every denomination of
placeholders.json: {"code": "PLN", "sign": "zł", "word": "ZŁOTYCH", "line": "...", "back": "...",
"colors": {"10": [r, g, b], ...}} (the texts are printed on the test bills).
Layout (1024x1024, same as every in-game bill): front x8-1017/y6-436, back x8-1017/y446-876,
stack-edge strips y884-1017 (bill_edges.py: edges in the bill's colour, the game's band mask unchanged;
the <templateTexture.png> argument is no longer used).
"""
import json
import math
import os
import random
import sys

sys.path.insert(0, sys.argv[1])
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont, ImageOps  # noqa: E402
import bill_edges  # noqa: E402

TEMPLATE, OUT = sys.argv[2], sys.argv[3]
SPEC = json.load(open(sys.argv[4], encoding='utf-8'))
PREVIEW = sys.argv[5] if len(sys.argv) > 5 else None
CODE, SIGN, WORD = SPEC['code'], SPEC['sign'], SPEC['word']
FRONT = (8, 6, 1018, 437)
BACK = (8, 446, 1018, 877)
STRIP = (0, 878, 1024, 1024)
DENOMS = {int(n): tuple(c) for n, c in SPEC['colors'].items()}
FONT_DIR = 'C:/Windows/Fonts/'


def font(name, size):
    return ImageFont.truetype(FONT_DIR + name, size)


def mix(c, t, k):
    return tuple(int(a + (b - a) * k) for a, b in zip(c, t))


def guilloche(draw, box, color, seed, lines=9, amp=18, width=2):
    l, t, r, b = box
    rnd = random.Random(seed)
    for i in range(lines):
        y0 = t + (b - t) * (i + 1) / (lines + 1)
        f1, f2 = rnd.uniform(0.010, 0.022), rnd.uniform(0.031, 0.052)
        ph = rnd.uniform(0, math.tau)
        pts = [(x, y0 + amp * math.sin(x * f1 + ph) + amp * 0.45 * math.sin(x * f2 + ph * 2)) for x in range(l, r, 3)]
        draw.line(pts, fill=color, width=width)


def rosette(draw, cx, cy, radius, color, petals=14, width=2):
    for k in range(petals):
        a0 = math.tau * k / petals
        pts = []
        for s in range(0, 361, 6):
            a = math.radians(s)
            rr = radius * (0.55 + 0.45 * math.cos(3 * a))
            pts.append((cx + rr * math.cos(a + a0), cy + rr * math.sin(a + a0) * 0.9))
        draw.line(pts, fill=color, width=width)


def text_center(draw, xy, txt, fnt, fill, **kw):
    draw.text(xy, txt, font=fnt, fill=fill, anchor='mm', **kw)


def side(n, color, back):
    w, h = FRONT[2] - FRONT[0], FRONT[3] - FRONT[1]
    paper = mix(color, (246, 242, 230), 0.82)
    img = Image.new('RGB', (w, h), paper)
    d = ImageDraw.Draw(img)
    # soft tinted band and background patterns
    for x in range(w):
        k = 0.5 + 0.5 * math.sin(x / w * math.pi * (1.5 if back else 1.0) + (1.0 if back else 0.0))
        d.line([(x, 0), (x, h)], fill=mix(paper, mix(color, (255, 255, 255), 0.45), 0.35 * k))
    guilloche(d, (0, 0, w, h), mix(color, paper, 0.55), seed=n * (7 if back else 3), lines=12, amp=14, width=1)
    # frame
    d.rectangle((10, 10, w - 11, h - 11), outline=mix(color, (0, 0, 0), 0.25), width=4)
    d.rectangle((22, 22, w - 23, h - 23), outline=mix(color, paper, 0.3), width=2)
    num = str(n)
    big = font('georgiab.ttf', {1: 190, 2: 190, 3: 190, 4: 132, 5: 104}.get(len(num), 86))
    dark = mix(color, (0, 0, 0), 0.45)
    if not back:
        rosette(d, 640, h // 2, 150, mix(color, paper, 0.25), petals=16, width=2)
        d.ellipse((640 - 92, h // 2 - 92, 640 + 92, h // 2 + 92), fill=mix(color, paper, 0.65), outline=dark, width=4)
        text_center(d, (640, h // 2 + 6), SIGN, font('arialbd.ttf', 130 if len(SIGN) == 1 else 92), dark)
        text_center(d, (205, 150), num, big, dark)
        text_center(d, (205, 300), WORD, font('arialbd.ttf', 46), dark)
        text_center(d, (900, 70), num, font('georgiab.ttf', 64 if len(num) <= 4 else 44), dark)
        text_center(d, (900, 380), SIGN, font('arialbd.ttf', 64 if len(SIGN) == 1 else 44), dark)
        text_center(d, (640, 30), SPEC['line'], font('arial.ttf', 20), dark)
        d.rectangle((860, 120, 940, 330), fill=mix(color, paper, 0.4), outline=dark, width=2)  # "window"
        text_center(d, (900, 225), num, font('arialbd.ttf', 34 if len(num) <= 4 else 22), paper)
    else:
        guilloche(d, (40, 40, w - 40, h - 40), mix(color, (0, 0, 0), 0.1), seed=n * 11, lines=4, amp=40, width=3)
        text_center(d, (760, 170), num, big, dark)
        text_center(d, (760, 320), f'{num} {WORD}', font('arialbd.ttf', 50), dark)
        rosette(d, 250, h // 2, 140, mix(color, paper, 0.2), petals=12, width=3)
        text_center(d, (250, h // 2), CODE, font('arialbd.ttf', 60), dark)
        text_center(d, (90 if len(num) <= 4 else 120, 60), num, font('georgiab.ttf', 56 if len(num) <= 4 else 40), dark)
        text_center(d, (510, h - 34), SPEC['back'].format(n=num, sign=SIGN), font('arial.ttf', 18), dark)
    return img


def uv_side(n, back, seed):
    w, h = FRONT[2] - FRONT[0], FRONT[3] - FRONT[1]
    img = Image.new('RGB', (w, h), (0, 0, 0))
    d = ImageDraw.Draw(img)
    rnd = random.Random(seed)
    for _ in range(60):  # fluorescent fibres
        x, y = rnd.uniform(0, w), rnd.uniform(0, h)
        a, ln = rnd.uniform(0, math.tau), rnd.uniform(15, 40)
        d.line([(x, y), (x + ln * math.cos(a), y + ln * math.sin(a))], fill=rnd.choice([(230, 220, 60), (240, 90, 200)]), width=2)
    glow = (60, 235, 170)
    pos = (760, 170) if back else (640, h // 2)
    text_center(d, pos, str(n), font('georgiab.ttf', 150 if n < 10000 else 100), glow)
    text_center(d, (250, h // 2) if back else (205, 300), SIGN, font('arialbd.ttf', 110 if len(SIGN) == 1 else 76), (240, 120, 220))
    return img.filter(ImageFilter.GaussianBlur(0.6))


def main():
    os.makedirs(OUT, exist_ok=True)
    previews = []
    for n, color in DENOMS.items():
        tex = Image.new('RGB', (1024, 1024), (255, 255, 255))
        tex.paste(side(n, color, back=False), FRONT[:2])
        tex.paste(side(n, color, back=True), BACK[:2])
        tex.paste(bill_edges.strip(color), STRIP[:2])  # pack edges in the bill's colours, the band mask as in the game
        tex.save(os.path.join(OUT, f'{CODE}_{n}.png'))
        uv = Image.new('RGB', (1024, 1024), (0, 0, 0))
        uv.paste(uv_side(n, False, n), FRONT[:2])
        uv.paste(uv_side(n, True, n + 1), BACK[:2])
        uv.save(os.path.join(OUT, f'{CODE}_{n}_UV.png'))
        previews.append(tex.crop((0, 0, 1024, 877)).resize((512, 438)))
        print('wrote', n)
    if PREVIEW:
        sheet = Image.new('RGB', (512 * 3, 438 * 3), (40, 40, 40))
        for i, p in enumerate(previews):
            sheet.paste(p, ((i % 3) * 512, (i // 3) * 438))
        sheet.save(PREVIEW)
        print('preview', PREVIEW)


if __name__ == '__main__':
    main()
