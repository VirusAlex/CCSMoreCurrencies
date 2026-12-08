"""Add the ruble sign (U+20BD) to the game's UI fonts that lack it.

Usage: python -I patch_fonts.py <fontToolsLibDir> <inDir with *.ttf from .ufont> <outRoot> [previewPng]
Writes <outRoot>/<Family>/<FF_name>.ufont for every font without U+20BD (layout of Content/Art/UI/Fonts).

The new glyph is a TrueType composite of the font's own glyphs: the letter P plus its hyphen stretched
into the horizontal bar of the ruble sign at a quarter of the cap height, slanted fonts get the bar
shifted along the italic angle. Stroke weight and style therefore follow each font.
"""
import glob
import math
import os
import sys

sys.path.insert(0, sys.argv[1])
from fontTools.ttLib import TTFont  # noqa: E402
from fontTools.ttLib.tables._g_l_y_f import Glyph, GlyphComponent  # noqa: E402

SRC, OUT = sys.argv[2], sys.argv[3]
PREVIEW = sys.argv[4] if len(sys.argv) > 4 else None
RUBLE = 0x20BD
NAME = 'uni20BD'


def add_ruble(font):
    cmap = font.getBestCmap()
    glyf, hmtx = font['glyf'], font['hmtx']
    p_name, h_name = cmap[ord('P')], cmap[ord('-')]
    p, h = glyf[p_name], glyf[h_name]
    p.recalcBounds(glyf)
    h.recalcBounds(glyf)
    p_adv = hmtx[p_name][0]
    width = p.xMax - p.xMin
    cap = p.yMax
    slant = -math.tan(math.radians(font['post'].italicAngle or 0))  # x shift per unit of height
    bar_y = 0.25 * cap
    bar_left = p.xMin - 0.20 * width + slant * bar_y
    bar_right = p.xMin + 0.60 * width + slant * bar_y
    monospace = bool(font['post'].isFixedPitch) or len({w for w, _ in hmtx.metrics.values()}) <= 3
    shift = 0 if monospace else max(0, round(-bar_left + 0.04 * width))
    sx = (bar_right - bar_left) / max(1, h.xMax - h.xMin)

    letter = GlyphComponent()
    letter.glyphName, letter.x, letter.y, letter.flags = p_name, shift, 0, 0
    bar = GlyphComponent()
    bar.glyphName, bar.flags = h_name, 0
    bar.transform = [[sx, 0], [0, 1]]
    bar.x = round(bar_left + shift - h.xMin * sx)
    bar.y = round(bar_y - (h.yMin + h.yMax) / 2)
    glyph = Glyph()
    glyph.numberOfContours = -1
    glyph.components = [letter, bar]

    order = font.getGlyphOrder() + [NAME]
    font.setGlyphOrder(order)
    glyf.glyphOrder = order
    glyf.glyphs[NAME] = glyph
    glyph.recalcBounds(glyf)
    hmtx.metrics[NAME] = (p_adv + shift, glyph.xMin)
    for table in font['cmap'].tables:
        if table.isUnicode():
            table.cmap[RUBLE] = NAME
    return shift, round(sx, 2), monospace


def main():
    done = []
    for path in sorted(glob.glob(os.path.join(SRC, '*.ttf'))):
        font = TTFont(path)
        if RUBLE in font.getBestCmap():
            print(f'{os.path.basename(path)}: already has U+20BD')
            continue
        shift, sx, mono = add_ruble(font)
        name = os.path.splitext(os.path.basename(path))[0]               # FF_OpenSans-Bold
        if name.startswith('FF_'):  # game font: Content/Art/UI/Fonts/<Family>/FF_*.ufont
            family = name[3:].replace('_', '-').split('-')[0]            # OpenSans / Orbitron / ...
            out = os.path.join(OUT, family, name + '.ufont')
        else:  # engine font: Engine/Content/EngineFonts/Faces/<name>.ufont (outRoot is that folder)
            out = os.path.join(OUT, name + '.ufont')
        os.makedirs(os.path.dirname(out), exist_ok=True)
        font.save(out)
        check = TTFont(out)
        assert RUBLE in check.getBestCmap(), out
        done.append(out)
        print(f'{name}: added U+20BD (shift {shift}, bar scale {sx}{", monospace" if mono else ""}) -> {out}')
    if PREVIEW and done:
        from PIL import Image, ImageDraw, ImageFont
        rows = Image.new('RGB', (900, 46 * len(done)), (30, 34, 60))
        d = ImageDraw.Draw(rows)
        for i, path in enumerate(done):
            f = ImageFont.truetype(path, 34)
            d.text((10, 46 * i + 4), '₽5K  ₽500 000  $5K €50 ¥ £', font=f, fill=(255, 255, 255))
            d.text((620, 46 * i + 14), os.path.basename(path), font=ImageFont.truetype('C:/Windows/Fonts/arial.ttf', 14), fill=(160, 200, 160))
        rows.save(PREVIEW)
        print('preview', PREVIEW)


if __name__ == '__main__':
    main()
