"""Read the Lua call stack of a UE4SS mod from outside the game process (read-only), for perf_sampler.py.

UE4SS 3.0 embeds Lua 5.4: every Lua mod runs in its own lua_State. A suspended thread that is inside Lua
has the lua_State pointer somewhere on its native stack; candidates are validated by the Lua 5.4 layout
(the state's tag is LUA_VTHREAD, its global_State points back to a main thread of the same global state)
and the innermost running one is walked: L->ci and its previous CallInfos give the closures being run:
a Lua function gives its chunk (the mod's file) and current line, a C function its address (a UE4SS
binding such as FindFirstOf, or the game's code reached through a UObject call).
Layout (Lua 5.4.6, x64): lua_State: tt +8, l_G +24, ci +32, base_ci +96. CallInfo: func +0, previous +16,
u.l.savedpc +32. LClosure: p +24. CClosure: f +24. Proto: linedefined +44, sizelineinfo +28,
sizeabslineinfo +40, code +64, lineinfo +88, abslineinfo +96, source +112. TString: shrlen +11,
lnglen +16, contents +24.
"""
import ctypes
import re
import struct

LUA_VTHREAD, LUA_VLCL, LUA_VLCF, LUA_VCCL = 8, 6, 22, 38


class LuaWalker:
    def __init__(self, k32, hproc, modules):
        self.k32, self.h = k32, hproc
        self.mods = modules
        self.valid, self.invalid = {}, set()   # lua_State address -> global_State
        self.globals = set()
        self.buf = ctypes.create_string_buffer(4096)
        self.protos, self.sources = {}, {}

    def read(self, addr, n):
        if not (0x10000 <= addr < 0x7FFFFFFF0000):
            return None
        got = ctypes.c_size_t()
        if not self.k32.ReadProcessMemory(self.h, ctypes.c_void_p(addr), self.buf, n, ctypes.byref(got)) or got.value != n:
            return None
        return self.buf.raw[:n]

    def q(self, addr):
        b = self.read(addr, 8)
        return struct.unpack('<Q', b)[0] if b else None

    def in_module(self, v):
        for lo, hi, _ in self.mods:
            if lo <= v < hi:
                return True
        return False

    def is_state(self, v):
        if v in self.valid:
            return True
        if v in self.invalid or v & 7 or not (0x10000 <= v < 0x7FFFFFFF0000) or self.in_module(v):
            return False
        ok = False
        b = self.read(v, 40)
        if b and b[8] == LUA_VTHREAD:
            g = struct.unpack_from('<Q', b, 24)[0]
            if g in self.globals:
                ok = True
            else:
                gb = self.read(g, 1024) if g and not (g & 7) else None
                if gb:
                    for off in range(0, 1024, 8):
                        m = struct.unpack_from('<Q', gb, off)[0]
                        if m and not (m & 7):
                            mb = self.read(m, 32)
                            if mb and mb[8] == LUA_VTHREAD and struct.unpack_from('<Q', mb, 24)[0] == g:
                                ok = True
                                self.globals.add(g)
                                break
        if ok:
            self.valid[v] = True
        else:
            if len(self.invalid) > 200000:
                self.invalid.clear()
            self.invalid.add(v)
        return ok

    def source(self, ts):
        if ts in self.sources:
            return self.sources[ts]
        b = self.read(ts, 24)
        s = '?'
        if b:
            tt, shrlen = b[8], b[11]
            n = shrlen if tt == 4 else struct.unpack_from('<Q', b, 16)[0]
            if 0 < n < 1024:
                c = self.read(ts + 24, n)
                if c:
                    s = c.decode('utf-8', 'replace')
        # keep "<mod>/<file>" of a path like @G:\...\Mods\autopack\Scripts\main.lua
        m = re.search(r'[\\/]Mods[\\/]([^\\/]+)[\\/](?:.*[\\/])?([^\\/]+)$', s)
        short = f'{m.group(1)}/{m.group(2)}' if m else s.lstrip('@')[-60:]
        self.sources[ts] = short
        return short

    def proto(self, p):
        if p in self.protos:
            return self.protos[p]
        b = self.read(p, 120)
        info = None
        if b:
            sizelineinfo, sizeabs, linedefined = struct.unpack_from('<i', b, 28)[0], struct.unpack_from('<i', b, 40)[0], struct.unpack_from('<i', b, 44)[0]
            code, lineinfo, absline, src = (struct.unpack_from('<Q', b, o)[0] for o in (64, 88, 96, 112))
            li = self.read(lineinfo, sizelineinfo) if 0 < sizelineinfo < 4096 and lineinfo else None
            ab = self.read(absline, sizeabs * 8) if 0 < sizeabs < 512 and absline else None
            info = (self.source(src), linedefined, code,
                    [x if x < 128 else x - 256 for x in li] if li else None,
                    [struct.unpack_from('<ii', ab, i * 8) for i in range(sizeabs)] if ab else [])
        self.protos[p] = info
        return info

    @staticmethod
    def line(info, pc):
        src, linedefined, code, lineinfo, absline = info
        if lineinfo is None or pc < 0:
            return linedefined
        basepc, line = -1, linedefined
        if absline and pc >= absline[0][0]:
            i = 0
            while i + 1 < len(absline) and pc >= absline[i + 1][0]:
                i += 1
            basepc, line = absline[i]
        while basepc < pc and basepc + 1 < len(lineinfo):
            basepc += 1
            line += lineinfo[basepc]
        return line

    def walk(self, L, depth=6):
        """Frames of the running Lua state L, innermost first: ('lua', 'mod/file.lua:line') or ('c', address)."""
        frames = []
        ci = self.q(L + 32)
        base = L + 96
        n = 0
        while ci and ci != base and n < 40 and len(frames) < depth:
            n += 1
            cb = self.read(ci, 40)
            if not cb:
                break
            func, prev, savedpc = struct.unpack_from('<Q', cb, 0)[0], struct.unpack_from('<Q', cb, 16)[0], struct.unpack_from('<Q', cb, 32)[0]
            tv = self.read(func, 9)
            if tv:
                val, tt = struct.unpack_from('<Q', tv, 0)[0], tv[8] & 0x3f
                if tt == LUA_VLCL:
                    p = self.q(val + 24)
                    info = self.proto(p) if p else None
                    if info:
                        pc = (savedpc - info[2]) // 4 - 1 if savedpc and info[2] else -1
                        frames.append(('lua', f'{info[0]}:{self.line(info, pc)}'))
                elif tt == LUA_VLCF:
                    frames.append(('c', val))
                elif tt == LUA_VCCL:
                    f = self.q(val + 24)
                    if f:
                        frames.append(('c', f))
            ci = prev
        return frames

    def running_state(self, stack_qwords):
        """The innermost (nearest to rsp) valid lua_State on the stack that is running a call."""
        for v in stack_qwords:
            if v and self.is_state(v):
                ci = self.q(v + 32)
                if ci and ci != v + 96:
                    return v
        return None
