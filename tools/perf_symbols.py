"""Turn perf_sampler.py's exact samples into a report: UE4SS.dll functions by name (from its PDB via dbghelp),
game exe functions by their bounds in the exe's exception directory (no symbols: sub_<rva>), other modules
as they are.

Usage: python -I perf_symbols.py <samples.exact.json> <UE4SS.dll> <UE4SS.pdb dir> <game exe> [[busy:|calm:]thread] [top]
Prints for the thread (default GameThread): exclusive time by module and function, and inclusive time of
the UE4SS.dll functions found as return addresses on the sampled stacks (Lua hooks, the hook dispatch).
"""
import bisect
import collections
import ctypes
import ctypes.wintypes as W
import json
import struct
import sys

exact = json.load(open(sys.argv[1], encoding='utf-8'))
dll, pdbdir, exe = sys.argv[2], sys.argv[3], sys.argv[4]
thread = sys.argv[5] if len(sys.argv) > 5 else 'GameThread'
top = int(sys.argv[6]) if len(sys.argv) > 6 else 30

dbg = ctypes.WinDLL('dbghelp', use_last_error=True)


class SYMBOL_INFOW(ctypes.Structure):
    _fields_ = [('SizeOfStruct', W.ULONG), ('TypeIndex', W.ULONG), ('Reserved', ctypes.c_uint64 * 2), ('Index', W.ULONG),
                ('Size', W.ULONG), ('ModBase', ctypes.c_uint64), ('Flags', W.ULONG), ('Value', ctypes.c_uint64),
                ('Address', ctypes.c_uint64), ('Register', W.ULONG), ('Scope', W.ULONG), ('Tag', W.ULONG),
                ('NameLen', W.ULONG), ('MaxNameLen', W.ULONG), ('Name', W.WCHAR * 512)]


dbg.SymInitializeW.argtypes = [W.HANDLE, W.LPCWSTR, W.BOOL]
dbg.SymLoadModuleExW.argtypes = [W.HANDLE, W.HANDLE, W.LPCWSTR, W.LPCWSTR, ctypes.c_uint64, W.DWORD, ctypes.c_void_p, W.DWORD]
dbg.SymLoadModuleExW.restype = ctypes.c_uint64
dbg.SymFromAddrW.argtypes = [W.HANDLE, ctypes.c_uint64, ctypes.POINTER(ctypes.c_uint64), ctypes.POINTER(SYMBOL_INFOW)]
dbg.SymSetOptions(0x2 | 0x4)  # undecorate, deferred loads
hp = W.HANDLE(0x1234)
dbg.SymInitializeW(hp, pdbdir, False)
BASE = 0x180000000
if not dbg.SymLoadModuleExW(hp, None, dll, None, BASE, 0x2000000, None, 0):
    print('WARNING UE4SS symbols not loaded', ctypes.get_last_error())
cache = {}


def ue4ss_name(off):
    if off in cache:
        return cache[off]
    si = SYMBOL_INFOW()
    si.SizeOfStruct = 88  # sizeof(SYMBOL_INFOW) with its one-character Name
    si.MaxNameLen = 511
    disp = ctypes.c_uint64()
    name = dbg.SymFromAddrW(hp, BASE + off, ctypes.byref(disp), ctypes.byref(si)) and si.Name or f'UE4SS+{off:#x}'
    cache[off] = name
    return name


# exe function bounds from .pdata
d = open(exe, 'rb').read()
pe = struct.unpack_from('<I', d, 0x3c)[0]
nsec = struct.unpack_from('<H', d, pe + 6)[0]
optsz = struct.unpack_from('<H', d, pe + 20)[0]
opt = pe + 24
secs = [struct.unpack_from('<8sIIII', d, opt + optsz + i * 40) for i in range(nsec)]


def foff(rva):
    for _, vs, va, rs, rp in secs:
        if va <= rva < va + max(vs, rs):
            return rva - va + rp


exc_rva, exc_size = struct.unpack_from('<II', d, opt + 112 + 3 * 8)
o = foff(exc_rva)
funcs = sorted(struct.unpack_from('<II', d, o + i * 12) for i in range(exc_size // 12))
starts = [f[0] for f in funcs]


def exe_name(off):
    i = bisect.bisect_right(starts, off) - 1
    # chained unwind entries split a function: walk back to a start not inside the previous entry
    while i > 0 and funcs[i - 1][1] == funcs[i][0] and False:
        i -= 1
    return f'sub_{funcs[i][0]:x}' if i >= 0 and funcs[i][0] <= off < funcs[i][1] else f'exe+{off:#x}'


# new format: {'busy'|'calm': {thread: ...}}; pass the thread as busy:GameThread (default calm part)
if 'busy' in exact or 'calm' in exact:
    label, _, name = thread.rpartition(':')
    t = exact[label or 'calm'][name]
else:
    t = exact[thread]
n = t['n']
bymod, byfn = collections.Counter(), collections.Counter()
for mod, off, c in t['rip']:
    bymod[mod] += c
    if mod.lower() == 'ue4ss.dll':
        fn = 'UE4SS!' + ue4ss_name(off)
    elif mod.lower().startswith('cashcleaner'):
        fn = 'EXE!' + exe_name(off)
    else:
        fn = mod
    byfn[fn] += c
print(f'{thread}: {n} samples')
print('-- exclusive by module')
for k, v in bymod.most_common(12):
    print(f'{v / n * 100:6.1f}%  {k}')
print('-- exclusive by function')
for k, v in byfn.most_common(top):
    print(f'{v / n * 100:6.1f}%  {k}')
print('-- UE4SS functions on the stack (inclusive, upper bound: stale return addresses count too)')
inc = collections.Counter()
for off, c in t['ue4ss_stack']:
    inc[ue4ss_name(off)] += c
for k, v in inc.most_common(top):
    print(f'{v / n * 100:6.1f}%  {k}')
