"""Identity of the installed game build, the same as game_build.lua of NewCurrencyCore and CCSPerfFix computes in
the game: the shipping exe's PE header (link time stamp, image size, checksum) and the sizes of the game's own
containers in Content/Paks (a content-only Steam update can leave the exe as it was).

Usage:
  python -I game_build.py <game dir>                      print the identity
  python -I game_build.py <game dir> --stamp <out.lua>    write NewCurrencyCore's pak_build.lua: the build the paks
                                                         were made from (run it when the paks are rebuilt from this
                                                         build's own assets, not when only Lua changed)
  python -I game_build.py <game dir> --check <pak_build.lua>
                                                         exit 1 and say so when the game is not the stamped build
"""
import datetime
import os
import re
import struct
import sys

# The DLC's container is not in it (2026-11-29): players without the DLC have none, and their identity differed
# from the same build with it. The mods copy nothing from it.
CONTAINERS = [
    'CashCleanerSimulator-Windows.utoc', 'CashCleanerSimulator-Windows.ucas', 'CashCleanerSimulator-Windows.pak',
    'global.utoc', 'global.ucas',
]


def identify(game):
    root = os.path.join(game, 'CashCleanerSimulator') if os.path.isdir(os.path.join(game, 'CashCleanerSimulator')) else game
    with open(os.path.join(root, 'Binaries', 'Win64', 'CashCleanerSim-Win64-Shipping.exe'), 'rb') as f:
        head = f.read(4096)
    pe = struct.unpack_from('<I', head, 0x3C)[0]
    if head[pe:pe + 4] != b'PE\0\0':
        raise ValueError('the game exe header is unknown')
    stamp = struct.unpack_from('<I', head, pe + 8)[0]
    image = struct.unpack_from('<I', head, pe + 24 + 56)[0]
    checksum = struct.unpack_from('<I', head, pe + 24 + 64)[0]
    paks = os.path.join(root, 'Content', 'Paks')
    sizes = [str(os.path.getsize(os.path.join(paks, n))) if os.path.isfile(os.path.join(paks, n)) else '-'
             for n in CONTAINERS]
    return 'exe %08x-%08x-%08x content %s' % (stamp, image, checksum, '-'.join(sizes))


def stamped(path):
    m = re.search(r"id\s*=\s*'([^']*)'", open(path, encoding='utf-8').read())
    return m.group(1) if m else None


def main():
    game = sys.argv[1]
    current = identify(game)
    if len(sys.argv) == 2:
        print(current)
    elif sys.argv[2] == '--stamp':
        with open(sys.argv[3], 'w', encoding='utf-8', newline='\n') as f:
            f.write('-- Written by NewCurrency tools/game_build.py: the game build the paks were made from (their copies of\n'
                    "-- the game's Blueprints and tables). NewCurrencyCore warns when the game is another build.\n")
            f.write("return {id = '%s', made = '%s'}\n" % (current, datetime.date.today().isoformat()))
        print('stamped', current)
    elif sys.argv[2] == '--check':
        made = stamped(sys.argv[3])
        if made != current:
            print('the game is not the build the paks were made from:\n  game  %s\n  paks  %s' % (current, made))
            sys.exit(1)
        print('the game is the build the paks were made from')
    else:
        sys.exit(__doc__)


if __name__ == '__main__':
    main()
