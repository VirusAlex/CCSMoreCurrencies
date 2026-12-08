"""Stop two of the game's worker threads from burning a CPU core each while they have nothing to do.

Cash Cleaner Simulator runs its object grouping and container placement in threads "AsyncRoutine_ObjectGrouping"
and "AsyncRoutine_ContainerPlacement". Their loop (exe RVA 0x4337520..0x4337597) is a pure busy wait:

    loop: if (CAS(Ready, 0, 0) succeeds) { compute; Ready = 1 }      ; Ready: [rbx+0x10]
          if (CAS(Stop, 0, 0) succeeds) goto loop                     ; Stop:  [rbx+0x14]

While the game thread has not taken the last result (Ready == 1) the thread spins at 100% on one core,
which steals time and turbo from the game and render threads. This patch runs the "Stop" check of the
loop in a small piece of code that first calls Sleep(1): the worker waits a millisecond between checks
instead of spinning. Nothing else changes; the game files are not touched (the patch lives in the running
process only and is gone when the game exits).

Usage: python -I async_spin_patch.py [--undo] [--wait]     (--wait: wait for the game to start, then patch)
The bytes at the patch site are checked first: another game version is left alone.
"""
import ctypes
import ctypes.wintypes as W
import struct
import sys
import time

k32 = ctypes.WinDLL('kernel32', use_last_error=True)
psapi = ctypes.WinDLL('psapi', use_last_error=True)
EXE = 'CashCleanerSim-Win64-Shipping.exe'
SITE_RVA = 0x433758D        # xor eax,eax; lock cmpxchg [rbx+0x14],r15d; je loop
LOOP_RVA, EXIT_RVA = 0x4337520, 0x4337597
ORIGINAL = bytes.fromhex('33c0f0440fb17b147489')
PROCESS_ALL = 0x0008 | 0x0010 | 0x0020 | 0x0400  # VM_OPERATION, VM_READ, VM_WRITE, QUERY_INFORMATION
MEM_COMMIT_RESERVE, PAGE_EXECUTE_READWRITE = 0x3000, 0x40
THREAD_SUSPEND_RESUME, THREAD_GET_CONTEXT = 0x2, 0x8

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
    # within +-2 GB of the exe so that a 5-byte jmp reaches it: try below the image, then above it
    for k in range(1, 30000):
        for addr in (base - k * 0x10000, base + 0x9000000 + k * 0x10000):
            p = k32.VirtualAllocEx(h, ctypes.c_void_p(addr), size, MEM_COMMIT_RESERVE, PAGE_EXECUTE_READWRITE)
            if p:
                return p
    return None


def rip_of(th):
    raw = ctypes.create_string_buffer(1232 + 16)
    ctx = (ctypes.addressof(raw) + 15) & ~15
    ctypes.c_uint32.from_address(ctx + 0x30).value = 0x100001  # CONTEXT_AMD64 | CONTEXT_CONTROL
    if not k32.GetThreadContext(th, ctypes.c_void_p(ctx)):
        return None
    return ctypes.c_uint64.from_address(ctx + 0xF8).value


def write_code(h, pid, addr, data):
    """Write code at addr with every thread of the game suspended outside the bytes being replaced."""
    for attempt in range(50):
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


def main():
    undo, wait = '--undo' in sys.argv, '--wait' in sys.argv
    pid = find_pid()
    t_end = time.time() + 600
    while not pid and wait and time.time() < t_end:  # wait up to 10 minutes for the game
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
    site = base + SITE_RVA
    cur = read(h, site, len(ORIGINAL))
    patched = cur is not None and cur[0] == 0xE9
    if undo:
        if not patched:
            print('not patched')
            return 0
        ok = write_code(h, pid, site, ORIGINAL)
        print('restored the original loop' if ok else 'ERROR: could not restore')
        return 0 if ok else 1
    if patched:
        print('already patched')
        return 0
    if cur != ORIGINAL:
        print('unexpected bytes at the patch site (another game version?): %s; nothing changed' % (cur.hex() if cur else None))
        return 1
    sleep = k32.GetProcAddress(k32.GetModuleHandleW('kernel32.dll'), b'Sleep')
    cave = alloc_near(h, base)
    if not cave or abs(cave - (site + 5)) >= 2 ** 31:
        print('ERROR: no memory near the game image')
        return 1
    code = (b'\xB9\x01\x00\x00\x00'                      # mov ecx, 1
            + b'\x48\xB8' + struct.pack('<Q', sleep)     # mov rax, Sleep
            + b'\xFF\xD0'                                # call rax
            + ORIGINAL[:8]                               # xor eax,eax; lock cmpxchg [rbx+0x14], r15d
            + b'\x75\x0E'                                # jne exit
            + b'\xFF\x25\x00\x00\x00\x00' + struct.pack('<Q', base + LOOP_RVA)   # jmp loop
            + b'\xFF\x25\x00\x00\x00\x00' + struct.pack('<Q', base + EXIT_RVA))  # exit: jmp after the loop
    n = ctypes.c_size_t()
    if not k32.WriteProcessMemory(h, ctypes.c_void_p(cave), code, len(code), ctypes.byref(n)):
        print('ERROR: cannot write the stub')
        return 1
    k32.FlushInstructionCache(h, ctypes.c_void_p(cave), len(code))
    jmp = b'\xE9' + struct.pack('<i', cave - (site + 5)) + b'\x90' * 5
    ok = write_code(h, pid, site, jmp)
    print(('patched: the AsyncRoutine workers sleep 1 ms between checks (stub at %#x)' % cave) if ok else 'ERROR: patch not written')
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
