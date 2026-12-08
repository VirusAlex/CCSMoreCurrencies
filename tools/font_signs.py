"""Draw the currency signs the game's fonts lack, in each font's own weight and size.

Usage: python -I font_signs.py <fontToolsLibDir> <source root> <out root> [previewPng]
Every *.ufont under <source root> (laid out like the game: CashCleanerSimulator/Content/Art/UI/Fonts/...,
Engine/Content/EngineFonts/Faces/...) gets the signs it lacks and is written to the same place under
<out root> (the core pak folder; source and out may be the same folder). Fonts that already have every
sign are left alone.

Signs:
- U+20C5 Belarusian ruble: a Cyrillic Be with a bar through the lower bowl, drawn in the font weight.
- U+20BD ruble: a TrueType composite of the font's own glyphs, the letter P plus its hyphen stretched into
  the bar at a quarter of the cap height (slanted fonts get the bar moved along the italic angle).
- U+0141 / U+0142 Polish L / l with stroke (for fonts without them, the zloty sign "zł"): the font's
  L or l plus its hyphen rotated into the diagonal stroke.
- U+20B8 tenge: drawn from the font's metrics, two bars at the cap height and a stem (T-like).
- U+20B4 hryvnia: the font's own S mirrored (upright, the italic lean kept), its contours reversed so they
  wind like the font's, crossed by two bars, 0.6 of the font's hyphen thick, at 0.36 and 0.64 of the cap height.
- U+058F dram: drawn from the font's metrics, the Armenian letter Da (a round arch with a short hook on
  the left and a long stem on the right) crossed by two bars. Stem width from the font's I, width from
  its U, height from its H, slant from its italic angle. No outline is taken from another font.
"""
import glob
import io
import math
import os
import sys

sys.path.insert(0, sys.argv[1])
from fontTools.pens.reverseContourPen import ReverseContourPen  # noqa: E402
from fontTools.pens.transformPen import TransformPen  # noqa: E402
from fontTools.pens.ttGlyphPen import TTGlyphPen  # noqa: E402
from fontTools.ttLib import TTFont  # noqa: E402
from fontTools.ttLib.tables._g_l_y_f import Glyph, GlyphComponent  # noqa: E402

SRC, OUT = sys.argv[2], sys.argv[3]
PREVIEW = sys.argv[4] if len(sys.argv) > 4 else None


def bounds(font, ch):
    glyf, cmap = font['glyf'], font.getBestCmap()
    g = glyf[cmap[ord(ch)]]
    g.recalcBounds(glyf)
    return g, cmap[ord(ch)]


def monospaced(font):
    hmtx = font['hmtx']
    return bool(font['post'].isFixedPitch) or len({w for w, _ in hmtx.metrics.values()}) <= 3


def register(font, name, code, glyph, advance):
    glyf, hmtx = font['glyf'], font['hmtx']
    order = font.getGlyphOrder() + [name]
    font.setGlyphOrder(order)
    glyf.glyphOrder = order
    glyf.glyphs[name] = glyph
    glyph.recalcBounds(glyf)
    hmtx.metrics[name] = (int(round(advance)), getattr(glyph, 'xMin', 0))
    for table in font['cmap'].tables:
        if table.isUnicode():
            table.cmap[code] = name


def add_ruble(font):
    glyf, hmtx = font['glyf'], font['hmtx']
    p, p_name = bounds(font, 'P')
    h, h_name = bounds(font, '-')
    p_adv = hmtx[p_name][0]
    width = p.xMax - p.xMin
    cap = p.yMax
    slant = -math.tan(math.radians(font['post'].italicAngle or 0))  # x shift per unit of height
    bar_y = 0.25 * cap
    bar_left = p.xMin - 0.20 * width + slant * bar_y
    bar_right = p.xMin + 0.60 * width + slant * bar_y
    shift = 0 if monospaced(font) else max(0, round(-bar_left + 0.04 * width))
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
    register(font, 'uni20BD', 0x20BD, glyph, p_adv + shift)
    return f'P + bar x{sx:.2f}, shift {shift}'


def stem_width(font):
    # width of the left stem of H at a quarter of its height (below the bar): where the outline crosses it
    glyf = font['glyf']
    h, _ = bounds(font, 'H')
    coords, ends, _ = h.getCoordinates(glyf)
    y = h.yMin + 0.25 * (h.yMax - h.yMin)
    xs, start = [], 0
    for end in ends:
        pts = list(coords[start:end + 1])
        for (x1, y1), (x2, y2) in zip(pts, pts[1:] + pts[:1]):
            if (y1 - y) * (y2 - y) < 0:
                xs.append(x1 + (y - y1) * (x2 - x1) / (y2 - y1))
        start = end + 1
    xs.sort()
    return xs[1] - xs[0] if len(xs) >= 2 else None


def upright(g, slant):
    # width of a glyph without the lean of an italic font
    return (g.xMax - g.xMin) - abs(slant) * (g.yMax - g.yMin)


def add_stroke(font, base, code, name):
    # l / L with the diagonal stroke of the Polish l-stroke: the font's hyphen, rotated and stretched
    hmtx = font['hmtx']
    b, b_name = bounds(font, base)
    h, h_name = bounds(font, '-')
    i_glyph, _ = bounds(font, 'I')
    slant = -math.tan(math.radians(font['post'].italicAngle or 0))
    if base == 'l':
        x_glyph, _ = bounds(font, 'x')
        yc, length = 0.55 * x_glyph.yMax, 0.60 * x_glyph.yMax
        cx = (b.xMin + b.xMax) / 2 - slant * (b.yMax + b.yMin) / 2
    else:
        yc, length = 0.42 * b.yMax, 0.45 * b.yMax
        cx = b.xMin + (stem_width(font) or upright(i_glyph, slant)) / 2
    angle = math.radians(35)
    s = min(1.9, length / max(1, h.xMax - h.xMin))
    c, sn = math.cos(angle), math.sin(angle)
    hx, hy = (h.xMin + h.xMax) / 2, (h.yMin + h.yMax) / 2
    letter = GlyphComponent()
    letter.glyphName, letter.x, letter.y, letter.flags = b_name, 0, 0, 0
    stroke = GlyphComponent()
    stroke.glyphName, stroke.flags = h_name, 0
    stroke.transform = [[s * c, s * sn], [-sn, c]]
    stroke.x = round(cx + slant * yc - (s * c * hx - sn * hy))
    stroke.y = round(yc - (s * sn * hx + c * hy))
    glyph = Glyph()
    glyph.numberOfContours = -1
    glyph.components = [letter, stroke]
    register(font, name, code, glyph, hmtx[b_name][0])
    return f'{base} + stroke x{s:.2f}'


def add_dram(font):
    hmtx = font['hmtx']
    i_glyph, _ = bounds(font, 'I')
    u_glyph, u_name = bounds(font, 'U')
    h_glyph, _ = bounds(font, 'H')
    cap = h_glyph.yMax
    slant = -math.tan(math.radians(font['post'].italicAngle or 0))
    stem = max(0.07 * cap, min(stem_width(font) or upright(i_glyph, slant), 0.22 * cap))
    x0 = u_glyph.xMin
    width = upright(u_glyph, slant)
    ro = width / 2                       # outer radius of the arch
    ri = max(ro - stem, 0.15 * ro)       # inner radius
    cx, cy = x0 + ro, cap - ro           # arch centre: its top touches the cap height
    hook = 0.22 * cap                    # the short left leg below the arch
    k = 1 / math.cos(math.radians(22.5))  # off-curve distance of a 45-degree quadratic arc piece

    def pt(x, y):
        return (round(x + slant * y), round(y))

    def arc(r, start, end):
        # points of a quadratic arc from angle start to end (degrees), 45 degrees per piece
        out = []
        steps = 4
        for s in range(steps):
            a0 = math.radians(start + (end - start) * s / steps)
            a1 = math.radians(start + (end - start) * (s + 1) / steps)
            am = (a0 + a1) / 2
            out.append(('q', pt(cx + r * k * math.cos(am), cy + r * k * math.sin(am)),
                        pt(cx + r * math.cos(a1), cy + r * math.sin(a1))))
        return out

    pen = TTGlyphPen(None)
    # one contour: right stem, outer arch, left hook, inner arch (drawn counter-clockwise, then reversed
    # so the outline is clockwise as TrueType wants for filled shapes)
    rev = ReverseContourPen(pen)
    xr = x0 + width
    rev.moveTo(pt(xr, 0))
    rev.lineTo(pt(xr, cy))
    for _, off, on in arc(ro, 0, 180):
        rev.qCurveTo(off, on)
    rev.lineTo(pt(x0, cy - hook))
    rev.lineTo(pt(x0 + stem, cy - hook))
    rev.lineTo(pt(x0 + stem, cy))
    for _, off, on in arc(ri, 180, 0):
        rev.qCurveTo(off, on)
    rev.lineTo(pt(xr - stem, 0))
    rev.closePath()
    # two bars across the stem, in its lower half
    bar = 0.75 * stem
    for yc in (0.20 * cap, 0.40 * cap):
        bx0, bx1 = xr - stem - 0.42 * width, xr + 0.10 * width
        pen.moveTo(pt(bx0, yc - bar / 2))
        pen.lineTo(pt(bx0, yc + bar / 2))
        pen.lineTo(pt(bx1, yc + bar / 2))
        pen.lineTo(pt(bx1, yc - bar / 2))
        pen.closePath()
    glyph = pen.glyph()
    register(font, 'uni058F', 0x058F, glyph, hmtx[u_name][0])
    return f'stem {round(stem)}, width {round(width)}, cap {cap}'


def add_tenge(font):
    # the tenge sign: two horizontal bars at the cap height and a stem down from the lower bar, drawn from the
    # font's metrics (stem width from H, width and advance from T, bar thickness from the hyphen)
    hmtx = font['hmtx']
    t_glyph, t_name = bounds(font, 'T')
    h_glyph, _ = bounds(font, 'H')
    hy, _ = bounds(font, '-')
    i_glyph, _ = bounds(font, 'I')
    cap = h_glyph.yMax
    slant = -math.tan(math.radians(font['post'].italicAngle or 0))
    stem = max(0.07 * cap, min(stem_width(font) or upright(i_glyph, slant), 0.22 * cap))
    bar = max(0.07 * cap, min(hy.yMax - hy.yMin, 0.16 * cap))
    gap = 0.85 * bar
    x0 = t_glyph.xMin
    width = upright(t_glyph, slant)
    cx = x0 + width / 2

    def pt(x, y):
        return (round(x + slant * y), round(y))

    pen = TTGlyphPen(None)

    def box(l, b, r, t):  # clockwise rectangle
        pen.moveTo(pt(l, b))
        pen.lineTo(pt(l, t))
        pen.lineTo(pt(r, t))
        pen.lineTo(pt(r, b))
        pen.closePath()
    box(x0, cap - bar, x0 + width, cap)                                  # upper bar
    lower = cap - 2 * bar - gap
    box(x0, lower, x0 + width, lower + bar)                              # lower bar
    box(cx - stem / 2, 0, cx + stem / 2, lower + bar * 0.5)              # stem, joined to the lower bar
    glyph = pen.glyph()
    register(font, 'uni20B8', 0x20B8, glyph, hmtx[t_name][0])
    return f'stem {round(stem)}, bar {round(bar)}, width {round(width)}, cap {cap}'


def add_hryvnia(font):
    hmtx, glyf = font['hmtx'], font['glyf']
    s_glyph, s_name = bounds(font, 'S')
    h_glyph, _ = bounds(font, 'H')
    hy, _ = bounds(font, '-')
    cap = h_glyph.yMax
    slant = -math.tan(math.radians(font['post'].italicAngle or 0))
    width = upright(s_glyph, slant)
    # the S's upright centre on the baseline: the mirror axis
    cu = (s_glyph.xMin + s_glyph.xMax) / 2 - slant * (s_glyph.yMin + s_glyph.yMax) / 2
    pen = TTGlyphPen(None)
    # x -> 2cu - x + 2 slant y: mirrored about the centre, the lean put back; a mirror turns the contours the other
    # way round, so they are reversed back (else the bars would cut holes where they cross the S)
    s_glyph.draw(TransformPen(ReverseContourPen(pen), (-1, 0, 2 * slant, 1, 2 * cu, 0)), glyf)
    bar = max(0.05 * cap, min(0.6 * (hy.yMax - hy.yMin), 0.10 * cap))
    half = 0.58 * width

    def pt(x, y):
        return (round(x + slant * y), round(y))
    for level in (0.36, 0.64):
        yc = level * cap
        b, t = yc - bar / 2, yc + bar / 2
        pen.moveTo(pt(cu - half, b))
        pen.lineTo(pt(cu - half, t))
        pen.lineTo(pt(cu + half, t))
        pen.lineTo(pt(cu + half, b))
        pen.closePath()
    glyph = pen.glyph()
    register(font, 'uni20B4', 0x20B4, glyph, hmtx[s_name][0])
    return f'S mirrored, bars {round(bar)} thick, {round(2 * half)} wide'


def add_belarusian_ruble(font):
    # Reference proportions: NBRB proposal L2/26-089, adapted to this font's stroke weight.
    h, _ = bounds(font, 'H')
    i, _ = bounds(font, 'I')
    slant = -math.tan(math.radians(font['post'].italicAngle or 0))
    cap = h.yMax
    stroke = max(0.07 * cap, min(stem_width(font) or upright(i, slant), 0.16 * cap))
    advance = font['hmtx'][font.getBestCmap()[ord('H')]][0] if monospaced(font) else 0.93 * cap
    width = min(0.81 * cap, advance - 0.07 * cap)
    left = (advance - width) / 2
    stem = left + 0.175 * width
    inner = stem + stroke
    centre = left + 0.61 * width
    right = left + width
    top_right = left + 0.86 * width
    bowl = 0.59 * cap
    middle = bowl / 2
    bar_tip = left + 0.625 * width
    low, high = middle - stroke / 2, middle + stroke / 2

    def pt(x, y):
        return (round(x + slant * y), round(y))

    def line(x, y):
        pen.lineTo(pt(x, y))

    pen = TTGlyphPen(None)
    pen.moveTo(pt(stem, 0))
    for x, y in ((stem, low), (left, low), (left, high), (stem, high),
                 (stem, cap), (top_right, cap), (top_right, cap - stroke),
                 (inner, cap - stroke), (inner, bowl), (centre, bowl)):
        line(x, y)
    pen.qCurveTo(pt(right, bowl), pt(right, middle))
    pen.qCurveTo(pt(right, 0), pt(centre, 0))
    pen.closePath()

    # Counter: the crossbar enters the bowl from the stem, leaving space at the right.
    pen.moveTo(pt(inner, stroke))
    line(centre, stroke)
    pen.qCurveTo(pt(right - stroke, stroke), pt(right - stroke, middle))
    pen.qCurveTo(pt(right - stroke, bowl - stroke), pt(centre, bowl - stroke))
    for x, y in ((inner, bowl - stroke), (inner, high), (bar_tip, high),
                 (bar_tip, low), (inner, low)):
        line(x, y)
    pen.closePath()
    register(font, 'uni20C5', 0x20C5, pen.glyph(), advance)
    return f'width {round(width)}, stroke {round(stroke)}, cap {cap}'


def add_lsd(font):
    # Los Santos dollar (a parody currency, no Unicode sign: Private Use Area U+E15D): the font's own L, S and D
    # condensed into one monogram, crossed by two bars like the hryvnia's, a little past the letters on both sides.
    glyf, hmtx, cmap = font['glyf'], font['hmtx'], font.getBestCmap()
    h_glyph, _ = bounds(font, 'H')
    hy, _ = bounds(font, '-')
    cap = h_glyph.yMax
    slant = -math.tan(math.radians(font['post'].italicAngle or 0))
    squeeze = 0.62 if monospaced(font) else 0.78
    pen = TTGlyphPen(None)
    x = 0.0
    lo = hi = None
    for ch in 'LSD':
        g, name = bounds(font, ch)
        adv = hmtx[name][0]
        # condensed about the glyph's own origin, then placed after the previous letter (a little tighter)
        g.draw(TransformPen(pen, (squeeze, 0, 0, 1, x, 0)), glyf)
        lo = g.xMin * squeeze + x if lo is None else min(lo, g.xMin * squeeze + x)
        hi = g.xMax * squeeze + x if hi is None else max(hi, g.xMax * squeeze + x)
        x += adv * squeeze * 0.94
    bar = max(0.05 * cap, min(0.6 * (hy.yMax - hy.yMin), 0.10 * cap))
    over = 0.10 * cap
    # The bars overlap the letters: they must wind like the letters' outer contours (nonzero fill), or the overlaps
    # become holes (RobotoMono's outlines run the other way round than Roboto's). The L's largest contour decides.
    l_glyph, _ = bounds(font, 'L')
    coords, ends, _ = l_glyph.getCoordinates(glyf)
    start, outer = 0, 0.0
    for end in ends:
        pts = coords[start:end + 1]
        area = sum(pts[i][0] * pts[(i + 1) % len(pts)][1] - pts[(i + 1) % len(pts)][0] * pts[i][1]
                   for i in range(len(pts))) / 2
        if abs(area) > abs(outer):
            outer = area
        start = end + 1
    clockwise = outer < 0

    def pt(px, py):
        return (round(px + slant * py), round(py))
    for level in (0.31, 0.69):
        yc = level * cap
        b, t = yc - bar / 2, yc + bar / 2
        corners = [(lo - over, b), (lo - over, t), (hi + over, t), (hi + over, b)]  # clockwise
        if not clockwise:
            corners.reverse()
        pen.moveTo(pt(*corners[0]))
        for c in corners[1:]:
            pen.lineTo(pt(*c))
        pen.closePath()
    glyph = pen.glyph()
    advance = hi + over + max(0.0, lo - over) + 0.04 * cap if not monospaced(font) else x
    register(font, 'uniE15D', 0xE15D, glyph, advance)
    return f'L S D condensed {squeeze}, bars {round(bar)} thick'


SIGNS = [(0x20BD, 'U+20BD ruble', add_ruble), (0x058F, 'U+058F dram', add_dram),
         (0x20B8, 'U+20B8 tenge', add_tenge), (0x20B4, 'U+20B4 hryvnia', add_hryvnia),
         (0x20C5, 'U+20C5 Belarusian ruble', add_belarusian_ruble),
         (0xE15D, 'U+E15D Los Santos dollar', add_lsd),
         (0x0141, 'U+0141 L-stroke', lambda f: add_stroke(f, 'L', 0x0141, 'Lslash')),
         (0x0142, 'U+0142 l-stroke', lambda f: add_stroke(f, 'l', 0x0142, 'lslash'))]


def main():
    done = []
    for path in sorted(glob.glob(os.path.join(SRC, '**', '*.ufont'), recursive=True)):
        rel = os.path.relpath(path, SRC)
        font = TTFont(io.BytesIO(open(path, 'rb').read()))
        added = []
        for code, char, fn in SIGNS:
            if code not in font.getBestCmap():
                added.append(f'{char} ({fn(font)})')
        if not added:
            print(f'{rel}: has every sign')
            continue
        out = os.path.join(OUT, rel)
        os.makedirs(os.path.dirname(out), exist_ok=True)
        buf = io.BytesIO()
        font.save(buf)
        open(out, 'wb').write(buf.getvalue())
        check = TTFont(out).getBestCmap()
        assert all(code in check for code, _, _ in SIGNS), out
        done.append(out)
        print(f'{rel}: added ' + ', '.join(added))
    if PREVIEW:
        from PIL import Image, ImageDraw, ImageFont
        fonts = sorted(glob.glob(os.path.join(OUT, '**', '*.ufont'), recursive=True))
        rows = Image.new('RGB', (1320, 46 * len(fonts)), (30, 34, 60))
        d = ImageDraw.Draw(rows)
        for i, path in enumerate(fonts):
            f = ImageFont.truetype(path, 34)
            d.text((10, 46 * i + 4), '֏5K ₸20 000 ₴500 ₽5K $5K €50 £ zł ⃅10 000 5', font=f, fill=(255, 255, 255))
            d.text((1000, 46 * i + 14), os.path.basename(path), font=ImageFont.truetype('C:/Windows/Fonts/arial.ttf', 14), fill=(160, 200, 160))
        rows.save(PREVIEW)
        print('preview', PREVIEW)


if __name__ == '__main__':
    main()
