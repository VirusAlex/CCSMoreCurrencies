"""Write the packs' texture pixels into the texture assets StoryBuilder materials cloned from T_moneyEURO50.

Usage: python -I fill_textures.py <spec.json> <legacy Content dir> <template T_moneyEURO50.uexp>
The template's layout (BC1 1024x1024, 11 mip levels): levels 0-3 are bulk data in the .ubulk, one after another, levels
4-10 inline in the .uexp (each right after its bulk data index), each level followed by its size (x, y, 1). The clone's
.uexp gets the inline levels of <CODE>_<name>.bin (tools/gen_materials.py) and a new .ubulk the other ones; the layout is
checked against the template first.
"""
import json
import os
import struct
import sys

SIZE, LEVELS = 1024, 11
DIMS = [max(1, SIZE >> i) for i in range(LEVELS)]
BYTES = [max(1, (d + 3) // 4) ** 2 * 8 for d in DIMS]


def layout(uexp):
    """(offset of each inline level's pixels or None, number of levels in the .ubulk)"""
    head = struct.pack('<6i', LEVELS, 0, SIZE, SIZE, 1, 1)  # level count, level 0 index + size, level 1 index
    at = uexp.find(head)
    if at < 0 or uexp.find(head, at + 1) >= 0:
        raise ValueError('mip table not found exactly once')
    pos = at + 4
    offsets, bulk = [], 0
    for i, d in enumerate(DIMS):
        index, = struct.unpack_from('<i', uexp, pos)
        if index != i:
            raise ValueError(f'level {i}: bulk data index {index}')
        pos += 4
        if struct.unpack_from('<3i', uexp, pos) == (d, d, 1):
            if offsets and offsets[-1] is not None:
                raise ValueError('a bulk level after an inline one')
            offsets.append(None)
            bulk += 1
        else:
            offsets.append(pos)
            pos += BYTES[i]
            if struct.unpack_from('<3i', uexp, pos) != (d, d, 1):
                raise ValueError(f'level {i}: unexpected size after its pixels')
        pos += 12
    return offsets, bulk


def main():
    spec_path, content, template = sys.argv[1:4]
    spec = json.load(open(spec_path, encoding='utf-8'))
    tpl = open(template, 'rb').read()
    tpl_offsets, bulk = layout(tpl)
    tpl_ubulk = os.path.getsize(template[:-5] + '.ubulk')
    if tpl_ubulk != sum(BYTES[:bulk]):
        raise ValueError(f'template .ubulk is {tpl_ubulk} bytes, levels 0-{bulk - 1} are {sum(BYTES[:bulk])}')
    root = spec['root']
    for t in spec['textures']:
        stem = os.path.join(content, (root + '/' + t['name'])[len('/Game/'):])
        uexp = bytearray(open(stem + '.uexp', 'rb').read())
        if len(uexp) != len(tpl):
            raise ValueError(f'{stem}.uexp: {len(uexp)} bytes, the template has {len(tpl)}')
        offsets, n = layout(bytes(uexp))
        if (offsets, n) != (tpl_offsets, bulk):
            raise ValueError(f'{stem}.uexp: layout differs from the template')
        pixels = open(t['mips'], 'rb').read()
        if len(pixels) != sum(BYTES):
            raise ValueError(f"{t['mips']}: {len(pixels)} bytes")
        starts = [sum(BYTES[:i]) for i in range(LEVELS)]
        for i, at in enumerate(offsets):
            if at is not None:
                uexp[at:at + BYTES[i]] = pixels[starts[i]:starts[i] + BYTES[i]]
        if os.path.exists(stem + '.ubulk'):
            raise FileExistsError(stem + '.ubulk')
        open(stem + '.uexp', 'wb').write(uexp)
        open(stem + '.ubulk', 'wb').write(pixels[:starts[bulk]])
    print(f"{len(spec['textures'])} textures: levels 0-{bulk - 1} in .ubulk, {bulk}-{LEVELS - 1} inline")


if __name__ == '__main__':
    main()
