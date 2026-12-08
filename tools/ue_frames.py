"""Read Unreal objects of the running game from outside (read-only), for perf_sampler.py: object names from the
UE5 name pool and the Blueprint call stack of a suspended thread.

Blueprint functions run in FFrame structs that the script VM puts on the native stack (FFrame: vtable +0,
Node (UFunction) +0x10, Object +0x18). The FFrame vtable is found on the first samples: a pointer into the
exe's read-only data whose +0x10 neighbour is an object of class "Function". After that every stack slot equal
to it starts a frame, and its function and the class it belongs to name the frame ("BP_GangCounter_C:Tick").
UE 5.4 layout: UObject ClassPrivate +0x10, NamePrivate +0x18 (comparison index), OuterPrivate +0x20.
Name pool (FNamePool, address from FName::ToString): blocks at +0x10, entry = block << 16 | offset, entry at
blocks[block] + offset * 2, header uint16: bit 0 wide, len = header >> 6.
"""
import ctypes
import struct


class UEReader:
    def __init__(self, k32, hproc, exe_base, exe_path, name_pool_rva):
        self.k32, self.h = k32, hproc
        self.pool = exe_base + name_pool_rva
        self.names, self.objnames, self.objclass = {}, {}, {}
        self.buf = ctypes.create_string_buffer(2048)
        d = open(exe_path, 'rb').read(4096)
        pe = struct.unpack_from('<I', d, 0x3c)[0]
        nsec = struct.unpack_from('<H', d, pe + 6)[0]
        optsz = struct.unpack_from('<H', d, pe + 20)[0]
        self.rdata = []
        for i in range(nsec):
            name, vs, va, rs, rp = struct.unpack_from('<8sIIII', d, pe + 24 + optsz + i * 40)
            chars = struct.unpack_from('<I', d, pe + 24 + optsz + i * 40 + 36)[0]
            if not (chars & 0x20000000) and not (chars & 0x80000000):  # not executable, not writable
                self.rdata.append((exe_base + va, exe_base + va + vs))
        self.vtables, self.not_vtable = set(), set()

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

    def name(self, idx):
        if idx in self.names:
            return self.names[idx]
        s = None
        blk = self.q(self.pool + 0x10 + (idx >> 16) * 8)
        if blk:
            e = blk + (idx & 0xFFFF) * 2
            hb = self.read(e, 2)
            if hb:
                hdr = struct.unpack('<H', hb)[0]
                n, wide = hdr >> 6, hdr & 1
                if 0 < n < 1024:
                    raw = self.read(e + 2, n * (2 if wide else 1))
                    if raw:
                        s = raw.decode('utf-16-le' if wide else 'latin-1', 'replace')
        self.names[idx] = s
        return s

    def obj_name(self, obj):
        if obj in self.objnames:
            return self.objnames[obj]
        b = self.read(obj, 0x28)
        s = None
        if b:
            idx, num = struct.unpack_from('<II', b, 0x18)
            base = self.name(idx)
            if base is not None:
                s = base if num == 0 else f'{base}_{num - 1}'
        if len(self.objnames) > 100000:
            self.objnames.clear()
        self.objnames[obj] = s
        return s

    def class_name(self, obj):
        cls = self.q(obj + 0x10)
        return self.obj_name(cls) if cls else None

    def in_rdata(self, v):
        for lo, hi in self.rdata:
            if lo <= v < hi:
                return True
        return False

    def bp_frames(self, qs, depth=4):
        """Blueprint frames on a stack (list of qwords from rsp up), innermost first: 'Class:Function'."""
        out = []
        n = len(qs)
        for i, v in enumerate(qs):
            if i + 3 >= n:
                break
            if v in self.vtables:
                pass
            elif not self.vtables or len(self.vtables) < 3:
                if v in self.not_vtable or not self.in_rdata(v):
                    continue
                node = qs[i + 2]
                if not node or node & 7 or self.class_name(node) != 'Function':
                    self.not_vtable.add(v)
                    continue
                self.vtables.add(v)
            else:
                continue
            node = qs[i + 2]
            fn = self.obj_name(node)
            outer = self.q(node + 0x20)
            cls = self.obj_name(outer) if outer else None
            if fn:
                label = f'{cls}:{fn}' if cls else fn
                if not out or out[-1] != label:
                    out.append(label)
                if len(out) >= depth:
                    break
        return out
