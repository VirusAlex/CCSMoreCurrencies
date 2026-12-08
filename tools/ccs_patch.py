"""Performance patches for Cash Cleaner Simulator, applied to the running game in memory (the game files are not
touched; the patches are gone when the game exits). Every patch first checks the bytes at its site, so another
game version is left alone.

Usage: python -I ccs_patch.py [--wait] [--undo] [--stats] [--only name,...]
  --wait   wait (up to 10 min) for the game to start, then patch
  --undo   put the original code back
  --stats  print the counters of the patches that keep them (calls, skipped)

Patches:
  spin           The worker threads "AsyncRoutine_ObjectGrouping" / "AsyncRoutine_ContainerPlacement" waited for
                 the game thread with a pure busy loop (RVA 0x4337520-0x4337597), one core each, always. The
                 stop check of the loop now calls Sleep(1) first.
  visual_stack   CompositionObjectComponent::SetInnerStates (RVA 0x41BA540) compares the old and the new list of
                 bills with linear searches. Counters call it on their display stacks (visual objects) for every
                 bill they count, with the whole hopper (tens of thousands of bills with big hoppers). A money
                 stack is drawn no taller than 300 bills (the height curves end at 100 and 300), so while a
                 visual object's stack has more than 300 bills and gets more than 300 again, the call is skipped:
                 nothing visible changes. Real objects (bVisual false) are never skipped. Layout (UE 5.4 build of
                 the game): InnerStates +0x1B0 (Num +0x1B8), InteractiveObject +0x1A8, AInteractiveObject::bVisual
                 +0x549.
"""
import ctypes
import ctypes.wintypes as W
import struct
import sys
import time

k32 = ctypes.WinDLL('kernel32', use_last_error=True)
psapi = ctypes.WinDLL('psapi', use_last_error=True)
EXE = 'CashCleanerSim-Win64-Shipping.exe'
PROCESS_ALL = 0x0008 | 0x0010 | 0x0020 | 0x0400
MEM_COMMIT_RESERVE, PAGE_EXECUTE_READWRITE = 0x3000, 0x40
THREAD_SUSPEND_RESUME, THREAD_GET_CONTEXT = 0x2, 0x8
VISUAL_LIMIT = 300

k32.OpenProcess.restype = W.HANDLE
k32.OpenThread.restype = W.HANDLE
k32.VirtualAllocEx.restype = ctypes.c_void_p
k32.VirtualAllocEx.argtypes = [W.HANDLE, ctypes.c_void_p, ctypes.c_size_t, W.DWORD, W.DWORD]
k32.VirtualProtectEx.argtypes = [W.HANDLE, ctypes.c_void_p, ctypes.c_size_t, W.DWORD, ctypes.POINTER(W.DWORD)]
k32.WriteProcessMemory.argtypes = [W.HANDLE, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.POINTER(ctypes.c_size_t)]
k32.ReadProcessMemory.argtypes = [W.HANDLE, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.POINTER(ctypes.c_size_t)]
k32.FlushInstructionCache.argtypes = [W.HANDLE, ctypes.c_void_p, ctypes.c_size_t]
k32.GetThreadContext.argtypes = [W.HANDLE, ctypes.c_void_p]
k32.GetModuleHandleW.restype = W.HMODULE
k32.GetProcAddress.restype = ctypes.c_void_p
k32.GetProcAddress.argtypes = [W.HMODULE, ctypes.c_char_p]
k32.CreateToolhelp32Snapshot.restype = W.HANDLE
psapi.EnumProcessModulesEx.argtypes = [W.HANDLE, ctypes.POINTER(ctypes.c_void_p), W.DWORD, ctypes.POINTER(W.DWORD), W.DWORD]
psapi.GetModuleBaseNameW.argtypes = [W.HANDLE, ctypes.c_void_p, W.LPWSTR, W.DWORD]


class PROCESSENTRY32W(ctypes.Structure):
    _fields_ = [('dwSize', W.DWORD), ('cntUsage', W.DWORD), ('th32ProcessID', W.DWORD), ('th32DefaultHeapID', ctypes.c_void_p),
                ('th32ModuleID', W.DWORD), ('cntThreads', W.DWORD), ('th32ParentProcessID', W.DWORD), ('pcPriClassBase', W.LONG),
                ('dwFlags', W.DWORD), ('szExeFile', W.WCHAR * 260)]


class THREADENTRY32(ctypes.Structure):
    _fields_ = [('dwSize', W.DWORD), ('cntUsage', W.DWORD), ('th32ThreadID', W.DWORD), ('th32OwnerProcessID', W.DWORD),
                ('tpBasePri', W.LONG), ('tpDeltaPri', W.LONG), ('dwFlags', W.DWORD)]


def find_pid():
    snap = k32.CreateToolhelp32Snapshot(0x2, 0)
    e = PROCESSENTRY32W()
    e.dwSize = ctypes.sizeof(e)
    pid, ok = None, k32.Process32FirstW(snap, ctypes.byref(e))
    while ok:
        if e.szExeFile.lower() == EXE.lower():
            pid = e.th32ProcessID
        ok = k32.Process32NextW(snap, ctypes.byref(e))
    k32.CloseHandle(snap)
    return pid


def threads(pid):
    snap = k32.CreateToolhelp32Snapshot(0x4, 0)
    e = THREADENTRY32()
    e.dwSize = ctypes.sizeof(e)
    out, ok = [], k32.Thread32First(snap, ctypes.byref(e))
    while ok:
        if e.th32OwnerProcessID == pid:
            out.append(e.th32ThreadID)
        ok = k32.Thread32Next(snap, ctypes.byref(e))
    k32.CloseHandle(snap)
    return out


def exe_base(h):
    arr = (ctypes.c_void_p * 1024)()
    need = W.DWORD()
    psapi.EnumProcessModulesEx(h, arr, ctypes.sizeof(arr), ctypes.byref(need), 3)
    for i in range(need.value // 8):
        buf = ctypes.create_unicode_buffer(260)
        psapi.GetModuleBaseNameW(h, arr[i], buf, 260)
        if buf.value.lower() == EXE.lower():
            return arr[i]
    return None


def read(h, addr, n):
    buf = ctypes.create_string_buffer(n)
    got = ctypes.c_size_t()
    if not k32.ReadProcessMemory(h, ctypes.c_void_p(addr), buf, n, ctypes.byref(got)) or got.value != n:
        return None
    return buf.raw


def alloc_near(h, base, size=4096):
    for k in range(1, 30000):
        for addr in (base - k * 0x10000, base + 0x9000000 + k * 0x10000):
            p = k32.VirtualAllocEx(h, ctypes.c_void_p(addr), size, MEM_COMMIT_RESERVE, PAGE_EXECUTE_READWRITE)
            if p:
                return p
    return None


def rip_of(th):
    raw = ctypes.create_string_buffer(1232 + 16)
    ctx = (ctypes.addressof(raw) + 15) & ~15
    ctypes.c_uint32.from_address(ctx + 0x30).value = 0x100001
    if not k32.GetThreadContext(th, ctypes.c_void_p(ctx)):
        return None
    return ctypes.c_uint64.from_address(ctx + 0xF8).value


def write_code(h, pid, addr, data):
    """Write code at addr with every thread of the game suspended outside the bytes being replaced."""
    for _ in range(50):
        handles = []
        for tid in threads(pid):
            th = k32.OpenThread(THREAD_SUSPEND_RESUME | THREAD_GET_CONTEXT, False, tid)
            if th and k32.SuspendThread(th) != 0xFFFFFFFF:
                handles.append(th)
            elif th:
                k32.CloseHandle(th)
        try:
            inside = [r for r in (rip_of(th) for th in handles) if r is not None and addr < r < addr + len(data)]
            if not inside:
                old = W.DWORD()
                k32.VirtualProtectEx(h, ctypes.c_void_p(addr), len(data), PAGE_EXECUTE_READWRITE, ctypes.byref(old))
                n = ctypes.c_size_t()
                ok = k32.WriteProcessMemory(h, ctypes.c_void_p(addr), data, len(data), ctypes.byref(n))
                k32.VirtualProtectEx(h, ctypes.c_void_p(addr), len(data), old.value, ctypes.byref(old))
                k32.FlushInstructionCache(h, ctypes.c_void_p(addr), len(data))
                return bool(ok) and n.value == len(data)
        finally:
            for th in handles:
                k32.ResumeThread(th)
                k32.CloseHandle(th)
        time.sleep(0.01)
    return False


def jmp_abs(target):
    return b'\xFF\x25\x00\x00\x00\x00' + struct.pack('<Q', target)


# ---------------------------------------------------------------- the patches
# Each: site RVA, original bytes (replaced by a 5-byte jmp to the stub plus nops), stub builder.
# A stub keeps two counters at stub + 0x200 (calls) and + 0x204 (skipped) where it counts.

def spin_stub(base, stub):
    sleep = k32.GetProcAddress(k32.GetModuleHandleW('kernel32.dll'), b'Sleep')
    return (b'\xB9\x01\x00\x00\x00'                      # mov ecx, 1
            + b'\x48\xB8' + struct.pack('<Q', sleep)     # mov rax, Sleep
            + b'\xFF\xD0'                                # call rax
            + bytes.fromhex('33c0f0440fb17b14')          # xor eax,eax; lock cmpxchg [rbx+0x14], r15d (the original check)
            + b'\x75\x0E'                                # jne exit
            + jmp_abs(base + 0x4337520)                  # loop
            + jmp_abs(base + 0x4337597))                 # exit: after the loop


def visual_stub(base, stub):
    def rel32(at, target):  # rip-relative displacement of an instruction ending at `at`
        return struct.pack('<i', target - at)
    calls, skipped = stub + 0x200, stub + 0x204
    c = bytearray()
    c += b'\xF0\xFF\x05' + rel32(stub + len(c) + 7, calls)             # lock inc dword [calls]
    c += b'\x8B\x42\x08'                                               # mov eax, [rdx+8]        new Num
    c += b'\x3D' + struct.pack('<i', VISUAL_LIMIT)                     # cmp eax, 300
    j1 = len(c); c += b'\x7E\x00'                                      # jle orig
    c += b'\x8B\x81\xB8\x01\x00\x00'                                   # mov eax, [rcx+0x1b8]    old Num
    c += b'\x3D' + struct.pack('<i', VISUAL_LIMIT)                     # cmp eax, 300
    j2 = len(c); c += b'\x7E\x00'                                      # jle orig
    c += b'\x48\x8B\x81\xA8\x01\x00\x00'                               # mov rax, [rcx+0x1a8]    InteractiveObject
    c += b'\x48\x85\xC0'                                               # test rax, rax
    j3 = len(c); c += b'\x74\x00'                                      # jz orig
    c += b'\xF6\x80\x49\x05\x00\x00\x01'                               # test byte [rax+0x549], 1  bVisual
    j4 = len(c); c += b'\x74\x00'                                      # jz orig
    c += b'\xF0\xFF\x05' + rel32(stub + len(c) + 7, skipped)           # lock inc dword [skipped]
    c += b'\xC3'                                                       # ret: nothing visible would change
    orig = len(c)
    c += b'\x48\x89\x5C\x24\x10'                                       # mov [rsp+0x10], rbx  (replaced instruction)
    c += jmp_abs(base + 0x41BA545)
    for j in (j1, j2, j3, j4):
        c[j + 1] = orig - (j + 2)
    return bytes(c)


PATCHES = [
    {'name': 'spin', 'rva': 0x433758D, 'original': bytes.fromhex('33c0f0440fb17b147489'), 'stub': spin_stub},
    {'name': 'visual_stack', 'rva': 0x41BA540, 'original': bytes.fromhex('48895c2410'), 'stub': visual_stub},
]


def stub_of(h, site):
    b = read(h, site, 5)
    if not b or b[0] != 0xE9:
        return None
    return site + 5 + struct.unpack('<i', b[1:5])[0]


def main():
    args = sys.argv[1:]
    undo, wait, stats = '--undo' in args, '--wait' in args, '--stats' in args
    only = set(args[args.index('--only') + 1].split(',')) if '--only' in args else None
    pid = find_pid()
    t_end = time.time() + 600
    while not pid and wait and time.time() < t_end:
        time.sleep(3)
        pid = find_pid()
    if not pid:
        print('game not running')
        return 1
    if wait:
        time.sleep(20)  # let the game map its modules
    h = k32.OpenProcess(PROCESS_ALL, False, pid)
    base = exe_base(h)
    if not base:
        print('game module not found')
        return 1
    rc = 0
    for p in PATCHES:
        if only and p['name'] not in only:
            continue
        site = base + p['rva']
        cur = read(h, site, len(p['original']))
        stub = stub_of(h, site)
        if stats:
            if stub:
                cnt = read(h, stub + 0x200, 8)
                calls, skipped = struct.unpack('<II', cnt) if cnt else (0, 0)
                print(f"{p['name']}: patched; calls {calls}, skipped {skipped}")
            else:
                print(f"{p['name']}: not patched")
            continue
        if undo:
            if stub is None:
                print(f"{p['name']}: not patched")
            elif write_code(h, pid, site, p['original']):
                print(f"{p['name']}: original code back")
            else:
                print(f"{p['name']}: ERROR could not restore")
                rc = 1
            continue
        if stub is not None:
            print(f"{p['name']}: already patched")
            continue
        if cur != p['original']:
            print(f"{p['name']}: unexpected bytes at the site (another game version?): {cur.hex() if cur else None}; left alone")
            rc = 1
            continue
        mem = alloc_near(h, base)
        if not mem or abs(mem - (site + 5)) >= 2 ** 31:
            print(f"{p['name']}: ERROR no memory near the game image")
            rc = 1
            continue
        code = p['stub'](base, mem)
        n = ctypes.c_size_t()
        k32.WriteProcessMemory(h, ctypes.c_void_p(mem), code, len(code), ctypes.byref(n))
        k32.FlushInstructionCache(h, ctypes.c_void_p(mem), len(code))
        jmp = b'\xE9' + struct.pack('<i', mem - (site + 5)) + b'\x90' * (len(p['original']) - 5)
        if write_code(h, pid, site, jmp):
            print(f"{p['name']}: patched (stub at {mem:#x})")
        else:
            print(f"{p['name']}: ERROR patch not written")
            rc = 1
    return rc


if __name__ == '__main__':
    sys.exit(main())
