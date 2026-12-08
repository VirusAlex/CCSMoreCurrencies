"""Disassemble the function of a PE image around an RVA (x64), using its .pdata to find the function bounds.

Usage: python -I pe_disasm.py <libDir with capstone> <image.exe|dll> <rva hex> [<rva hex> ...] [--max 400]
Prints the function start/end from the exception directory, then the instructions, marking the given RVAs.
Calls to the image's import thunks are labelled with the imported name.
"""
import bisect
import struct
import sys

sys.path.insert(0, sys.argv[1])
import capstone  # noqa: E402

path = sys.argv[2]
args = [a for a in sys.argv[3:] if not a.startswith('--')]
marks = [int(a, 16) for a in args if a not in ('--max',)]
mx = int(sys.argv[sys.argv.index('--max') + 1]) if '--max' in sys.argv else 400
if '--max' in sys.argv:
    marks = [m for m in marks if m != mx]
d = open(path, 'rb').read()
pe = struct.unpack_from('<I', d, 0x3c)[0]
nsec = struct.unpack_from('<H', d, pe + 6)[0]
optsz = struct.unpack_from('<H', d, pe + 20)[0]
opt = pe + 24
image_base = struct.unpack_from('<Q', d, opt + 24)[0]
dd = opt + 112
secs = [struct.unpack_from('<8sIIII', d, opt + optsz + i * 40) for i in range(nsec)]


def off(rva):
    for name, vs, va, rs, rp in secs:
        if va <= rva < va + max(vs, rs):
            return rva - va + rp
    return None


exc_rva, exc_size = struct.unpack_from('<II', d, dd + 3 * 8)
funcs = []
o = off(exc_rva)
for i in range(exc_size // 12):
    b, e, u = struct.unpack_from('<III', d, o + i * 12)
    funcs.append((b, e))
funcs.sort()
starts = [f[0] for f in funcs]

# imports: IAT slot rva -> name
imp_rva, imp_size = struct.unpack_from('<II', d, dd + 1 * 8)
iat = {}
o = off(imp_rva)
while o is not None:
    oft, ts, fc, name_rva, ft = struct.unpack_from('<IIIII', d, o)
    if not name_rva:
        break
    dll = d[off(name_rva):off(name_rva) + 64].split(b'\0')[0].decode()
    th = off(oft or ft)
    k = 0
    while True:
        v = struct.unpack_from('<Q', d, th + k * 8)[0]
        if not v:
            break
        nm = f'#{v & 0xffff}' if v >> 63 else d[off(v & 0x7fffffff) + 2:off(v & 0x7fffffff) + 80].split(b'\0')[0].decode()
        iat[ft + k * 8] = f'{dll}!{nm}'
        k += 1
    o += 20

md = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_64)
done = set()
for m in marks:
    i = bisect.bisect_right(starts, m) - 1
    b, e = funcs[i] if i >= 0 and funcs[i][0] <= m < funcs[i][1] else (m - 64, m + 64)
    if (b, e) in done:
        continue
    done.add((b, e))
    print(f'== function {b:#x}-{e:#x} ({e - b} bytes) for rva {m:#x}')
    code = d[off(b):off(b) + (e - b)]
    n = 0
    for ins in md.disasm(code, b):
        note = ''
        if ins.mnemonic in ('call', 'jmp') and 'rip +' in ins.op_str:
            disp = int(ins.op_str.split('rip + ')[1].rstrip(']'), 16)
            note = '  ; ' + iat.get(ins.address + ins.size + disp, '?')
        elif ins.mnemonic == 'call' and ins.op_str.startswith('0x'):
            tgt = int(ins.op_str, 16)
            j = bisect.bisect_right(starts, tgt) - 1
            note = f'  ; sub_{tgt:x}'
        flag = ' <<<' if ins.address in marks else ''
        print(f'  {ins.address:#010x}: {ins.mnemonic:8s} {ins.op_str}{note}{flag}')
        n += 1
        if n >= mx:
            print('  ...')
            break
