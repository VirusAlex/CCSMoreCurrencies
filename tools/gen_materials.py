"""The packs' bill and pack materials as cooked assets: spec and texture pixels for StoryBuilder materials.

Usage: python -I gen_materials.py <Currencies dir> <vanilla.lua> <out dir>
<Currencies dir> holds <CODE>/currency.lua and <CODE>/Textures (the game's installed NewCurrencyCore/Currencies by
default in build_materials.sh: the textures the game shows). Writes:
  <out>/spec.json   denominations (tag, textures, band colours, the vanilla materials of the base denomination)
  <out>/mips/<CODE>_<name>.bin   BC1 pixels of every mip level, largest first (1024x1024 down to 1x1)
  <out>/manifest.json, <out>/materials_manifest.lua   per denomination the PNG versions the assets were made from
                        (NewCurrencyCore compares them with the installed PNGs and keeps its Lua materials when they differ)
The textures have the layout of the game's bill textures (T_moneyEURO50: BC1, 1024x1024, 11 mip levels). Mip levels
are box-filtered in linear light, like the engine's own mip generation of sRGB textures.
"""
import json
import os
import re
import struct
import sys

import etcpak
import numpy as np
import texture2ddecoder
from PIL import Image

SIZE, LEVELS = 1024, 11
QUALITY = []  # PSNR of the largest level of each texture made in this run
ROOT = '/Game/NewCurrencyCore/Money'


def png_version(path):
    # the same version as pngVersion in NewCurrencyCore's main.lua: FNV-1a over the chunk CRCs
    with open(path, 'rb') as f:
        if f.read(8) != b'\x89PNG\r\n\x1a\n':
            raise ValueError(f'not a PNG: {path}')
        version = 0xcbf29ce484222325
        while True:
            size, kind = struct.unpack('>I4s', f.read(8))
            f.seek(size, 1)
            crc, = struct.unpack('>I', f.read(4))
            version = ((version ^ crc) * 0x100000001b3) & 0xffffffffffffffff
            if kind == b'IEND':
                return f'{version:016x}'


def to_linear(srgb):
    return np.where(srgb <= 0.04045, srgb / 12.92, ((srgb + 0.055) / 1.055) ** 2.4)


def to_srgb(lin):
    lin = np.clip(lin, 0.0, 1.0)
    return np.where(lin <= 0.0031308, lin * 12.92, 1.055 * lin ** (1 / 2.4) - 0.055)


def bc1(rgb8):
    h, w = rgb8.shape[:2]
    pw, ph = max(4, w), max(4, h)
    if (pw, ph) != (w, h):  # BC1 works on 4x4 blocks: small levels are repeated into one block
        rgb8 = np.tile(rgb8, (ph // h, pw // w, 1))
    rgba = np.concatenate([rgb8, np.full((ph, pw, 1), 255, np.uint8)], axis=2)
    data = etcpak.compress_bc1(np.ascontiguousarray(rgba).tobytes(), pw, ph)
    # every texel opaque: a block in BC1's three-colour mode must not use its transparent index
    decoded = np.frombuffer(texture2ddecoder.decode_bc1(data, pw, ph), np.uint8).reshape(ph, pw, 4)
    if (decoded[..., 3] != 255).any():
        raise ValueError(f'BC1 output with transparent texels at {pw}x{ph}')
    return data, decoded[:h, :w, 2::-1]


def mips(path):
    im = Image.open(path).convert('RGB')
    if im.size != (SIZE, SIZE):
        raise ValueError(f'{path}: {im.size[0]}x{im.size[1]}, the bill textures are {SIZE}x{SIZE}')
    source = np.asarray(im, np.uint8)
    level = to_linear(source / 255.0)
    out = []
    for i in range(LEVELS):
        data, decoded = bc1(np.round(to_srgb(level) * 255.0).astype(np.uint8))
        if i == 0:
            mse = ((decoded.astype(np.float64) - source) ** 2).mean()
            psnr = 10 * np.log10(255 ** 2 / max(mse, 1e-9))
            if psnr < 25:
                raise ValueError(f'{path}: BC1 PSNR {psnr:.1f} dB')
            QUALITY.append(psnr)
        out.append(data)
        if i + 1 < LEVELS:
            level = level.reshape(level.shape[0] // 2, 2, level.shape[1] // 2, 2, 3).mean(axis=(1, 3))
    sizes = [max(1, SIZE >> i) for i in range(LEVELS)]
    expect = [max(1, (s + 3) // 4) ** 2 * 8 for s in sizes]
    assert [len(m) for m in out] == expect, (path, [len(m) for m in out], expect)
    return b''.join(out)


def linear_color(hex_):
    def ch(i):
        v = int(hex_[i:i + 2], 16) / 255
        return v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4
    return [ch(0), ch(2), ch(4), 1.0]


def vanilla_rows(path):
    src = open(path, encoding='utf-8').read()
    tables = {}
    for kind in ('bill', 'pack'):
        block = re.search(r'^M\.' + kind + r' = \{\n(.*?)^\}', src, re.M | re.S).group(1)
        tables[kind] = {m[1]: re.findall(r"'([^']+)'", m[2]) for m in re.finditer(r"\['([^']+)'\] = \{([^}]*)\}", block)}
    return tables


def lua_field(src, name):
    m = re.search(r'^\s*' + name + r"\s*=\s*'([^']*)'", src, re.M)
    return m[1] if m else None


def main():
    currencies, vanilla, out = sys.argv[1:4]
    os.makedirs(os.path.join(out, 'mips'), exist_ok=True)
    tables = vanilla_rows(vanilla)
    spec = {'root': ROOT, 'textureTemplate': 'Art/Money/Euro/T_moneyEURO50', 'visual': 'Core/Objects/System/FL_Visual',
            'textures': [], 'denoms': []}
    manifest = {}
    packs = []
    for code in sorted(os.listdir(currencies)):
        path = os.path.join(currencies, code, 'currency.lua')
        if not os.path.isfile(path):
            continue
        src = open(path, encoding='utf-8').read()
        order = int(re.search(r'^\s*order\s*=\s*(\d+)', src, re.M)[1])
        packs.append((order, code, src))
    packs.sort()
    for _, code, src in packs:
        c = lua_field(src, 'code')
        dens = [int(x) for x in re.search(r'^\s*denominations\s*=\s*\{([^}]*)\}', src, re.M)[1].replace(' ', '').split(',') if x]
        base_den = lua_field(src, 'baseDenomination') or 'Object.Property.Denomination.EUR.50'
        tape_base = lua_field(src, 'tapeBase')
        tape_block = re.search(r'^\s*tapeColors\s*=\s*\{(.*?)^\s*\}', src, re.M | re.S)
        tapes = {int(k): v for k, v in re.findall(r"\[(\d+)\]\s*=\s*'([0-9A-Fa-f]{6})'", tape_block[1])} if tape_block else {}
        tex_dir = os.path.join(currencies, code, 'Textures')
        for n in dens:
            tag = f'Object.Property.Denomination.{c}.{n}'
            entry = {'tag': tag, 'code': c, 'n': n, 'bill': tables['bill'][base_den], 'pack': tables['pack'][base_den],
                     'tapeA': linear_color(tape_base) if tape_base else None,
                     'tapeB': linear_color(tapes[n]) if n in tapes else None}
            versions = {}
            for key, file in (('base', f'{c}_{n}.png'), ('uv', f'{c}_{n}_UV.png')):
                png = os.path.join(tex_dir, file)
                if not os.path.isfile(png):
                    if key == 'base':
                        raise FileNotFoundError(png)
                    entry[key] = None
                    continue
                # no "_<digits>" at the end of an asset name: FName would read it as an instance number
                name = f'T_{c}{n}' + ('_UV' if key == 'uv' else '')
                rel = f'{c}/{name}'
                blob = os.path.join(out, 'mips', f'{c}_{name}.bin')
                version = png_version(png)
                stamp = blob + '.version'
                if not (os.path.isfile(blob) and os.path.isfile(stamp) and open(stamp).read() == version):
                    pixels = mips(png)
                    open(blob, 'wb').write(pixels)
                    open(stamp, 'w').write(version)
                spec['textures'].append({'name': rel, 'mips': blob})
                entry[key] = rel
                versions[key] = version
            spec['denoms'].append(entry)
            manifest[tag] = versions
    json.dump(spec, open(os.path.join(out, 'spec.json'), 'w', encoding='utf-8'), indent=1)
    json.dump(manifest, open(os.path.join(out, 'manifest.json'), 'w', encoding='utf-8'), indent=1, sort_keys=True)
    lines = ['-- Generated by tools/gen_materials.py with NewCurrencyCore_Materials_P. Do not edit.',
             "-- The PNG versions (as pngVersion in main.lua) the pak's textures were made from, per denomination.",
             'return {']
    for tag in sorted(manifest):
        fields = ', '.join(f"{k} = '{v}'" for k, v in sorted(manifest[tag].items()))
        lines.append(f"  ['{tag}'] = {{{fields}}},")
    lines.append('}')
    with open(os.path.join(out, 'materials_manifest.lua'), 'w', encoding='utf-8', newline='\n') as f:
        f.write('\n'.join(lines) + '\n')
    made = f', {len(QUALITY)} made, BC1 PSNR {min(QUALITY):.1f}-{max(QUALITY):.1f} dB' if QUALITY else ''
    print(f"{len(spec['denoms'])} denominations, {len(spec['textures'])} textures{made}")


if __name__ == '__main__':
    main()
