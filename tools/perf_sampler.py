"""Where does the game's CPU time go? A sampler of a running Cash Cleaner Simulator (Windows, ctypes only).

Usage: python -I perf_sampler.py <out.jsonl> [seconds=60] [--rip] [--hz 200] [--wait]
Every second it writes one JSON line: CPU % of each named thread of the game (GameThread, RenderThread,
RHIThread, workers...), summed by name. Reading thread times does not touch the game.
With --rip it also samples the instruction pointer of GameThread, the render threads and the game's own
AsyncRoutine threads at --hz: the thread is
suspended for a few microseconds, its registers read, then resumed. Each sample is attributed to the module
the instruction is in (game exe, UE4SS.dll, d3d12, the driver...), and the thread's stack is scanned for
return addresses into UE4SS.dll: such a sample is time spent inside a Lua mod hook (inclusive). The game exe
has no symbols, so game samples are grouped by 64 KB pages of the exe (hot pages, relative addresses).
"""
import ctypes
import ctypes.wintypes as W
import json
import sys
import time

k32 = ctypes.WinDLL('kernel32', use_last_error=True)
psapi = ctypes.WinDLL('psapi', use_last_error=True)

EXE = 'CashCleanerSim-Win64-Shipping.exe'
TH32CS_SNAPPROCESS, TH32CS_SNAPTHREAD = 0x2, 0x4
THREAD_QUERY_LIMITED_INFORMATION, THREAD_SUSPEND_RESUME, THREAD_GET_CONTEXT, THREAD_QUERY_INFORMATION = 0x800, 0x2, 0x8, 0x40
PROCESS_QUERY_INFORMATION, PROCESS_VM_READ = 0x400, 0x10


class PROCESSENTRY32W(ctypes.Structure):
    _fields_ = [('dwSize', W.DWORD), ('cntUsage', W.DWORD), ('th32ProcessID', W.DWORD), ('th32DefaultHeapID', ctypes.c_void_p),
                ('th32ModuleID', W.DWORD), ('cntThreads', W.DWORD), ('th32ParentProcessID', W.DWORD), ('pcPriClassBase', W.LONG),
                ('dwFlags', W.DWORD), ('szExeFile', W.WCHAR * 260)]


class THREADENTRY32(ctypes.Structure):
    _fields_ = [('dwSize', W.DWORD), ('cntUsage', W.DWORD), ('th32ThreadID', W.DWORD), ('th32OwnerProcessID', W.DWORD),
                ('tpBasePri', W.LONG), ('tpDeltaPri', W.LONG), ('dwFlags', W.DWORD)]


class MODULEINFO(ctypes.Structure):
    _fields_ = [('lpBaseOfDll', ctypes.c_void_p), ('SizeOfImage', W.DWORD), ('EntryPoint', ctypes.c_void_p)]


k32.CreateToolhelp32Snapshot.restype = W.HANDLE
k32.OpenThread.restype = W.HANDLE
k32.OpenProcess.restype = W.HANDLE
k32.GetThreadDescription.argtypes = [W.HANDLE, ctypes.POINTER(ctypes.c_wchar_p)]
k32.LocalFree.argtypes = [ctypes.c_void_p]
k32.GetThreadTimes.argtypes = [W.HANDLE] + [ctypes.POINTER(W.FILETIME)] * 4
k32.SuspendThread.argtypes = [W.HANDLE]
k32.ResumeThread.argtypes = [W.HANDLE]
k32.GetThreadContext.argtypes = [W.HANDLE, ctypes.c_void_p]
k32.ReadProcessMemory.argtypes = [W.HANDLE, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.POINTER(ctypes.c_size_t)]
k32.CloseHandle.argtypes = [W.HANDLE]
psapi.EnumProcessModulesEx.argtypes = [W.HANDLE, ctypes.POINTER(ctypes.c_void_p), W.DWORD, ctypes.POINTER(W.DWORD), W.DWORD]
psapi.GetModuleInformation.argtypes = [W.HANDLE, ctypes.c_void_p, ctypes.POINTER(MODULEINFO), W.DWORD]
psapi.GetModuleBaseNameW.argtypes = [W.HANDLE, ctypes.c_void_p, W.LPWSTR, W.DWORD]


def find_pid():
    snap = k32.CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0)
    e = PROCESSENTRY32W()
    e.dwSize = ctypes.sizeof(e)
    pid = None
    ok = k32.Process32FirstW(snap, ctypes.byref(e))
    while ok:
        if e.szExeFile.lower() == EXE.lower():
            pid = e.th32ProcessID
        ok = k32.Process32NextW(snap, ctypes.byref(e))
    k32.CloseHandle(snap)
    return pid


def threads(pid):
    snap = k32.CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0)
    e = THREADENTRY32()
    e.dwSize = ctypes.sizeof(e)
    out = []
    ok = k32.Thread32First(snap, ctypes.byref(e))
    while ok:
        if e.th32OwnerProcessID == pid:
            out.append(e.th32ThreadID)
        ok = k32.Thread32Next(snap, ctypes.byref(e))
    k32.CloseHandle(snap)
    return out


def thread_name(h):
    p = ctypes.c_wchar_p()
    if k32.GetThreadDescription(h, ctypes.byref(p)) >= 0 and p.value:
        name = p.value
        k32.LocalFree(ctypes.cast(p, ctypes.c_void_p))
        return name
    return ''


def ft(f):
    return (f.dwHighDateTime << 32) | f.dwLowDateTime


def cpu_of(h):
    a, b, c, d = W.FILETIME(), W.FILETIME(), W.FILETIME(), W.FILETIME()
    if not k32.GetThreadTimes(h, ctypes.byref(a), ctypes.byref(b), ctypes.byref(c), ctypes.byref(d)):
        return None
    return ft(c) + ft(d)  # kernel + user, 100 ns units


def group(name):
    # worker pools and numbered threads add up under one name
    import re
    return re.sub(r'\s*[#(]?\d+\)?$', '', name) or '(unnamed)'


def modules(hproc):
    arr = (ctypes.c_void_p * 1024)()
    need = W.DWORD()
    psapi.EnumProcessModulesEx(hproc, arr, ctypes.sizeof(arr), ctypes.byref(need), 3)
    mods = []
    for i in range(min(need.value // ctypes.sizeof(ctypes.c_void_p), 1024)):
        mi = MODULEINFO()
        if psapi.GetModuleInformation(hproc, arr[i], ctypes.byref(mi), ctypes.sizeof(mi)):
            buf = ctypes.create_unicode_buffer(260)
            psapi.GetModuleBaseNameW(hproc, arr[i], buf, 260)
            mods.append((mi.lpBaseOfDll, mi.lpBaseOfDll + mi.SizeOfImage, buf.value))
    mods.sort()
    return mods


def module_of(mods, addr):
    for lo, hi, name in mods:
        if lo <= addr < hi:
            return name, addr - lo
    return '?', addr


def default_exe():
    """the game's exe from tools/local.cfg (GAME), when --exe is not given"""
    import os
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import local_cfg
    return local_cfg.require(local_cfg.load(), 'GAME') + '/Binaries/Win64/CashCleanerSim-Win64-Shipping.exe'


# x64 CONTEXT: 1232 bytes, 16-byte aligned; ContextFlags at 0x30, Rsp at 0x98, Rip at 0xF8
CONTEXT_SIZE, CONTEXT_AMD64, CONTEXT_CONTROL, CONTEXT_INTEGER = 1232, 0x100000, 0x1, 0x2


_T0 = time.time()


def t_wait_end():
    return _T0 + 3600  # --wait: wait for the game for up to an hour


def main():
    out = sys.argv[1]
    seconds = int(sys.argv[2]) if len(sys.argv) > 2 and sys.argv[2].isdigit() else 60
    rip = '--rip' in sys.argv
    hz = int(sys.argv[sys.argv.index('--hz') + 1]) if '--hz' in sys.argv else 200
    busy_cpu = 50  # a second whose GameThread CPU is above this many % counts as busy (the lag)
    pid = find_pid()
    while not pid and '--wait' in sys.argv and time.time() < t_wait_end():
        time.sleep(2)
        pid = find_pid()
    if pid and '--wait' in sys.argv:
        time.sleep(90)  # let the game load before suspending its threads
    if not pid:
        print('game not running'); return 1
    hproc = k32.OpenProcess(PROCESS_QUERY_INFORMATION | PROCESS_VM_READ, False, pid)
    mods = modules(hproc) if rip else []
    ue4ss = next(((lo, hi) for lo, hi, n in mods if n.lower() == 'ue4ss.dll'), None)
    idle_mods = {n for _, _, n in mods if n.lower() in ('ntdll.dll', 'win32u.dll', 'kernelbase.dll')}
    walker = None
    if rip and ue4ss:
        sys.path.insert(0, __import__('os').path.dirname(__import__('os').path.abspath(__file__)))
        from lua_walk import LuaWalker
        walker = LuaWalker(k32, hproc, mods)
    ue = None
    exe_mod = next(((lo, n) for lo, hi, n in mods if n.lower().startswith('cashcleaner')), None)
    if rip and exe_mod:
        from ue_frames import UEReader
        exe_path = sys.argv[sys.argv.index('--exe') + 1] if '--exe' in sys.argv else default_exe()
        pool_rva = int(sys.argv[sys.argv.index('--namepool') + 1], 16) if '--namepool' in sys.argv else 0x7DE9980
        ue = UEReader(k32, hproc, exe_mod[0], exe_path, pool_rva)
    handles, names = {}, {}

    def refresh():
        for tid in threads(pid):
            if tid not in handles:
                access = THREAD_QUERY_LIMITED_INFORMATION | (THREAD_SUSPEND_RESUME | THREAD_GET_CONTEXT | THREAD_QUERY_INFORMATION if rip else 0)
                h = k32.OpenThread(access, False, tid)
                if h:
                    handles[tid] = h
                    names[tid] = thread_name(h)
    refresh()
    raw = ctypes.create_string_buffer(CONTEXT_SIZE + 16)
    base = (ctypes.addressof(raw) + 15) & ~15
    stack = ctypes.create_string_buffer(4096)
    f = open(out, 'a', encoding='utf-8')
    totals = {'busy': {}, 'calm': {}}  # label -> thread -> {'n', 'rip': {}, 'stack': {}, 'lua': {}}
    prev = {tid: cpu_of(h) for tid, h in handles.items()}
    t_end = time.time() + seconds
    tick = time.perf_counter()
    while time.time() < t_end:
        samples, sec = {}, {}
        t0 = time.perf_counter()
        while time.perf_counter() - t0 < 1.0:
            if rip:
                for tid, nm in names.items():
                    if not (nm in ('GameThread', 'RHIThread') or nm.startswith(('RenderThread', 'AsyncRoutine'))):
                        continue
                    h = handles[tid]
                    if k32.SuspendThread(h) == 0xFFFFFFFF:
                        continue
                    trace = None
                    seen = set()
                    try:
                        ctypes.memset(base, 0, CONTEXT_SIZE)
                        ctypes.c_uint32.from_address(base + 0x30).value = CONTEXT_AMD64 | CONTEXT_CONTROL | CONTEXT_INTEGER
                        ok = k32.GetThreadContext(h, ctypes.c_void_p(base))
                        rip_v = ctypes.c_uint64.from_address(base + 0xF8).value if ok else 0
                        rsp_v = ctypes.c_uint64.from_address(base + 0x98).value if ok else 0
                        mod, off = module_of(mods, rip_v) if ok else ('?', 0)
                        active = ok and mod not in idle_mods
                        bp = None
                        if active and ue4ss and rsp_v and nm == 'GameThread':
                            # the stack page by page from rsp up (a read past the stack's top fails), 32 KB
                            data, addr = b'', rsp_v
                            while len(data) < 32768:
                                n = 4096 - (addr % 4096)
                                got = ctypes.c_size_t()
                                if not k32.ReadProcessMemory(hproc, ctypes.c_void_p(addr), stack, n, ctypes.byref(got)) or not got.value:
                                    break
                                data += stack.raw[:got.value]
                                addr += got.value
                            usable = len(data) - len(data) % 8
                            qs = list((ctypes.c_uint64 * (usable // 8)).from_buffer_copy(data[:usable])) if usable else []
                            lo, hi = ue4ss
                            for q in qs:
                                if lo <= q < hi:
                                    seen.add(q - lo)
                            if ue:
                                bp = ue.bp_frames(qs, 4)
                            if seen and walker:
                                L = walker.running_state(qs)
                                if L:
                                    fr = walker.walk(L, 8)
                                    trace = ' < '.join(x if k == 'lua' else ('C:UE4SS+%x' % (x - lo) if lo <= x < hi else 'C:%s+%x' % module_of(mods, x)) for k, x in fr)
                    finally:
                        k32.ResumeThread(h)
                    if ok:
                        key = mod if not mod.lower().startswith('cashcleaner') else f'{mod}+{off >> 16:04x}0000'
                        s = samples.setdefault(nm, {'n': 0, 'lua': 0, 'where': {}})
                        s['n'] += 1
                        s['lua'] += bool(seen)
                        s['where'][key] = s['where'].get(key, 0) + 1
                        t = sec.setdefault(nm, {'n': 0, 'rip': {}, 'stack': {}, 'lua': {}, 'bp': {}, 'bprip': {}})
                        t['n'] += 1
                        t['rip'][(mod, off)] = t['rip'].get((mod, off), 0) + 1
                        for q in seen:
                            t['stack'][q] = t['stack'].get(q, 0) + 1
                        if trace:
                            t['lua'][trace] = t['lua'].get(trace, 0) + 1
                        if bp:
                            key = ' < '.join(bp)
                            t['bp'][key] = t['bp'].get(key, 0) + 1
                            # where the time goes under the innermost Blueprint function: module + offset
                            k2 = (bp[0], mod, off)
                            t['bprip'][k2] = t['bprip'].get(k2, 0) + 1
                time.sleep(max(0.0, 1.0 / hz - 0.0002))
            else:
                time.sleep(0.05)
        refresh()
        now = {tid: cpu_of(h) for tid, h in handles.items()}
        dt = (time.perf_counter() - tick) * 1e7
        tick = time.perf_counter()
        by = {}
        for tid, c in now.items():
            if c is None or prev.get(tid) is None:
                continue
            g = group(names.get(tid, ''))
            by[g] = by.get(g, 0) + (c - prev[tid]) / dt * 100
        prev = now
        label = 'busy' if by.get('GameThread', 0) > busy_cpu else 'calm'
        for nm, t in sec.items():
            tot = totals[label].setdefault(nm, {'n': 0, 'rip': {}, 'stack': {}, 'lua': {}, 'bp': {}, 'bprip': {}})
            tot['n'] += t['n']
            for k in ('rip', 'stack', 'lua', 'bp', 'bprip'):
                for key, v in t[k].items():
                    tot[k][key] = tot[k].get(key, 0) + v
        rec = {'t': round(time.time(), 1), 'state': label, 'cpu': {k: round(v, 1) for k, v in sorted(by.items(), key=lambda kv: -kv[1]) if v >= 1}}
        if rip:
            for nm, s in samples.items():
                top = sorted(s['where'].items(), key=lambda kv: -kv[1])[:12]
                rec.setdefault('rip', {})[nm] = {'n': s['n'], 'ue4ss_on_stack': round(s['lua'] / max(1, s['n']) * 100, 1),
                                                 'top': {k: round(v / s['n'] * 100, 1) for k, v in top}}
        f.write(json.dumps(rec, ensure_ascii=False) + '\n')
        f.flush()
        if rip and int(rec['t']) % 10 == 0:
            dump_exact(out, totals)
    f.close()
    if rip:
        dump_exact(out, totals)
    return 0


def dump_exact(out, totals):
    # <out>.exact.json: {"busy"|"calm": {thread: {n, rip: [[module, offset, samples]], ue4ss_stack: [[offset, samples]],
    # lua: [[trace, samples]]}}} for tools/perf_symbols.py
    res = {}
    for label, threads_ in totals.items():
        for nm, t in threads_.items():
            res.setdefault(label, {})[nm] = {
                'n': t['n'],
                'rip': [[m, o, c] for (m, o), c in sorted(t['rip'].items(), key=lambda kv: -kv[1])[:4000]],
                'ue4ss_stack': [[o, c] for o, c in sorted(t['stack'].items(), key=lambda kv: -kv[1])[:4000]],
                'lua': [[k, c] for k, c in sorted(t['lua'].items(), key=lambda kv: -kv[1])[:2000]],
                'bp': [[k, c] for k, c in sorted(t.get('bp', {}).items(), key=lambda kv: -kv[1])[:2000]],
                'bprip': [[b, m, o, c] for (b, m, o), c in sorted(t.get('bprip', {}).items(), key=lambda kv: -kv[1])[:6000]]}
    json.dump(res, open(out + '.exact.json', 'w', encoding='utf-8'))


if __name__ == '__main__':
    sys.exit(main())
