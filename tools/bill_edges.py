"""Bottom strip of a bill texture (y 878-1023): the stack edges of a pack and the pack band mask.

Layout (the same in every game bill):
- x 8-297, y 884-952: short sides of a pack (stack of bill edges, thin horizontal lines);
- x 8-584, y 955-1018: long sides of a pack;
- x 587-1023: the band mask, grey and black. The game paints it with TapeColorA (light parts) and
  TapeColorB (the black stripe), so it is copied unchanged: tinting it would wash out the band colour.
The game's own edges come in three looks (dark green USD 10/50/100, pale green USD 20/EUR/JPY, grey GBP).
Here every denomination gets its own: the line pattern of the USD 10 edges, recoloured with the bill's key
colour (palette, tapeColors): dark lines in the key colour, light ones in its paper tint.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)
from palette import tint  # noqa: E402

STRIP = (0, 878, 1024, 1024)
EDGE_BLOCKS = [(8, 884, 298, 953), (8, 955, 585, 1019)]
PATTERN = os.path.join(HERE, '..', 'reference', 'game-bills', 'T_Money10_BC.png')
BAND_SOURCE = os.path.join(HERE, '..', 'reference', 'EUR50_texture_1024.png')


def rgb(h):
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))


def to_hex(color):
    return '%02X%02X%02X' % tuple(color)


def strip(key):
    """The bottom strip (1024x146) for a bill whose key colour is `key` (hex string or RGB tuple)."""
    from PIL import Image, ImageOps
    key = key if isinstance(key, str) else to_hex(key)
    out = Image.open(BAND_SOURCE).convert('RGB').crop(STRIP)
    pattern = Image.open(PATTERN).convert('L')
    for box in EDGE_BLOCKS:
        lines = ImageOps.autocontrast(pattern.crop(box), cutoff=1)
        edges = ImageOps.colorize(lines, black=rgb(key), white=rgb(tint(key)))
        out.paste(edges, (box[0] - STRIP[0], box[1] - STRIP[1]))
    return out
