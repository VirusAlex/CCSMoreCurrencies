"""Full call stacks of the game thread of a running Cash Cleaner Simulator, for inclusive time per function.

Usage: python -I perf_stacks.py <out.json> [seconds=60] [--hz 50] [--thread GameThread] [--pdb <dir with UE4SS.pdb>] [--bp]
At --hz the thread is suspended, its registers and its stack (from rsp up to the stack base, at most 2 MB) are
copied, and it is resumed (well under a millisecond). The copy is then unwound with dbghelp's StackWalk64, which
uses the x64 unwind data (.pdata) of each module, so the game exe needs no symbols. Writes the stacks (module,
offset of each frame, leaf first) and their counts to <out.json>; tools/perf_tree.py turns that into a report.
With --bp the Blueprint functions running on the thread (their FFrame structs on the stack, see ue_frames.py)
are put into the stack as frames 'BP:Class:Function', between the native frames they run in, so the tree shows
what each Blueprint function costs with everything it calls.
Reads the game only; nothing is changed.
"""
import collections
import ctypes
import ctypes.wintypes as W
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import perf_sampler as ps  # noqa: E402

k32, ntdll = ps.k32, ctypes.WinDLL('ntdll')
dbg = ctypes.WinDLL('dbghelp', use_last_error=True)

args = sys.argv[1:]
OUT = args[0]
SECONDS = float(args[1]) if len(args) > 1 and not args[1].startswith('--') else 60.0
HZ = float(args[args.index('--hz') + 1]) if '--hz' in args else 50.0
THREAD = args[args.index('--thread') + 1] if '--thread' in args else 'GameThread'
WITH_BP = '--bp' in args
DEBUG = '--debug' in args
NAME_POOL_RVA = 0x7DE9980
PDB = args[args.index('--pdb') + 1] if '--pdb' in args else \
    os.path.join(os.path.dirname(ps.DEFAULT_EXE), 'ue4ss', 'ue4ss_for_dev', 'ue4ss')

READ_MEM = ctypes.WINFUNCTYPE(W.BOOL, W.HANDLE, ctypes.c_uint64, ctypes.c_void_p, W.DWORD, ctypes.POINTER(W.DWORD))
FUNC_TABLE = ctypes.WINFUNCTYPE(ctypes.c_void_p, W.HANDLE, ctypes.c_uint64)
MOD_BASE = ctypes.WINFUNCTYPE(ctypes.c_uint64, W.HANDLE, ctypes.c_uint64)
dbg.SymInitializeW.argtypes = [W.HANDLE, W.LPCWSTR, W.BOOL]
dbg.SymSetOptions.argtypes = [W.DWORD]
dbg.SymFunctionTableAccess64.restype = ctypes.c_void_p
dbg.SymFunctionTableAccess64.argtypes = [W.HANDLE, ctypes.c_uint64]
dbg.SymGetModuleBase64.restype = ctypes.c_uint64
dbg.SymGetModuleBase64.argtypes = [W.HANDLE, ctypes.c_uint64]
dbg.StackWalk64.argtypes = [W.DWORD, W.HANDLE, W.HANDLE, ctypes.c_void_p, ctypes.c_void_p, READ_MEM, FUNC_TABLE,
                            MOD_BASE, ctypes.c_void_p]
ntdll.NtQueryInformationThread.argtypes = [W.HANDLE, ctypes.c_int, ctypes.c_void_p, W.ULONG, ctypes.c_void_p]
k32.ReadProcessMemory.argtypes = [W.HANDLE, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.POINTER(ctypes.c_size_t)]


def bp_frames(ue, buf, rsp, size):
    """[(stack address, 'Class:Function')] of the FFrames on the copied stack, innermost first"""
    import struct
    n = size // 8
    qs = struct.unpack_from(f'<{n}Q', buf.raw, 0)
    out = []
    for i in range(n - 3):
        v = qs[i]
        if v not in ue.vtables:
            if len(ue.vtables) >= 3 or v in ue.not_vtable or not ue.in_rdata(v):
                continue
            node = qs[i + 2]
            if not node or node & 7 or ue.class_name(node) != 'Function':
                ue.not_vtable.add(v)
                continue
            ue.vtables.add(v)
        node = qs[i + 2]
        fn = ue.obj_name(node)
        outer = ue.q(node + 0x20)
        cls = ue.obj_name(outer) if outer else None
        if fn:
            out.append((rsp + 8 * i, f'{cls}:{fn}' if cls else fn))
    return out


def main():
    pid = ps.find_pid()
    if not pid:
        print('game not running')
        return 1
    hproc = k32.OpenProcess(ps.PROCESS_QUERY_INFORMATION | ps.PROCESS_VM_READ, False, pid)
    target = None
    for tid in ps.threads(pid):
        h = k32.OpenThread(ps.THREAD_QUERY_LIMITED_INFORMATION | ps.THREAD_SUSPEND_RESUME | ps.THREAD_GET_CONTEXT
                           | ps.THREAD_QUERY_INFORMATION, False, tid)
        if h and ps.thread_name(h) == THREAD:
            target = h
            break
        if h:
            k32.CloseHandle(h)
    if not target:
        print('thread', THREAD, 'not found')
        return 1
    tbi = (ctypes.c_ubyte * 48)()
    ntdll.NtQueryInformationThread(target, 0, tbi, 48, None)
    teb = ctypes.c_uint64.from_buffer(tbi, 8).value
    sb = ctypes.c_uint64()
    k32.ReadProcessMemory(hproc, ctypes.c_void_p(teb + 8), ctypes.byref(sb), 8, None)
    stack_base = sb.value

    dbg.SymSetOptions(0x2 | 0x4 | 0x80000)  # undecorated names, deferred loads, no prompts
    if not dbg.SymInitializeW(hproc, PDB, True):
        print('SymInitialize failed', ctypes.get_last_error())
        return 1
    mods = ps.modules(hproc)
    ue = None
    if WITH_BP:
        from ue_frames import UEReader
        exe = [m for m in mods if m[2].lower() == ps.EXE.lower()][0]
        ue = UEReader(k32, hproc, exe[0], ps.DEFAULT_EXE, NAME_POOL_RVA)

    snap = {'lo': 0, 'hi': 0, 'buf': None}

    @READ_MEM
    def read_mem(h, addr, buf, size, got):
        if snap['lo'] <= addr and addr + size <= snap['hi']:
            ctypes.memmove(buf, ctypes.addressof(snap['buf']) + (addr - snap['lo']), size)
            if got:
                got[0] = size
            return True
        n = ctypes.c_size_t()
        ok = k32.ReadProcessMemory(hproc, ctypes.c_void_p(addr), buf, size, ctypes.byref(n))
        if got:
            got[0] = n.value
        return bool(ok)

    @FUNC_TABLE
    def func_table(h, addr):
        return dbg.SymFunctionTableAccess64(h, addr)

    @MOD_BASE
    def mod_base(h, addr):
        return dbg.SymGetModuleBase64(h, addr)

    raw = ctypes.create_string_buffer(ps.CONTEXT_SIZE + 16)
    ctx_addr = (ctypes.addressof(raw) + 15) & ~15
    saved = ctypes.create_string_buffer(ps.CONTEXT_SIZE)
    frame = ctypes.create_string_buffer(512)
    stack_buf = ctypes.create_string_buffer(2 * 1024 * 1024)
    counts = collections.Counter()
    t_end = time.time() + SECONDS
    period = 1.0 / HZ
    n = fails = 0
    slow = 0.0
    while time.time() < t_end:
        t0 = time.perf_counter()
        if k32.SuspendThread(target) == 0xFFFFFFFF:
            break
        try:
            ctypes.c_uint32.from_address(ctx_addr + 0x30).value = 0x10000B  # CONTEXT_FULL
            ok = k32.GetThreadContext(target, ctypes.c_void_p(ctx_addr))
            rsp = ctypes.c_uint64.from_address(ctx_addr + 0x98).value
            size = max(0, min(stack_base - rsp, len(stack_buf)))
            got = ctypes.c_size_t()
            if ok and size:
                k32.ReadProcessMemory(hproc, ctypes.c_void_p(rsp), stack_buf, size, ctypes.byref(got))
        finally:
            k32.ResumeThread(target)
        if not ok or not got.value:
            fails += 1
            continue
        snap.update(lo=rsp, hi=rsp + got.value, buf=stack_buf)
        ctypes.memmove(saved, ctx_addr, ps.CONTEXT_SIZE)
        rip = ctypes.c_uint64.from_address(ctx_addr + 0xF8).value
        rbp = ctypes.c_uint64.from_address(ctx_addr + 0xA0).value
        ctypes.memset(frame, 0, 512)
        for off, val in ((0, rip), (32, rbp), (48, rsp)):     # AddrPC, AddrFrame, AddrStack (flat mode 3)
            ctypes.c_uint64.from_buffer(frame, off).value = val
            ctypes.c_uint32.from_buffer(frame, off + 12).value = 3
        pcs, sps = [], []
        for _ in range(160):
            if not dbg.StackWalk64(0x8664, hproc, target, frame, ctypes.c_void_p(ctx_addr), read_mem, func_table,
                                   mod_base, None):
                break
            pc = ctypes.c_uint64.from_buffer(frame, 0).value
            if not pc:
                break
            pcs.append(pc)
            sps.append(ctypes.c_uint64.from_buffer(frame, 48).value)
        stack = []
        bps = bp_frames(ue, stack_buf, rsp, got.value) if ue else []
        if DEBUG and bps:
            print('rsp', hex(rsp), 'sps', [hex(x) for x in sps[:12]], 'bps', [(hex(a), l) for a, l in bps[:3]])
        for i, pc in enumerate(pcs):
            # Blueprint functions whose FFrame lies in this native frame's stack area run below (leafward of) it
            while bps and bps[0][0] < sps[i]:
                stack.append('BP:' + bps.pop(0)[1].replace(' ', '_'))  # frames are joined with spaces
            m, off = ps.module_of(mods, pc if i == 0 else pc - 1)
            stack.append(f'{m}+{off:x}')
        counts[' '.join(stack)] += 1
        n += 1
        spent = time.perf_counter() - t0
        slow += spent
        if spent < period:
            time.sleep(period - spent)
    json.dump({'thread': THREAD, 'samples': n, 'fails': fails, 'seconds': SECONDS,
               'stacks': [[k, c] for k, c in counts.most_common()]}, open(OUT, 'w'))
    print(f'{n} samples, {fails} failed, {slow / max(n, 1) * 1000:.2f} ms per sample, wrote {OUT}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
