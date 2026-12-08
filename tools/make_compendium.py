"""Board texture of a pack's banknote compendium, made from the game's World Banknote Compendium board.

Usage: python -I make_compendium.py <pylib> <spec.json> <game board png> <out png>
The game's board (T_AllMoneyCompendium_test, 2048x2048) loses its frames and labels; the pack's frames (the game's
dotted frame, copied) and labels ("₽ 5", "10 zł": Oswald as the game's labels; a sign the font lacks comes from Segoe
UI) are drawn where spec.json "compendium.frames" puts them (tools/gen_story_spec.py). A frame marked 'vertical' (a
standing face, the tenge's) is the game's frame turned upright, its label turned to read upwards.
"""
import json
import os
import sys

sys.path.insert(0, sys.argv[1])
from PIL import Image, ImageDraw, ImageFont  # noqa: E402
from fontTools.ttLib import TTFont  # noqa: E402

SPEC, BOARD, OUT = sys.argv[2], sys.argv[3], sys.argv[4]
HERE = os.path.dirname(os.path.abspath(__file__))
FONT = os.path.join(HERE, '..', 'research', 'fonts', 'FF_Oswald-Medium.ttf')
PACK_FONT = os.path.join(HERE, '..', 'core', 'pak', 'NewCurrencyCore_P', 'CashCleanerSimulator',
                         'Content', 'Art', 'UI', 'Fonts', 'Oswald', 'FF_Oswald-Medium.ufont')
FALLBACK = 'C:/Windows/Fonts/segoeuib.ttf'
BG = (37, 37, 37, 255)
FRAME = (82, 311, 523, 490)   # the game's first frame (left, top, right, bottom), its dotted border included
LABEL_HEIGHT = 66             # height of the digits of the game's labels, pixels

spec = json.load(open(SPEC, encoding='utf-8'))['compendium']
board = Image.open(BOARD).convert('RGBA')
assert board.size == (2048, 2048), board.size

# the frame: the game's one with its label painted over
stamp = board.crop(FRAME)
ImageDraw.Draw(stamp).rectangle((8, 8, stamp.width - 9, stamp.height - 9), fill=BG)
# the board without the game's frames (the title band above and the border ornaments stay)
ImageDraw.Draw(board).rectangle((60, 295, 1990, 1975), fill=BG)

cmap = TTFont(FONT).getBestCmap()
pack_cmap = TTFont(PACK_FONT).getBestCmap() if os.path.isfile(PACK_FONT) else {}


# font size whose digits are as tall as the game's
size = 40
while True:
    box = ImageFont.truetype(FONT, size).getbbox('0123456789')
    if box[3] - box[1] >= LABEL_HEIGHT:
        break
    size += 1

fw, fh = FRAME[2] - FRAME[0], FRAME[3] - FRAME[1]
standing = stamp.rotate(90, expand=True)
for f in spec['frames']:
    cx, cy = f['px']
    upright = bool(f.get('vertical'))
    frame = standing if upright else stamp
    board.alpha_composite(frame, (round(cx - frame.width / 2), round(cy - frame.height / 2)))
    # the label, drawn lying in a frame-sized layer, turned with a standing frame
    layer = Image.new('RGBA', (fw, fh), (0, 0, 0, 0))
    draw = ImageDraw.Draw(layer)
    lx, ly = fw / 2, fh / 2
    # the label ("₽ 5", "10 zł"): runs of characters in the font that has them, centred, its digits centred vertically
    parts = []
    for ch in f['label']:
        if ch == ' ' or ord(ch) in cmap:
            fnt = FONT
        elif ord(ch) in pack_cmap:
            fnt = PACK_FONT
        else:
            fnt = FALLBACK
        if parts and parts[-1][1] == fnt:
            parts[-1][0] += ch
        else:
            parts.append([ch, fnt])
    parts = [(text, ImageFont.truetype(fnt, size)) for text, fnt in parts]
    widths = [fnt.getlength(text) for text, fnt in parts]
    # all runs on one baseline (the fallback font has other vertical metrics)
    digits = ImageFont.truetype(FONT, size).getbbox(''.join(ch for ch in f['label'] if ch.isdigit()), anchor='ls')
    x = lx - sum(widths) / 2
    baseline = ly - (digits[1] + digits[3]) / 2
    for (text, fnt), w in zip(parts, widths):
        draw.text((x, baseline), text, font=fnt, fill=(238, 241, 244, 255), anchor='ls')
        x += w
    if upright:
        layer = layer.rotate(90, expand=True)
    board.alpha_composite(layer, (round(cx - layer.width / 2), round(cy - layer.height / 2)))

os.makedirs(os.path.dirname(os.path.abspath(OUT)), exist_ok=True)
board.convert('RGB').save(OUT, optimize=True)
print(f'{OUT}: {len(spec["frames"])} frames, labels {size} px')
