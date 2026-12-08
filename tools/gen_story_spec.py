"""Build spec for tools/StoryBuilder from a currency pack's story/STORY.md (dialogue texts) and
story/quests.json (quest data: currency code, exchange table for the endless orders, quests, clients).

Usage: python -I gen_story_spec.py <story dir> <out spec.json> <out story_data.lua> [--legacy] [--lang=en]
--lang=en: the English edition: dialogue texts from story/STORY_EN.md, the other texts (speakers, quest and client
names, the compendium, the currency's "any" name and its format in rule texts) from story/en.json; the structure,
assets and text keys are the same, so the English and the Russian story paks are interchangeable.
--legacy: an earlier edition of a story (story/legacy/), built only so that saves referring to its assets keep
them: clients, dialogues and quest presets, no validation rules (the current edition has them); its Lua data is
not used by NewCurrencyCore.

STORY.md format: a quest is a "## ... (EnglishName)" section; inside it the bold markers of MARKERS (the
Russian words for start, hand-over and finale) start lists of "- Speaker: text" lines. "a | b" gives the player two reply options.
STORY_EN.md: the same with "**Start**", "**Complete**", "**Finale**" and, for the endless orders,
"**<Speaker>: titles / start / complete / cancel**".
Emoji characters become <img id="emoji-..."/> using the table at the end of STORY.md.
"""
import json
import os
import re
import sys

STORY_DIR, OUT, LUA_OUT = sys.argv[1], sys.argv[2], sys.argv[3]
LEGACY = '--legacy' in sys.argv[4:]
LANG = next((a.split('=', 1)[1] for a in sys.argv[4:] if a.startswith('--lang=')), 'ru')
data = json.load(open(os.path.join(STORY_DIR, 'quests.json'), encoding='utf-8'))
CODE = data['code']
EX = data['exchange']
# the compendium's frame labels are drawn into its board texture, the same for every language
LABEL_FORMAT = EX.get('format')
md = open(os.path.join(STORY_DIR, 'STORY.md' if LANG == 'ru' else f'STORY_{LANG.upper()}.md'),
          encoding='utf-8').read().splitlines()
if LANG != 'ru':
    ov = json.load(open(os.path.join(STORY_DIR, f'{LANG}.json'), encoding='utf-8'))
    data['speakers'] = ov['speakers']
    EX['anyName'] = ov['anyName']
    EX['format'] = ov.get('format', EX.get('format'))
    for q in data['quests']:
        q['name'] = ov['quests'][q['id']]
    for c in data['clients']:
        oc = ov['clients'][c['id']]
        c['name'] = oc['name']
        if 'orders' in c:
            c['orders']['speaker'] = oc['speaker']
    if 'compendium' in data:
        for field in ('name', 'description', 'title'):
            data['compendium'][field] = ov['compendium'][field]

# section markers of an edition in another language, as the Russian ones
MARKERS = {'Start': 'Начало', 'Complete': 'Сдача', 'Finale': 'Развязка'}
ENDLESS = {'titles': 'названия', 'start': 'начало', 'complete': 'сдача', 'cancel': 'отмена'}


def marker(name):
    if LANG == 'ru':
        return name
    if name in MARKERS:
        return MARKERS[name]
    m = re.match(r'^(.+): (titles|start|complete|cancel)$', name)
    return f'{m.group(1)}: {ENDLESS[m.group(2)]}' if m else name

ROOT = data['contentRoot']
NS = data['textNamespace']
OBJ = '/Game/Core/Objects/'
TYPOGRAPHY = '—–…«»“”„‘’'


def asset_path(name):
    return f'{ROOT}/{name}.{name}'


# emoji table: | 👋 | `emoji-waving` |
emoji = {}
for line in md:
    m = re.match(r'\|\s*(\S+)\s*\|\s*`(emoji-[\w-]+)`\s*\|', line)
    if m:
        emoji[m.group(1)] = m.group(2)


def rich(text):
    for ch, ident in emoji.items():
        text = text.replace(' ' + ch, f' <img id="{ident}"/>').replace(ch, f'<img id="{ident}"/>')
    bad = [c for c in text if c in TYPOGRAPHY]
    if bad:
        raise SystemExit(f'typographic symbol {bad} in: {text}')
    if '*' in text:  # the messenger has no bold style: asterisks would be shown as they are
        raise SystemExit(f'asterisk in: {text}')
    return text


# sections: English name in the heading -> {part -> [(speaker, [texts])]}
sections, current, part = {}, None, None
for line in md:
    h = re.match(r'^##\s+.*\(([^)]+)\)\s*$', line)
    if h:
        current, part = h.group(1), '*'
        sections[current] = {}
        continue
    if line.startswith('## '):
        current = None
        continue
    if current is None:
        continue
    b = re.match(r'^\*\*([^*.]+)\.?\*\*', line)
    if b:
        part = marker(b.group(1).strip())
        continue
    c = re.match(r'^- ([^:]+): (.+)$', line)
    if c and c.group(1) in data['speakers']:
        sections[current].setdefault(part, []).append((c.group(1), [t.strip() for t in c.group(2).split(' | ')]))
    elif part.endswith('названия') and line.startswith('- '):  # plain list (quest names)
        sections[current].setdefault(part, []).append(('', [line[2:].strip()]))

clients = {c['id']: c for c in data['clients']}


def client_path(cid):
    c = clients[cid]
    return c.get('path') or asset_path(c['asset'])


def dialogue(asset, client, lines, urgent=True):
    cues = []
    for i, (speaker, texts) in enumerate(lines):
        who = data['speakers'][speaker]
        if who != 'Player' and who != client:
            raise SystemExit(f'{asset}: line {i + 1} by {speaker}, but the chat belongs to {client}')
        cues.append({'type': 'Player' if who == 'Player' else 'Client',
                     'texts': [{'key': f'{asset}_{i + 1:02d}_{k + 1}', 'text': rich(t)} for k, t in enumerate(texts)]})
    if not cues:
        raise SystemExit(f'{asset}: no lines')
    return {'asset': asset, 'client': client_path(client), 'urgent': urgent, 'cues': cues}


def english(qid):
    return re.sub(r'(?<!^)(?=[A-Z])', ' ', qid)


def find_section(name):
    norm = lambda x: re.sub(r'\bthe\b|\s', '', x.lower())
    for k in sections:
        if norm(k) == norm(name):
            return sections[k]
    raise SystemExit(f'STORY.md has no section "({name})"; found: {list(sections)}')


spec = {'contentRoot': ROOT, 'textNamespace': NS, 'textures': [], 'clients': [], 'dialogues': [], 'quests': []}
FINISH = {'сдача': ['Quest.Resolution.Succeeded'],
          'отмена': ['Quest.Resolution.Canceled', 'Quest.Resolution.Failed', 'Quest.Resolution.TimeOut']}
for c in data['clients']:
    if 'asset' not in c:
        continue
    spec['textures'].append(c['texture'])
    client = {'asset': c['asset'], 'name': c['name'], 'icon': asset_path(c['texture']), 'tags': c['tags']}
    o = c.get('orders')
    if o:
        # generated orders of this client: quest names, start and finish messages (one line each)
        sec = find_section('Endless Orders')

        def part(kind, sec=sec, who=o['speaker']):
            if not sec.get(f'{who}: {kind}'):
                raise SystemExit(f'STORY.md: no "{who}: {kind}" in Endless Orders')
            return sec[f'{who}: {kind}']
        names = [{'key': f'{c["asset"]}_Name_{i + 1}', 'text': t[0]} for i, (_, t) in enumerate(part('названия'))]
        start = []
        for i, line in enumerate(part('начало')):
            d = dialogue(f'DA_Dialogue_{CODE}_Order_{c["id"]}_Start_{i + 1}', c['id'], [line], urgent=False)
            spec['dialogues'].append(d)
            start.append(asset_path(d['asset']))
        finish = {}
        for kind, resolutions in FINISH.items():
            charts = []
            for i, line in enumerate(part(kind)):
                d = dialogue(f'DA_Dialogue_{CODE}_Order_{c["id"]}_{"Success" if kind == "сдача" else "Cancel"}_{i + 1}',
                             c['id'], [line], urgent=False)
                spec['dialogues'].append(d)
                charts.append(asset_path(d['asset']))
            for r in resolutions:
                finish[r] = charts
        client['orders'] = {'minLevel': o['minLevel'], 'weight': o['weight'], 'rewardMultiplier': o['rewardMultiplier'],
                            'questTypes': o['questTypes'], 'names': names, 'start': start, 'finish': finish}
    spec['clients'].append(client)


for q in data['quests']:
    sec = find_section(english(q['id']))
    start = dialogue(q['asset'].replace('DA_Quest_', 'DA_Dialogue_'), q['client'], sec.get('Начало', []))
    done = dialogue(q['asset'].replace('DA_Quest_', 'DA_Dialogue_') + '_Success', q['client'], sec.get('Сдача', []))
    spec['dialogues'] += [start, done]
    def generator(g):
        # "inner": generators run for every object of this one (e.g. 100 bills in every pack)
        tags = [{'selector': t[0], 'count': 1,
                 'tags': [x if x.startswith('Object.') else 'Object.Property.Denomination.' + x for x in t[1:]]}
                for t in g.get('tags', [])]
        return {'class': f'{OBJ}{g["class"]}.{g["class"]}_C', 'count': g['count'],
                'modifiers': g.get('modifiers', {}), 'tags': tags, 'inner': [generator(x) for x in g.get('inner', [])]}

    def mix(m):
        # "mix": a few bills of every denomination, one generator each (Random would not promise all)
        return [generator({'class': 'BP_MoneyBill', 'count': m['count'], 'modifiers': m.get('modifiers', {}),
                           'tags': [['All', f'{CODE}.{n}']]}) for n in data['denominations']]

    containers = [{'class': f'{OBJ}{c["class"]}.{c["class"]}_C', 'count': [c['count'], c['count']],
                   'modifiers': c.get('modifiers', {}),
                   'generators': [generator(g) for g in c['generators']] + (mix(c['mix']) if 'mix' in c else [])}
                  for c in q['containers']]
    spec['quests'].append({
        'asset': q['asset'], 'name': {'key': q['asset'] + '_Name', 'text': q['name']},
        'tags': [q['tag'], 'Quest.Property.NonDiscardable'], 'client': client_path(q['client']),
        'difficulty': q['difficulty'], 'reputation': q['reputation'], 'crypto': q['crypto'],
        'currency': f'Object.Property.Denomination.{CODE}', 'value': q['value'], 'rules': q['rules'],
        'startDialogue': asset_path(start['asset']), 'successDialogue': asset_path(done['asset']),
        'containers': containers})

# Validation rules of the pack for the converted pound orders: StoryBuilder writes DA_<CODE>_ValidationRules
# with these only, NewCurrencyCore adds them to the game's DA_ValidationData at start. Each is a copy of
# the pound rule with the pound tags replaced by the pack's (exchange table in quests.json).
DEN = EX['bills']
SUPPLY = data.get('orderSupply')
FROM = 'Object.Property.Denomination.' + EX['from']
CUR = 'Object.Property.Denomination.' + CODE
low, from_low = CODE.lower(), EX['from'].lower()
tag_map = {FROM: CUR, **{f'{FROM}.{k}': f'{CUR}.{v}' for k, v in DEN.items()}}
rules = []
targets = [('', None), *DEN.items()]
if SUPPLY:
    targets += [('5', n) for n in data['denominations'] if n not in DEN.values()]
for kind in ('bills', 'packs', 'blocks'):
    for suffix, nominal in targets:
        what = EX['format'].format(n=nominal) if nominal is not None else EX['anyName']
        if LANG == 'ru':
            desc = {'bills': f'В <terms>{what}</> купюрах',
                    'packs': f'Перетянуто <terms>ремешком в пачках</> из <terms>{what}</> купюр',
                    'blocks': f'Упаковано <terms>в плёнку блоками</> из <terms>{what}</> купюр'}[kind]
        else:  # the game's own English texts of the pound rules
            desc = {'bills': f'In <terms>{what}</> bills',
                    'packs': f'Bound with <terms>a strap in packs</> of <terms>{what}</> bills',
                    'blocks': f'Wrapped in <terms>plastic in blocks</> of <terms>{what}</> bills'}[kind]
        to = f'{kind}-{low}{nominal if nominal is not None else ""}'
        rule = {'from': f'{kind}-{from_low}{suffix}', 'to': to,
                'description': {'key': 'Rule_' + to, 'text': rich(desc)}}
        if SUPPLY:
            rule['targetTag'] = f'{CUR}.{nominal}' if nominal is not None else CUR
            if suffix and nominal != DEN[suffix]:
                rule['tagOverride'] = {'from': f'{FROM}.{suffix}', 'to': rule['targetTag']}
        rules.append(rule)
spec['rules'] = {'asset': f'DA_{CODE}_ValidationRules', 'tags': tag_map, 'items': rules}

for m in data['messages']:
    sec = find_section(m['section'])
    lines = sec.get(m['part'], []) if 'part' in m else [l for p in sec.values() for l in p]
    spec['dialogues'].append(dialogue(m['asset'], m['client'], lines))

# The pack's banknote compendium: a copy of the game's World Banknote Compendium class with its own name, collection
# tag and market product (a market data asset with that one product, added to the game's market at start). The
# product id is fixed per currency (the market keeps stock by id); each part below 0x80000000 for Lua.
COMPENDIUM = None
if 'compendium' in data:
    cmp_ = data['compendium']
    for field in ('name', 'description', 'title'):
        bad = [ch for ch in cmp_[field] if ch in TYPOGRAPHY]
        if bad:
            raise SystemExit(f'compendium {field}: typographic characters {bad}')
    digest = __import__('hashlib').md5(f'NewCurrency compendium {CODE}'.encode()).digest()
    guid = [int.from_bytes(digest[i:i + 4], 'little') & 0x7FFFFFFF for i in range(0, 16, 4)]
    # Layout: two frames (face, back) per denomination, the smaller half of the denominations in the left pair of
    # columns, the rest in the right one, each column centred. Pixels of the game's 2048x2048 board texture
    # (T_AllMoneyCompendium_test: frames 436x173, 441x179 with the dotted border, columns at x 301.5/755.5 and
    # 1292.5/1746.5, rows from y 313 to 1966) and the same place on the board in the actor's space (Y, Z): the UVs
    # of the board's face in SM_AllCompendium (Y 53.877..-53.877 for u 0..1, Z 45.864..-56.706 for v 0.0477..1).
    # The game's frame components lie there to 1-4 px (their place in the actor's space includes the offset of their
    # parent 'Scene', Y -0.25 Z +1.01; an earlier fit without it put every bill 19 px low and up to 6 px left).
    def board_y(x): return round(53.87751 - 0.05261442 * x, 3)
    def board_z(y): return round(51.00509 - 0.05259329 * y, 3)
    dens = data['denominations']
    left = (len(dens) + 1) // 2
    # Vertical faces (the tenge's, art/compose.json rotateFront: turned sideways in the bill texture): the face
    # frame stands, turned by 'turn' degrees counterclockwise on the board (rotateFront 270 puts the face's top
    # to the right: turned back by 90), with its back lying below it; the smaller half of the denominations in
    # the upper row.
    compose = os.path.join(STORY_DIR, '..', 'art', 'compose.json')
    rotate_front = json.load(open(compose, encoding='utf-8')).get('rotateFront', 0) if os.path.exists(compose) else 0
    turn = {90: -90, 270: 90}.get(int(rotate_front))

    # frame label: the sign where the currency's format puts it ("₽ 5", "10 zł"), a space between
    def label(n):
        fmt = cmp_.get('label') or LABEL_FORMAT or data['sign'] + '{n}'
        return f"{n} {data['sign']}" if fmt.startswith('{n}') else f"{data['sign']} {n}"
    frames = []
    for col, part in ((0, dens[:left]), (1, dens[left:])) if not turn else ():
        pitch = min(300, (1966 - 313 - 173) / max(1, len(part) - 1))
        top = 313 + ((1966 - 313) - ((len(part) - 1) * pitch + 173)) / 2
        for row, n in enumerate(part):
            y = top + 86.5 + row * pitch
            for side, x in ((1, (301.5, 1292.5)[col]), (2, (755.5, 1746.5)[col])):
                frames.append({'tag': f'Object.Property.Denomination.{CODE}.{n}', 'label': label(n),
                               'side': side, 'px': [x, round(y, 1)], 'y': board_y(x), 'z': board_z(y)})
    if turn:
        FW, FH, GAP_X, GAP_FB, GAP_ROW = 441, 179, 34, 26, 80
        rows = [r for r in (dens[:left], dens[left:]) if r]
        unit = FW + GAP_FB + FH
        top = (313 + 1966) / 2 - (len(rows) * unit + (len(rows) - 1) * GAP_ROW) / 2
        for r, part in enumerate(rows):
            x0 = 1024 - (len(part) * FW + (len(part) - 1) * GAP_X) / 2 + FW / 2
            y0 = top + r * (unit + GAP_ROW)
            for i, n in enumerate(part):
                x = x0 + i * (FW + GAP_X)
                for side, y, extra in ((1, y0 + FW / 2, {'vertical': True, 'turn': turn}), (2, y0 + FW + GAP_FB + FH / 2, {})):
                    frames.append({'tag': f'Object.Property.Denomination.{CODE}.{n}', 'label': label(n), 'side': side,
                                   'px': [round(x, 1), round(y, 1)], 'y': board_y(x), 'z': board_z(y), **extra})
    COMPENDIUM = {
        'asset': f'BP_{CODE}_Compendium',
        'tag': f'Object.Specific.{CODE}MoneyCompendium',
        'name': {'key': f'{CODE}_Compendium_Name', 'text': cmp_['name']},
        'description': {'key': f'{CODE}_Compendium_Description', 'text': cmp_['description'].replace('\n', '\r\n')},
        'market': {'asset': f'DA_{CODE}_Market', 'productId': guid, 'price': cmp_.get('price', 100)},
        'poster': f'{CODE}_Compendium.png',
        'frames': frames,
        'count': len(dens),  # complete denominations at which the board plays "collect all" (the game's: 14)
    }
    spec['compendium'] = COMPENDIUM

# Lua data for NewCurrencyCore (Currencies/<CODE>/story_data.lua): what the runtime needs to drive the chain.
NL, BS = chr(10), chr(92)


def lua(v, ind=''):
    if isinstance(v, dict):
        return '{' + NL + ''.join(f'{ind}  {k} = {lua(x, ind + "  ")},' + NL for k, x in v.items()) + ind + '}'
    if isinstance(v, list):
        return '{' + ', '.join(lua(x, ind) for x in v) + '}'
    if isinstance(v, bool):
        return 'true' if v else 'false'
    if isinstance(v, (int, float)):
        return repr(v)
    return "'" + str(v).replace("'", BS + "'") + "'"


runtime = {
    'startReputation': data['startReputation'],
    'firstDelay': [20, 40], 'delayBetween': [200, 300], 'resumeDelay': [60, 90],
    'quests': [{'id': q['id'], 'preset': asset_path(q['asset']), 'tag': q['tag'], 'rules': q['rules']} for q in data['quests']],
    'messages': [{'id': m['id'], 'chart': asset_path(m['asset']), 'client': client_path(m['client']),
                  'afterQuest': next((q['tag'] for q in data['quests'] if q['id'] == m['afterQuest']), '') if 'afterQuest' in m else '',  # (a legacy edition may keep only some quests: its Lua data is not used)
                  'afterEvent': m.get('afterEvent', ''), 'delay': m['delay'], 'event': m['event']} for m in data['messages']],
    'randomClients': [{'path': client_path(c['id']), 'tag': c['tags'][0], 'minLevel': data['startReputation'],
                       'weight': c.get('orders', {}).get('weight', 5)}
                      for c in data['clients'] if 'Client.Type.Random' in c.get('tags', [])],
    'unlockEvent': data['messages'][0]['event'],
    # the chain is done when this world event is set (a save that finished an earlier edition gets no quests)
    'doneEvent': data.get('doneEvent', ''),
    # generated orders of these clients are converted from pounds to the pack's currency
    'orderClients': [client_path(c['id']) for c in data['clients'] if 'orders' in c],
    'exchange': {'code': CODE, 'from': EX['from'], 'factor': EX['factor'],
                 'bills': {f"['{k}']": v for k, v in DEN.items()}, 'small': EX.get('small', [])},
    # the pack's validation rules: cooked asset and the rule names to add to the game's validation data
    'rulesAsset': asset_path(spec['rules']['asset']),
    'rules': [r['to'] for r in spec['rules']['items']],
}
if SUPPLY:
    runtime['orderSupply'] = SUPPLY
if COMPENDIUM:
    g = COMPENDIUM['market']['productId']
    runtime['compendium'] = {
        'class': f"{ROOT}/{COMPENDIUM['asset']}.{COMPENDIUM['asset']}_C",
        'market': asset_path(COMPENDIUM['market']['asset']),
        'productId': {'A': g[0], 'B': g[1], 'C': g[2], 'D': g[3]},
        'title': data['compendium']['title'],
        'poster': COMPENDIUM['poster'],
        # the frame of each denomination and side (1 face, 2 back) in the board's space
        'frames': [{'tag': f['tag'], 'side': f['side'], 'y': f['y'], 'z': f['z'], **({'turn': f['turn']} if 'turn' in f else {})}
                   for f in COMPENDIUM['frames']],
    }
open(LUA_OUT, 'w', encoding='utf-8', newline=NL).write(
    '-- Generated by tools/gen_story_spec.py from story/quests.json: do not edit by hand.' + NL
    + 'return ' + lua(runtime) + NL)
print('lua data:', LUA_OUT)

if LEGACY:
    spec.pop('rules', None)  # the current edition's rules asset has the same name
os.makedirs(os.path.dirname(os.path.abspath(OUT)), exist_ok=True)
json.dump(spec, open(OUT, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
print(f'{OUT}: {len(spec["quests"])} quests, {len(spec["dialogues"])} dialogues '
      f'({sum(len(d["cues"]) for d in spec["dialogues"])} lines), {len(spec["clients"])} clients, emoji {len(emoji)}')
for d in spec['dialogues']:
    print(f'  {d["asset"]}: {len(d["cues"])} lines, client {d["client"].rsplit(".", 1)[-1]}')
