"""Strings a function of the game exe refers to (rip-relative lea/mov to text in .rdata), to guess what an unnamed
sub_<rva> is (log messages, console variable names, stat names), and the functions it calls directly.

Usage: python -I fn_strings.py <capstone lib dir> <rva hex> [<rva hex> ...] [--calls]
"""
import bisect
import os
import struct
import sys

sys.path.insert(0, sys.argv[1])
import capstone  # noqa: E402

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import perf_sampler as ps  # noqa: E402

d = open(ps.DEFAULT_EXE, 'rb').read()
pe = struct.unpack_from('<I', d, 0x3c)[0]
nsec = struct.unpack_from('<H', d, pe + 6)[0]
optsz = struct.unpack_from('<H', d, pe + 20)[0]
secs = [struct.unpack_from('<8sIIII', d, pe + 24 + optsz + i * 40) for i in range(nsec)]


def off(rva):
    for _, vs, va, rs, rp in secs:
        if va <= rva < va + min(vs, rs):
            return rva - va + rp
    return None


rva_p, size_p = struct.unpack_from('<II', d, pe + 24 + 112 + 3 * 8)
o = off(rva_p)
funcs = sorted(struct.unpack_from('<II', d, o + i * 12) for i in range(size_p // 12))
starts = [f[0] for f in funcs]


def text_at(rva):
    p = off(rva)
    if p is None:
        return None
    # UTF-16 text
    s = []
    i = p
    while i + 1 < len(d) and len(s) < 120:
        ch = struct.unpack_from('<H', d, i)[0]
        if ch == 0:
            break
        if not (32 <= ch < 0x2000):
            s = None
            break
        s.append(chr(ch))
        i += 2
    if s and len(s) >= 4:
        return 'u"' + ''.join(s) + '"'
    # ASCII text
    e = d.find(b'\0', p, p + 200)
    if e > p + 3 and all(32 <= c < 127 for c in d[p:e]):
        return '"' + d[p:e].decode() + '"'
    return None


md = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_64)
md.detail = True
show_calls = '--calls' in sys.argv
for a in [x for x in sys.argv[2:] if not x.startswith('--')]:
    rva = int(a, 16)
    i = bisect.bisect_right(starts, rva) - 1
    b, e = funcs[i]
    code = d[off(b):off(b) + (e - b)]
    print(f'== sub_{b:x} ({e - b} bytes)')
    seen, calls = [], []
    for ins in md.disasm(code, b):
        if ins.mnemonic in ('lea', 'mov') and 'rip' in ins.op_str:
            for op in ins.operands:
                if op.type == capstone.x86.X86_OP_MEM and op.mem.base == capstone.x86.X86_REG_RIP:
                    t = text_at(ins.address + ins.size + op.mem.disp)
                    if t and t not in seen:
                        seen.append(t)
        if show_calls and ins.mnemonic == 'call' and ins.operands and ins.operands[0].type == capstone.x86.X86_OP_IMM:
            calls.append(f'sub_{ins.operands[0].imm:x}')
    for t in seen[:40]:
        print('   ', t)
    if show_calls:
        print('    calls:', ' '.join(dict.fromkeys(calls)))
