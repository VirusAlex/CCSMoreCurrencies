"""Currency sign icon in the style of the game's T_DollarSign/T_EuroSign: a white disc with the sign cut out.

Usage: python -I gen_sign.py <pillowLibDir> <reference T_DollarSign.png> <font.ttf with the sign> <out.png> [sign]
The disc and the sign height are measured from the reference icon so the new one matches it.
"""
import sys

sys.path.insert(0, sys.argv[1])
from PIL import Image, ImageChops, ImageDraw, ImageFont  # noqa: E402

REF, FONT, OUT = sys.argv[2], sys.argv[3], sys.argv[4]
SIGN = sys.argv[5] if len(sys.argv) > 5 else '₽'
SS = 8  # supersampling

ref = Image.open(REF).convert('RGBA')
w, h = ref.size
alpha = ref.split()[3]
disc_box = alpha.point(lambda a: 255 if a > 128 else 0).getbbox()           # the white disc
# the cut-out sign: transparent pixels inside the disc
inside = Image.new('L', ref.size, 0)
x0, y0, x1, y1 = disc_box
ImageDraw.Draw(inside).ellipse((x0 + 4, y0 + 4, x1 - 4, y1 - 4), fill=255)  # off the antialiased rim
hole = ImageChops.multiply(inside, alpha.point(lambda a: 255 if a < 128 else 0))
sign_box = hole.getbbox()
sign_h = sign_box[3] - sign_box[1]

big = Image.new('L', (w * SS, h * SS), 0)
d = ImageDraw.Draw(big)
d.ellipse([c * SS for c in disc_box], fill=255)
# fit the glyph to the reference sign height, centred in the disc
size = sign_h * SS
font = ImageFont.truetype(FONT, size)
for _ in range(30):
    l, t, r, b = d.textbbox((0, 0), SIGN, font=font)
    if abs((b - t) - sign_h * SS) <= SS:
        break
    size = int(size * sign_h * SS / max(1, b - t))
    font = ImageFont.truetype(FONT, size)
l, t, r, b = d.textbbox((0, 0), SIGN, font=font)
max_w = 0.62 * (disc_box[2] - disc_box[0]) * SS  # a wide sign (several letters) must stay inside the disc
if r - l > max_w:
    size = int(size * max_w / (r - l))
    font = ImageFont.truetype(FONT, size)
    l, t, r, b = d.textbbox((0, 0), SIGN, font=font)
cx = (disc_box[0] + disc_box[2]) / 2 * SS
cy = (disc_box[1] + disc_box[3]) / 2 * SS if r - l >= max_w * 0.99 else (sign_box[1] + sign_box[3]) / 2 * SS
d.text((cx - (l + r) / 2, cy - (t + b) / 2), SIGN, font=font, fill=0)
mask = big.resize((w, h), Image.LANCZOS)
icon = Image.new('RGBA', (w, h), (255, 255, 255, 0))
icon.putalpha(mask)
icon.save(OUT)
print(f'{OUT}: disc {disc_box}, sign height {sign_h}px, font size {size // SS}')
