"""After a Steam update of Cash Cleaner Simulator: bring NewCurrency's paks that hold changed copies of the game's own
assets up to the new build.

Eight paks replace game assets with patched copies of the build they were made from. After an update they keep
replacing the game's new versions, which can lose the developers' changes or break the game:
  NewCurrencyCore_PerfPackInit_P  BP_MoneyPack, BP_MoneyStack          (performance patches)
  NewCurrencyCore_PerfOrders_P    BP_QuestGenerator                    (performance patch)
  NewCurrencyCore_PerfInventoryHint_P  W_InventoryHint                 (inventory prompt timing)
  NewCurrencyCore_PerfCoinRoll_P  BP_MoneyCoinRoll                     (performance patches)
  NewCurrencyCore_Denoms_P        FL_InteractiveObject                 (the packs' denominations; Lua fallback)
  NewCurrencyCore_Materials_P     FL_Visual (+ our materials made from EUR 50 ones; Lua fallback)
  NewCurrencyCore_Niagara_P       NS_MoneyDryer (+ our copies of the heap effects)
  NewCurrencyCore_P               the game's and the engine's fonts with the currency signs
For each pak the stock assets it was made from are listed with their SHA-256 in tools/stock_manifest.json. This tool
extracts the same assets from the installed game and compares:
  unchanged  the pak is still right for the new build and stays;
  changed    the pak is rebuilt from the new stock with the same patches. StoryBuilder refuses a Blueprint whose code
             differs from the one a patch was made for; then the pak is taken out of the game (moved, never deleted:
             build/update-<time>/disabled) and build/zen/<name>.disabled keeps tools/build.sh from deploying it again.
             The game then uses its own asset; the denominations and the materials have Lua fallbacks in the core.
Then build/stock-current (the builders' default stock), the manifest and the core's pak_build.lua stamp are moved to
the new build. Story paks hold only our own assets and are not touched. CCSPerfFix is checked separately (its
known_builds.lua): until then it runs its safe mode on the new build.

Usage (an update needs the game closed; --check and --verify only read it):
  python -I tools/after_update.py --check    which build is installed, which stock assets differ; changes nothing
  python -I tools/after_update.py            update (only when the game is not the stamped build; --force: anyway)
  python -I tools/after_update.py --verify   rebuild every pak from the installed game's stock into a scratch
                                             folder and compare with the installed paks; installs nothing
  python -I tools/after_update.py --init     record the installed game's stock as the one the installed paks
                                             were made from (build/stock-current, the manifest, the stamp)
"""
import datetime
import hashlib
import json
import os
import shutil
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import local_cfg  # noqa: E402  this machine's paths: tools/local.cfg (see tools/env.sh)

CFG = local_cfg.load()
P = local_cfg.P
GAME = local_cfg.require(CFG, 'GAME')
PAKS = GAME + '/Content/Paks'
MODS = PAKS + '/~mods'
TOOLS = local_cfg.require(CFG, 'TOOLS')
LAUNCH = local_cfg.launch(CFG)
RETOC = TOOLS + '/retoc/retoc.exe'
REPAK = TOOLS + '/repak/repak.exe'
SB = P + '/tools/StoryBuilder/bin/Release/net10.0/StoryBuilder.exe'
USMAP = CFG['USMAP']
SH = CFG.get('SH') or shutil.which('sh') or 'C:/Program Files/Git/usr/bin/sh.exe'
B = P + '/build'
MANIFEST = P + '/tools/stock_manifest.json'
STAMP = P + '/core/ue4ss/NewCurrencyCore/Scripts/pak_build.lua'
STAMP_GAME = GAME + '/Binaries/Win64/ue4ss/Mods/NewCurrencyCore/Scripts/pak_build.lua'
FONTS = P + '/core/pak/NewCurrencyCore_P'
PYLIBS = [CFG['PYLIB']]
ZEN = B + '/zen'
STOCK_CUR = B + '/stock-current'
SHADER_HOME = B + '/shader-cache'
# Tests. NC_UPDATE_SANDBOX=<dir>: everything this tool installs or records goes into copies in that folder (the mods,
# build/zen, build/stock-current, the shader cache, the manifest, both stamps, the fonts folder), never into the game
# or the project; such a run may go while the game runs. NC_UPDATE_CHANGED=<pak,...>: those paks count as changed;
# NC_UPDATE_FAIL=<pak,...>: their rebuild fails (the taking-out path).
SANDBOX = os.environ.get('NC_UPDATE_SANDBOX')
if SANDBOX:
    MODS, ZEN, STOCK_CUR, SHADER_HOME = SANDBOX + '/mods', SANDBOX + '/zen', SANDBOX + '/stock-current', SANDBOX + '/shader-cache'
    MANIFEST, STAMP, STAMP_GAME = SANDBOX + '/stock_manifest.json', SANDBOX + '/pak_build.lua', SANDBOX + '/pak_build_game.lua'
    FONTS = SANDBOX + '/core-pak'
TEST_CHANGED = set(filter(None, os.environ.get('NC_UPDATE_CHANGED', '').split(',')))
TEST_FAIL = set(filter(None, os.environ.get('NC_UPDATE_FAIL', '').split(',')))

sys.path.insert(0, P + '/tools')
import game_build  # noqa: E402

C = 'CashCleanerSimulator/Content/'
# pak -> the stock assets (legacy paths without extension) it is made from
PARTS = {
    'NewCurrencyCore_PerfPackInit_P': [C + 'Core/Objects/BP_MoneyPack', C + 'Core/Objects/BP_MoneyStack'],
    'NewCurrencyCore_PerfOrders_P': [C + 'Core/Quests/Generation/BP_QuestGenerator'],
    'NewCurrencyCore_PerfInventoryHint_P': [C + 'Core/UI/HUD/Inventory/W_InventoryHint'],
    'NewCurrencyCore_PerfCoinRoll_P': [C + 'Core/Objects/BP_MoneyCoinRoll'],
    'NewCurrencyCore_Denoms_P': [C + 'Core/Objects/System/FL_InteractiveObject'],
    'NewCurrencyCore_Materials_P': [C + 'Art/Money/Euro/T_moneyEURO50', C + 'Art/Money/MI_MoneyBill_EUR50',
                                    C + 'Art/Money/MI_MoneyPack_EUR50', C + 'Core/Objects/System/FL_Visual'],
    'NewCurrencyCore_Niagara_P': [C + 'Art/FX/NS_MoneyPile', C + 'Art/FX/NS_MoneyPacksPile', C + 'Art/FX/NS_MoneyDryer'],
    'NewCurrencyCore_P': None,  # the fonts: every *.ufont of core/pak/NewCurrencyCore_P, from the game's legacy pak
}


NO_WINDOW = 0x08000000  # CREATE_NO_WINDOW


def say(msg):
    print(msg, flush=True)


def run(args, env=None, check=True):
    """an executable (through LAUNCHER if one is set), its output captured"""
    e = dict(os.environ)
    if env:
        e.update(env)
    r = subprocess.run(LAUNCH + args, capture_output=True, text=True, env=e, errors='replace',
                       creationflags=NO_WINDOW)
    out = (r.stdout or '') + (r.stderr or '')
    if check and r.returncode != 0:
        raise RuntimeError('%s failed (%d): %s' % (os.path.basename(args[0]), r.returncode, out.strip()[-1500:]))
    return out


def script(name, env):
    return run([SH, P + '/tools/' + name], env=env)


def game_running():
    r = subprocess.run(['tasklist', '/FI', 'IMAGENAME eq CashCleanerSim-Win64-Shipping.exe'], capture_output=True,
                       text=True, errors='replace', creationflags=NO_WINDOW)
    return 'CashCleanerSim' in r.stdout


def font_files():
    out = []
    for root, _, files in os.walk(FONTS):
        for f in files:
            if f.endswith('.ufont'):
                out.append(os.path.relpath(os.path.join(root, f), FONTS).replace('\\', '/'))
    return sorted(out)


def asset_files(stock, rel):
    d, base = os.path.split(stock + '/' + rel)
    if not os.path.isdir(d):
        return []
    return sorted(os.path.join(d, f) for f in os.listdir(d) if os.path.splitext(f)[0] == base)


def sha(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for block in iter(lambda: f.read(1 << 20), b''):
            h.update(block)
    return h.hexdigest()


def extract(stock):
    """the stock assets of every part from the installed game into stock/"""
    os.makedirs(stock, exist_ok=True)
    for name, assets in PARTS.items():
        if assets is None:
            args = [REPAK, 'unpack', '-q', '-f', '-o', stock]
            for f in font_files():
                args += ['-i', f]
            run(args + [PAKS + '/CashCleanerSimulator-Windows.pak'])
            continue
        for rel in assets:
            run([RETOC, 'to-legacy', '--no-shaders', '--no-script-objects', '--version', 'UE5_4', '-f',
                 os.path.basename(rel) + '.uasset', PAKS, stock])


def hashes(stock):
    """{pak: {file: sha256}} of the stock; a missing asset has the value None"""
    result = {}
    for name, assets in PARTS.items():
        files = {}
        if assets is None:
            for f in font_files():
                path = stock + '/' + f
                files[f] = sha(path) if os.path.isfile(path) else None
        else:
            for rel in assets:
                found = asset_files(stock, rel)
                if not found:
                    files[rel] = None
                for path in found:
                    files[os.path.relpath(path, stock).replace('\\', '/')] = sha(path)
        result[name] = files
    return result


def pack_zen(legacy, name, out):
    os.makedirs(out, exist_ok=True)
    os.makedirs(B + '/empty', exist_ok=True)
    run([RETOC, 'to-zen', '--version', 'UE5_4', legacy, out + '/' + name + '.utoc'])
    run([REPAK, 'pack', '--version', 'V11', '--mount-point', '../../../', '-q', B + '/empty', out + '/' + name + '.pak'])
    run([RETOC, 'verify', out + '/' + name + '.utoc'])


def build(name, stock, out, work, shaders):
    """the pak made from stock/ into out/ (raises when a patch refuses the stock); shaders: the folder of the
    game's shader libraries (build_niagara.sh extracts them there when it is empty)"""
    os.makedirs(out, exist_ok=True)
    if name in TEST_FAIL:
        raise RuntimeError('test: NC_UPDATE_FAIL')
    if name == 'NewCurrencyCore_PerfPackInit_P':
        script('build_perfpack.sh', {'STOCK': stock, 'OUT': out})
    elif name == 'NewCurrencyCore_PerfOrders_P':
        rel = PARTS[name][0] + '.uasset'
        run([SB, 'perf-orders', stock + '/' + rel, USMAP, work + '/orders/' + rel])
        pack_zen(work + '/orders', name, out)
    elif name == 'NewCurrencyCore_PerfInventoryHint_P':
        rel = PARTS[name][0] + '.uasset'
        run([SB, 'perf-inventory-hints', stock + '/' + rel, USMAP, work + '/hints/' + rel])
        pack_zen(work + '/hints', name, out)
    elif name == 'NewCurrencyCore_PerfCoinRoll_P':
        rel = PARTS[name][0] + '.uasset'
        run([SB, 'perf-coin-roll', stock + '/' + rel, USMAP, work + '/roll-scale/' + rel])
        run([SB, 'parallel-coin-roll', work + '/roll-scale/' + rel, USMAP, work + '/roll/' + rel])
        pack_zen(work + '/roll', name, out)
    elif name == 'NewCurrencyCore_Denoms_P':
        script('build_denoms.sh', {'TPL': stock, 'OUT': out})
    elif name == 'NewCurrencyCore_Materials_P':
        run([SH, P + '/tools/build_materials.sh', P + '/currencies'], env={'TPLROOT': stock, 'OUT': out})
    elif name == 'NewCurrencyCore_Niagara_P':
        script('build_niagara.sh', {'LEGACY': stock, 'SHADERS': shaders, 'OUT': out})
    elif name == 'NewCurrencyCore_P':
        lib = next((d for d in PYLIBS if os.path.isdir(d + '/fontTools')), None)
        if not lib:
            raise RuntimeError('fontTools not found (looked in %s)' % ', '.join(PYLIBS))
        fonts = work + '/fonts'
        for f in font_files():
            os.makedirs(os.path.dirname(fonts + '/' + f), exist_ok=True)
            shutil.copy2(stock + '/' + f, fonts + '/' + f)
        r = subprocess.run([sys.executable, '-I', P + '/tools/font_signs.py', lib, fonts, fonts], capture_output=True,
                           text=True, errors='replace', creationflags=NO_WINDOW)
        if r.returncode != 0:
            raise RuntimeError('font_signs.py failed: ' + (r.stdout + r.stderr).strip()[-1500:])
        run([REPAK, 'pack', '--version', 'V11', '--mount-point', '../../../', '-q', fonts, out + '/' + name + '.pak'])
        shutil.copytree(fonts, out + '/fonts', dirs_exist_ok=True)


def files_of(name, folder):
    return sorted(f for f in os.listdir(folder) if os.path.splitext(f)[0] == name
                  and os.path.splitext(f)[1] in ('.pak', '.utoc', '.ucas')) if os.path.isdir(folder) else []


def chunks(utoc):
    """the container's chunks (id, hash, size, path), sorted: retoc does not always write them in the same order"""
    lines = run([RETOC, 'list', '--path', '--size', '--hash', utoc]).splitlines()
    return sorted(' '.join(line.split()[1:]) for line in lines if line.strip())


FONT_CHECK = r"""
import os, sys
from fontTools.ttLib import TTFont
a_root, b_root = sys.argv[1], sys.argv[2]
signs = [0x20BD, 0x20B4, 0x20B8, 0x058F, 0x20C5, 0x0141, 0x0142]
bad = []
for root, _, files in os.walk(a_root):
    for f in files:
        if not f.endswith('.ufont'):
            continue
        rel = os.path.relpath(os.path.join(root, f), a_root)
        a, b = TTFont(os.path.join(a_root, rel), lazy=True), TTFont(os.path.join(b_root, rel), lazy=True)
        ca, cb = a.getBestCmap(), b.getBestCmap()
        ok = set(ca) == set(cb)
        for cp in signs:
            if not ok or cp not in ca:
                continue
            ga, gb, xa, xb = a['glyf'], b['glyf'], a['glyf'][ca[cp]], b['glyf'][cb[cp]]
            if xa.isComposite() or xb.isComposite():
                ok = xa.isComposite() == xb.isComposite() and [(c.glyphName, c.x, c.y) for c in xa.components] == \
                    [(c.glyphName, c.x, c.y) for c in xb.components]
            else:
                pa, ea, _ = xa.getCoordinates(ga)
                pb, eb, _ = xb.getCoordinates(gb)
                ok = list(pa) == list(pb) and list(ea) == list(eb)
            ok = ok and a['hmtx'].metrics[ca[cp]][0] == b['hmtx'].metrics[cb[cp]][0]
        if not ok:
            bad.append(rel)
print('BAD ' + ', '.join(bad) if bad else 'OK')
"""


def compare(name, out):
    """how the pak made in out/ compares with the installed one"""
    made, installed = files_of(name, out), files_of(name, MODS)
    if not made or [os.path.splitext(f)[1] for f in made] != [os.path.splitext(f)[1] for f in installed]:
        return 'DIFFERS from the installed pak (other files)'
    if all(sha(out + '/' + f) == sha(MODS + '/' + f) for f in made):
        return 'identical to the installed pak'
    if os.path.isfile(out + '/' + name + '.utoc'):
        if chunks(out + '/' + name + '.utoc') == chunks(MODS + '/' + name + '.utoc'):
            return 'same content as the installed pak (its chunks in another order)'
        return 'DIFFERS from the installed pak'
    if name == 'NewCurrencyCore_P':
        # the fonts' bytes depend on the order the signs were once added in; what counts is the glyphs
        lib = next((d for d in PYLIBS if os.path.isdir(d + '/fontTools')), None)
        env = dict(os.environ, PYTHONPATH=lib or '')
        r = subprocess.run([sys.executable, '-c', FONT_CHECK, FONTS, out + '/fonts'], capture_output=True, text=True,
                           errors='replace', env=env, creationflags=NO_WINDOW)
        if r.stdout.strip() == 'OK':
            return 'equivalent to the installed fonts (same characters, the same currency sign glyphs)'
        return 'DIFFERS from the installed fonts: ' + (r.stdout + r.stderr).strip()[-300:]
    return 'DIFFERS from the installed pak'


def stamp(build_id):
    for path in (STAMP, STAMP_GAME):
        if not os.path.isdir(os.path.dirname(path)):
            continue
        with open(path, 'w', encoding='utf-8', newline='\n') as f:
            f.write('-- Written by NewCurrency tools/game_build.py: the game build the paks were made from (their copies of\n'
                    "-- the game's Blueprints and tables). NewCurrencyCore warns when the game is another build.\n")
            f.write("return {id = '%s', made = '%s'}\n" % (build_id, datetime.date.today().isoformat()))


def move_into(src, dst_dir):
    os.makedirs(dst_dir, exist_ok=True)
    target = os.path.join(dst_dir, os.path.basename(src))
    shutil.move(src, target)
    return target


def main():
    # below normal priority for this tool and every process it starts (they inherit it): the game keeps its CPU
    try:
        import ctypes
        ctypes.windll.kernel32.SetPriorityClass(ctypes.windll.kernel32.GetCurrentProcess(), 0x4000)
    except Exception:  # noqa: BLE001
        pass
    mode = sys.argv[1] if len(sys.argv) > 1 else 'update'
    if mode not in ('--check', '--verify', '--init', '--force', 'update'):
        sys.exit(__doc__)
    if mode in ('update', '--force') and not SANDBOX and game_running():
        sys.exit('the game is running: close it first')
    current = game_build.identify(GAME + '/..')
    stamped = game_build.stamped(STAMP) if os.path.isfile(STAMP) else None
    manifest = json.load(open(MANIFEST, encoding='utf-8')) if os.path.isfile(MANIFEST) else None
    say('installed game build: ' + current)
    say('paks made for:        ' + str(stamped))
    if mode == 'update' and current == stamped:
        say('the paks were made for this build: nothing to do (--force rebuilds the changed parts anyway)')
        return
    if mode in ('--check', 'update', '--force') and not manifest:
        sys.exit('no tools/stock_manifest.json: run --init on the build the installed paks were made from')

    tag = datetime.datetime.now().strftime('%Y%m%d-%H%M%S')
    work = '%s/update-%s' % (B, tag)
    stock = work + '/stock'
    say('extracting the stock assets into ' + stock)
    extract(stock)
    now = hashes(stock)

    if mode == '--init':
        if os.path.isdir(STOCK_CUR):
            move_into(STOCK_CUR, work + '/archive')
        shutil.copytree(stock, STOCK_CUR)
        json.dump({'build': current, 'recorded': tag, 'parts': now}, open(MANIFEST, 'w', encoding='utf-8'), indent=1)
        stamp(current)
        say('recorded: build/stock-current, tools/stock_manifest.json and the stamp now name this build')
        return

    report = []
    if mode == '--verify':
        for name in PARTS:
            out = work + '/out/' + name
            try:
                build(name, stock, out, work + '/work/' + name, B + '/shader-cache')
                report.append((name, compare(name, out)))
            except Exception as e:  # noqa: BLE001
                report.append((name, 'FAILED: %s' % e))
        say('\n'.join('%-32s %s' % r for r in report))
        say('(work folder %s)' % work)
        return

    changed = {name: [f for f in set(files) | set(manifest['parts'].get(name, {}))
                      if files.get(f) != manifest['parts'].get(name, {}).get(f)] for name, files in now.items()}
    for name in TEST_CHANGED:
        changed[name] = changed.get(name) or ['(test: NC_UPDATE_CHANGED)']
    for name in PARTS:
        say('%-32s %s' % (name, ('changed: ' + ', '.join(sorted(os.path.basename(f) for f in changed[name])))
                          if changed[name] else 'unchanged'))
    if mode == '--check':
        return

    rebuilt, disabled = [], []
    for name in PARTS:
        if not changed[name]:
            continue
        out = work + '/out/' + name
        try:
            build(name, stock, out, work + '/work/' + name, work + '/shader-cache')
            rebuilt.append(name)
        except Exception as e:  # noqa: BLE001
            disabled.append((name, str(e).splitlines()[0][:300] if str(e) else type(e).__name__))
    # install what was rebuilt: the old files go to the work folder first (copies of the installed ones)
    for name in rebuilt:
        out = work + '/out/' + name
        for folder in (MODS, ZEN):
            for f in files_of(name, folder):
                os.makedirs(work + '/archive/' + os.path.basename(folder), exist_ok=True)
                shutil.copy2(folder + '/' + f, work + '/archive/' + os.path.basename(folder) + '/' + f)
        for f in files_of(name, out):
            shutil.copy2(out + '/' + f, MODS + '/' + f)
            shutil.copy2(out + '/' + f, ZEN + '/' + f)
        for side in (name + '.json', name + '.count'):
            if os.path.isfile(out + '/' + side):
                shutil.copy2(out + '/' + side, ZEN + '/' + side)
        if name == 'NewCurrencyCore_P':
            move_into(FONTS, work + '/archive/core-pak')
            shutil.copytree(out + '/fonts', FONTS)
        marker = ZEN + '/' + name + '.disabled'
        if os.path.isfile(marker):
            move_into(marker, work + '/archive')
    # take out what could not be rebuilt: the game uses its own assets
    for name, why in disabled:
        for f in files_of(name, MODS):
            move_into(MODS + '/' + f, work + '/disabled')
        with open(ZEN + '/' + name + '.disabled', 'w', encoding='utf-8') as f:
            f.write('not rebuilt for %s: %s\n' % (current, why))
    if os.path.isdir(work + '/shader-cache'):
        if os.path.isdir(SHADER_HOME):
            move_into(SHADER_HOME, work + '/archive')
        shutil.move(work + '/shader-cache', SHADER_HOME)
    # the new build's stock becomes the current one (for the parts that are right for it)
    if os.path.isdir(STOCK_CUR):
        move_into(STOCK_CUR, work + '/archive')
    shutil.copytree(stock, STOCK_CUR)
    keep = {name: (manifest['parts'].get(name, {}) if name in dict(disabled) else now[name]) for name in PARTS}
    json.dump({'build': current, 'recorded': tag, 'parts': keep}, open(MANIFEST, 'w', encoding='utf-8'), indent=1)
    stamp(current)
    say('rebuilt and installed: ' + (', '.join(rebuilt) or 'nothing'))
    for name, why in disabled:
        say('TAKEN OUT (the game uses its own asset): %s: %s' % (name, why))
    say('old files: %s/archive; the stamp names the new build. CCSPerfFix stays in its safe mode until this build is '
        'checked (ccsperf build).' % work)
    if disabled or rebuilt:
        say('NewCurrencyCore Lua and the other parts are unchanged: run tools/build.sh --deploy only for other changes.')


if __name__ == '__main__':
    main()
