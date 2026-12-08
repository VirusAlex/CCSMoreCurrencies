"""Report of tools/perf_stacks.py: exclusive and inclusive time per function and the heavy paths top-down.

Usage: python -I perf_tree.py <stacks.json> [--min 2] [--depth 40] [--top 30]
Game exe functions are named sub_<rva> by their bounds in the exe's .pdata (no symbols), UE4SS.dll functions by
its PDB, system DLLs by their exports (dbghelp, offline from the files). --min: the smallest share (percent) of
a path shown in the tree.
"""
import bisect
import collections
import ctypes
import ctypes.wintypes as W
import json
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import perf_sampler as ps  # noqa: E402

args = sys.argv[1:]
data = json.load(open(args[0]))
MIN = float(args[args.index('--min') + 1]) if '--min' in args else 2.0
DEPTH = int(args[args.index('--depth') + 1]) if '--depth' in args else 40
TOP = int(args[args.index('--top') + 1]) if '--top' in args else 30
WIN64 = os.path.dirname(ps.DEFAULT_EXE)
PATHS = {ps.EXE.lower(): ps.DEFAULT_EXE, 'ue4ss.dll': os.path.join(WIN64, 'ue4ss', 'UE4SS.dll')}
PDB = os.path.join(WIN64, 'ue4ss', 'ue4ss_for_dev', 'ue4ss')


def pdata(path):
    d = open(path, 'rb').read()
    pe = struct.unpack_from('<I', d, 0x3c)[0]
    nsec = struct.unpack_from('<H', d, pe + 6)[0]
    optsz = struct.unpack_from('<H', d, pe + 20)[0]
    secs = [struct.unpack_from('<8sIIII', d, pe + 24 + optsz + i * 40) for i in range(nsec)]
    rva, size = struct.unpack_from('<II', d, pe + 24 + 112 + 3 * 8)
    off = next(rva - va + rp for _, vs, va, rs, rp in secs if va <= rva < va + max(vs, rs))
    f = sorted(struct.unpack_from('<II', d, off + i * 12) for i in range(size // 12))
    return [a for a, b in f], f


dbg = ctypes.WinDLL('dbghelp', use_last_error=True)
dbg.SymInitializeW.argtypes = [W.HANDLE, W.LPCWSTR, W.BOOL]
dbg.SymLoadModuleExW.restype = ctypes.c_uint64
dbg.SymLoadModuleExW.argtypes = [W.HANDLE, W.HANDLE, W.LPCWSTR, W.LPCWSTR, ctypes.c_uint64, W.DWORD, ctypes.c_void_p, W.DWORD]
dbg.SymFromAddrW.argtypes = [W.HANDLE, ctypes.c_uint64, ctypes.POINTER(ctypes.c_uint64), ctypes.c_void_p]
H = W.HANDLE(0x7A11)
dbg.SymSetOptions(0x2 | 0x80000)
dbg.SymInitializeW(H, PDB, False)
_bases, _loaded, _exe_funcs = {}, {}, {}


def sym(mod, off):
    key = mod.lower()
    if key == ps.EXE.lower():
        if key not in _exe_funcs:
            _exe_funcs[key] = pdata(PATHS[key])
        starts, f = _exe_funcs[key]
        i = bisect.bisect_right(starts, off) - 1
        if i >= 0 and f[i][0] <= off < f[i][1]:
            return f'EXE!sub_{f[i][0]:x}'
        return f'EXE!+{off:x}'
    if key not in _loaded:
        path = PATHS.get(key) or os.path.join(r'C:\Windows\System32', mod)
        base = 0x10000000000 + len(_loaded) * 0x100000000
        _loaded[key] = base if os.path.exists(path) and dbg.SymLoadModuleExW(H, None, path, None, base, 0, None, 0) else 0
    base = _loaded[key]
    if base:
        buf = ctypes.create_string_buffer(88 + 2 * 512)
        ctypes.c_uint32.from_buffer(buf, 0).value = 88
        ctypes.c_uint32.from_buffer(buf, 80).value = 500
        disp = ctypes.c_uint64()
        if dbg.SymFromAddrW(H, base + off, ctypes.byref(disp), buf):
            n = ctypes.c_uint32.from_buffer(buf, 76).value
            return f'{mod.split(".")[0]}!' + ctypes.wstring_at(ctypes.addressof(buf) + 84, n)
    return f'{mod}+{off & ~0xFFF:x}'


cache = {}


def name(frame):
    if frame.startswith('BP:'):
        return frame
    if frame not in cache:
        mod, off = frame.rsplit('+', 1)
        cache[frame] = sym(mod, int(off, 16))
    return cache[frame]


WAITS = ('NtWaitForSingleObject', 'ZwWaitForSingleObject', 'ZwDelayExecution', 'NtDelayExecution', 'ZwWaitForAlertByThreadId',
         'NtWaitForAlertByThreadId', 'NtWaitForMultipleObjects', 'ZwWaitForMultipleObjects', 'ZwYieldExecution', 'NtYieldExecution')
WORK_ONLY = '--work' in args   # drop samples where the thread sleeps or waits: shares of the working time
total = 0
for key, c in data['stacks']:
    if WORK_ONLY and name(key.split()[0]).split('!')[-1] in WAITS:
        continue
    total += c
print(f"{'working ' if WORK_ONLY else ''}samples {total} of {data['samples']}")
excl, incl = collections.Counter(), collections.Counter()
tree = {}
for key, c in data['stacks']:
    fr = [name(f) for f in key.split()]
    if WORK_ONLY and fr[0].split('!')[-1] in WAITS:
        continue
    excl[fr[0]] += c
    for f in set(fr):
        incl[f] += c
    node = tree
    for f in reversed(fr):
        node = node.setdefault(f, {'#': 0})
        node['#'] += c

print(f"{data['thread']}: {total} samples over {data['seconds']} s")
print('-- exclusive')
for f, c in excl.most_common(TOP):
    print(f'  {c / total * 100:5.1f}%  {f}')
print('-- inclusive')
for f, c in incl.most_common(TOP):
    print(f'  {c / total * 100:5.1f}%  {f}')
print(f'-- top-down (paths of at least {MIN}%)')


def walk(node, depth, prefix):
    kids = sorted(((k, v) for k, v in node.items() if k != '#'), key=lambda kv: -kv[1]['#'])
    for k, v in kids:
        share = v['#'] / total * 100
        if share < MIN:
            continue
        # follow single heavy children in one line
        chain, cur = [k], v
        while True:
            sub = [(kk, vv) for kk, vv in cur.items() if kk != '#' and vv['#'] / total * 100 >= MIN]
            if len(sub) == 1 and sub[0][1]['#'] == cur['#']:
                chain.append(sub[0][0])
                cur = sub[0][1]
            else:
                break
        shown = chain if len(chain) <= 3 else chain[:1] + [f'...{len(chain) - 2}...'] + chain[-1:]
        print(f'{prefix}{share:5.1f}%  ' + ' > '.join(shown))
        if depth < DEPTH:
            walk(cur, depth + len(chain), prefix + '  ')


walk(tree, 0, '')
