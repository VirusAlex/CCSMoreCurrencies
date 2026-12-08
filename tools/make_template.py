"""Draw the bill texture template with its zones labelled (for people drawing bills).

Usage: python -I make_template.py <pillowLibDir> <out.png>
Base: the game's EUR 50 texture, lightened; the bottom strip as bill_edges.py makes it (sample colour).
"""
import os
import sys

sys.path.insert(0, sys.argv[1])
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from PIL import Image, ImageDraw, ImageFont  # noqa: E402
import bill_edges  # noqa: E402

OUT = sys.argv[2]
F = 'C:/Windows/Fonts/'
big = ImageFont.truetype(F + 'arialbd.ttf', 34)
mid = ImageFont.truetype(F + 'arialbd.ttf', 17)
small = ImageFont.truetype(F + 'arial.ttf', 15)

tex = Image.open(bill_edges.BAND_SOURCE).convert('RGB')
tex = Image.blend(tex, Image.new('RGB', tex.size, (255, 255, 255)), 0.35)
tex.paste(bill_edges.strip('7099C4'), bill_edges.STRIP[:2])
img = tex.convert('RGBA')
over = Image.new('RGBA', img.size, (0, 0, 0, 0))
d = ImageDraw.Draw(over)


def label(xy, lines, color, fonts):
    x, y = xy
    w = max(d.textlength(t, font=f) for t, f in zip(lines, fonts)) + 10
    h = sum(f.size + 4 for f in fonts) + 6
    d.rectangle((x - 4, y - 3, x + w, y + h), fill=(255, 255, 255, 215))
    for t, f in zip(lines, fonts):
        d.text((x, y), t, font=f, fill=color)
        y += f.size + 4


zones = [
    ((8, 6, 1017, 436), (215, 40, 40), (22, 14), ['FRONT / ЛИЦО', 'x 8-1017, y 6-436  (1010x431 px)'], [big, mid]),
    ((8, 446, 1017, 876), (40, 90, 215), (22, 454), ['BACK / ОБОРОТ', 'x 8-1017, y 446-876  (1010x431 px)'], [big, mid]),
    ((8, 884, 297, 952), (30, 140, 60), (16, 890), ['ТОРЦЫ ПАЧКИ: короткие', 'x 8-297, y 884-952'], [mid, small]),
    ((8, 955, 584, 1018), (30, 140, 60), (16, 962), ['ТОРЦЫ ПАЧКИ: длинные', 'x 8-584, y 955-1018'], [mid, small]),
    ((587, 878, 1023, 1023), (220, 120, 0), (598, 882), ['МАСКА ЛЕНТЫ: не менять', 'светлое красится цветом ленты,',
                                                         'чёрное цветом её полоски'], [mid, small, small]),
]
for box, color, xy, lines, fonts in zones:
    d.rectangle(box, outline=color + (255,), width=3)
for box, color, xy, lines, fonts in zones:
    label(xy, lines, color + (255,), fonts)
label((306, 888), ['Торцы у каждой купюры свои:', 'линии в основном цвете', 'номинала и цвете его бумаги'],
      (30, 140, 60, 255), [mid, small, small])
img = Image.alpha_composite(img, over).convert('RGB')
img.save(OUT)
print('wrote', OUT)
