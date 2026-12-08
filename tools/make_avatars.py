"""Client avatars of the story: pick the art, write it into the cloned avatar textures.

Usage: python -I make_avatars.py <pillowLibDir> <story dir> <legacy Content dir> <template T_Galja.uexp> <work dir>

Art: story/avatars/<Id>.png (any size, square is best; 983x983 like the game). Without it a placeholder
is drawn: a letter on a gradient (client "placeholder" in quests.json) with the currency sign ("sign").
A client with "halves": [a, b], when not drawn, is the left half of a and the right half of b.
The textures are uncompressed BGRA8 with a full mip chain inside the .uexp: every level is replaced.
"""
import json
import os
import struct
import sys

sys.path.insert(0, sys.argv[1])
from PIL import Image, ImageDraw, ImageFilter, ImageFont  # noqa: E402

STORY, CONTENT, TEMPLATE, WORK = sys.argv[2:6]
SIZE = 983
os.makedirs(WORK, exist_ok=True)
data = json.load(open(os.path.join(STORY, 'quests.json'), encoding='utf-8'))
clients = {c['id']: c for c in data['clients'] if 'texture' in c}
FONT = 'C:/Windows/Fonts/seguibl.ttf'
PLACEHOLDER = {cid: (c['placeholder']['letter'], tuple(c['placeholder']['colors'][0]), tuple(c['placeholder']['colors'][1]))
               for cid, c in clients.items() if 'placeholder' in c}
SIGN = data.get('sign', '₽')


def placeholder(cid):
    letter, c1, c2 = PLACEHOLDER.get(cid) or (clients[cid]['name'][0], (70, 70, 80), (150, 150, 165))
    im = Image.new('RGB', (SIZE, SIZE), c1)
    d = ImageDraw.Draw(im)
    for r in range(SIZE, 0, -8):  # radial gradient
        t = r / SIZE
        col = tuple(int(c2[i] * (1 - t) + c1[i] * t) for i in range(3))
        d.ellipse((SIZE / 2 - r * 0.75, SIZE / 2 - r * 0.75, SIZE / 2 + r * 0.75, SIZE / 2 + r * 0.75), fill=col)
    im = im.filter(ImageFilter.GaussianBlur(6))
    d = ImageDraw.Draw(im)
    f = ImageFont.truetype(FONT, 560)
    l, t, r, b = d.textbbox((0, 0), letter, font=f)
    d.text(((SIZE - (l + r)) / 2 + 8, (SIZE - (t + b)) / 2 + 10), letter, font=f, fill=(0, 0, 0, 90))
    d.text(((SIZE - (l + r)) / 2, (SIZE - (t + b)) / 2), letter, font=f, fill=(255, 250, 235))
    small = ImageFont.truetype('C:/Windows/Fonts/arialbd.ttf', 110)  # has the signs (Segoe UI Black lacks the dram)
    if any(0xE000 <= ord(ch) <= 0xF8FF for ch in SIGN):  # a sign only the core's fonts have (Los Santos dollar)
        small = ImageFont.truetype(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'core', 'pak',
                                   'NewCurrencyCore_P', 'Engine', 'Content', 'EngineFonts', 'Faces', 'RobotoBold.ufont'), 110)
    l, t, r, b = d.textbbox((0, 0), SIGN, font=small)
    d.text((SIZE - 80 - r, SIZE - 190), SIGN, font=small, fill=(255, 250, 235))
    return im.convert('RGBA')


def art(cid):
    path = os.path.join(STORY, 'avatars', cid + '.png')
    if os.path.exists(path):
        im = Image.open(path).convert('RGBA')
        side = min(im.size)  # centre square
        im = im.crop(((im.width - side) // 2, (im.height - side) // 2, (im.width + side) // 2, (im.height + side) // 2))
        return im.resize((SIZE, SIZE), Image.LANCZOS), 'art'
    halves = clients[cid].get('halves')
    if halves:
        a, b = art(halves[0])[0], art(halves[1])[0]
        im = Image.new('RGBA', (SIZE, SIZE))
        im.paste(a.crop((0, 0, SIZE // 2, SIZE)), (0, 0))
        im.paste(b.crop((SIZE // 2, 0, SIZE, SIZE)), (SIZE // 2, 0))
        ImageDraw.Draw(im).line((SIZE // 2, 0, SIZE // 2, SIZE), fill=(255, 250, 235, 255), width=6)
        return im, 'halves'
    return placeholder(cid), 'placeholder'


def mip_offset(blob, template):
    first = template[127:127 + 4096]  # first pixels of the template's level 0 (T_Galja.uexp)
    off = blob.find(first)
    if off < 0:
        raise SystemExit('template pixels not found in the cloned texture')
    return off


template = open(TEMPLATE, 'rb').read()
for cid, c in clients.items():
    im, source = art(cid)
    im.save(os.path.join(WORK, cid + '.png'))
    path = os.path.join(CONTENT, (data['contentRoot'] + '/' + c['texture'])[len('/Game/'):] + '.uexp')
    blob = bytearray(open(path, 'rb').read())
    pos, w, h, levels = mip_offset(blob, template), SIZE, SIZE, 0
    while True:
        size = w * h * 4
        dims = struct.unpack_from('<iii', blob, pos + size)
        if dims != (w, h, 1):
            raise SystemExit(f'{path}: level {levels} is not {w}x{h}')
        r, g, b, a = im.resize((w, h), Image.LANCZOS).split()
        blob[pos:pos + size] = Image.merge('RGBA', (b, g, r, a)).tobytes()
        levels += 1
        if w == 1 and h == 1:
            break
        pos += size + 16
        w, h = max(1, w // 2), max(1, h // 2)
    open(path, 'wb').write(blob)
    print(f'{c["texture"]}: {source}, {levels} mip levels')
