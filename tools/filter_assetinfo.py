"""Helpers for tools/build_niagara.sh.

python -I filter_assetinfo.py <in.assetinfo.json> <out.assetinfo.json> <SystemName | Copy=SystemName>...
    Keep only the shader maps of /Game/Art/FX/<SystemName> (and only those asset names). A renamed copy of a system
    (Copy=SystemName, our heap variants) is listed with the shader maps of its original: it has the same scripts.
python -I filter_assetinfo.py --manifest <retoc raw manifest.json> <out manifest.json>
    Keep only package chunks (ids ending in 01) in a retoc unpack-raw manifest.
"""
import json
import sys

if sys.argv[1] == '--manifest':
    m = json.load(open(sys.argv[2], encoding='utf-8'))
    m['chunk_paths'] = {k: v for k, v in m['chunk_paths'].items() if k.endswith('01')}
    json.dump(m, open(sys.argv[3], 'w', encoding='utf-8'), indent=2)
    print('manifest:', ', '.join(v.rsplit('/', 1)[-1] for v in m['chunk_paths'].values()))
else:
    names = {}  # original asset -> the names to list for it
    for s in sys.argv[3:]:
        copy, _, orig = s.partition('=')
        names.setdefault('/Game/Art/FX/' + (orig or copy), []).append('/Game/Art/FX/' + copy)
    d = json.load(open(sys.argv[1], encoding='utf-8'))
    out = [{'ShaderMapHash': e['ShaderMapHash'], 'Assets': [n for a in e['Assets'] if a in names for n in names[a]]}
           for e in d['ShaderCodeToAssets'] if any(a in names for a in e['Assets'])]
    json.dump({'ShaderCodeToAssets': out}, open(sys.argv[2], 'w', encoding='utf-8'), indent=2)
    print(f'{sys.argv[2].rsplit("/", 1)[-1]}: {len(out)} shader maps')
