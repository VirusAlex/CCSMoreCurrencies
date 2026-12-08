"""Prints how many bill denominations all currency packs (currencies/*/currency.lua) have together: the number of
spare Niagara renderers the heaps need (one per denomination, see tools/build_niagara.sh).
With --ranges: one line per pack, "CODE first-last", the renderer indices of its denominations in the order the core
gives them out (packs by `order`, then code; denominations as listed), starting after the 14 of the game.
Usage: python -I tools/niagara_count.py [--ranges] [project dir]"""
import glob
import os
import re
import sys

args = [a for a in sys.argv[1:] if a != '--ranges']
here = args[0] if args else os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
packs = []
for path in glob.glob(os.path.join(here, 'currencies', '*', 'currency.lua')):
    text = open(path, encoding='utf-8').read()
    m = re.search(r'^\s*denominations\s*=\s*\{([^}]*)\}', text, re.M)
    if not m:
        sys.exit(f'{path}: no denominations list')
    code = re.search(r'''^\s*code\s*=\s*['"]([^'"]+)''', text, re.M).group(1)
    order = re.search(r'^\s*order\s*=\s*(\d+)', text, re.M)
    packs.append((int(order.group(1)) if order else 100, code, len([v for v in m.group(1).split(',') if v.strip()])))
packs.sort()
if '--ranges' in sys.argv:
    first = 14
    for _, code, n in packs:
        print(f'{code} {first}-{first + n - 1}')
        first += n
else:
    print(sum(n for _, _, n in packs))
