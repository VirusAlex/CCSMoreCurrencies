"""Gameplay tags of the XXL counter's slots beyond the game's three, for counters of other mods with more (Tier 3
Counter Expansion: 4, 8 or 14 slots), in the core's pak: NewCurrencyCore keeps a slot's choice of a pack currency as a
tag on the counter, <xxlTagRoot>.XXL.Slot<slot>.<denomination or All>, and a tag must be registered to be saved.
Slots 0-2 are in each pack's own tags file; this one has slots 3 up to MAX_SLOTS - 1 for every pack in currencies/,
so the currency packs stay as they are.

Usage: python -I gen_xxl_tags.py <currencies dir> <out .ini>
"""
import os
import re
import sys

FIRST_SLOT = 3   # 0-2: the packs' own tags files
MAX_SLOTS = 16   # main.lua XXL_MAX_SLOTS

root, out = sys.argv[1], sys.argv[2]
lines = ['[/Script/GameplayTags.GameplayTagsList]']
packs = []
for code in sorted(os.listdir(root)):
    path = os.path.join(root, code, 'currency.lua')
    if not os.path.isfile(path):
        continue
    src = open(path, encoding='utf-8').read()
    c = re.search(r"^\s*code\s*=\s*'(\w+)'", src, re.M).group(1)
    dens = [int(x) for x in re.search(r"^\s*denominations\s*=\s*\{([^}]*)\}", src, re.M).group(1)
            .replace(' ', '').split(',') if x]
    m = re.search(r"^\s*xxlTagRoot\s*=\s*'([^']+)'", src, re.M)
    tag_root = m.group(1) if m else 'NewCurrency' + c
    values = [str(n) for n in sorted(dens, reverse=True)] + ['All']  # as c.xxl in main.lua: highest first, then all
    for slot in range(FIRST_SLOT, MAX_SLOTS):
        for v in values:
            what = 'all bills' if v == 'All' else 'denomination ' + v
            lines.append(f'GameplayTagList=(Tag="{tag_root}.XXL.Slot{slot}.{v}",'
                         f'DevComment="NewCurrencyCore: XXL counter slot {slot} shows {c}, {what}")')
    packs.append(f'{c} ({len(values)})')
os.makedirs(os.path.dirname(out), exist_ok=True)
with open(out, 'w', encoding='utf-8', newline='\n') as f:
    f.write('\n'.join(lines) + '\n')
print(f'{out}: {len(lines) - 1} tags, slots {FIRST_SLOT}-{MAX_SLOTS - 1} of ' + ', '.join(packs))
