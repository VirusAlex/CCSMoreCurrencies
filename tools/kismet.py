"""Compact pseudo-code printer for Blueprint bytecode in CUE4Parse JSON dumps.

Usage: python -I kismet.py <dump.json> [functionRegex] [--props]
Prints each matching function as numbered statements; --props also prints CDO properties.
"""
import json
import re
import sys


def short(obj_ref):
    if not isinstance(obj_ref, dict):
        return str(obj_ref)
    name = obj_ref.get('ObjectName', '')
    m = re.match(r"[^']*'(.*)'", name)
    return m.group(1) if m else name


def var(v):
    if isinstance(v, dict):
        prop = v.get('Property') or {}
        if prop.get('Name'):
            return prop['Name']
        if v.get('New'):
            return str(v['New'])
        return short(v.get('Owner', v))
    return str(v)


def fmt(e, depth=0):
    if e is None:
        return 'None'
    if isinstance(e, list):
        return ', '.join(fmt(x, depth) for x in e)
    if not isinstance(e, dict):
        return repr(e)
    t = e.get('Token', '')
    tk = t[3:] if t.startswith('EX_') else t
    if tk in ('LocalVariable', 'InstanceVariable', 'LocalOutVariable', 'DefaultVariable', 'ClassSparseDataVariable'):
        prefix = {'InstanceVariable': 'self.', 'DefaultVariable': 'default.'}.get(tk, '')
        return prefix + var(e.get('Variable'))
    if tk in ('Let', 'LetObj', 'LetBool', 'LetWeakObjPtr', 'LetDelegate', 'LetMulticastDelegate', 'LetValueOnPersistentFrame'):
        dst = e.get('Variable') or e.get('DestinationProperty')
        return f"{fmt(dst) if isinstance(dst, dict) and 'Token' in dst else var(dst)} = {fmt(e.get('Assignment') or e.get('Expression'))}"
    if tk in ('IntConst', 'FloatConst', 'DoubleConst', 'ByteConst', 'IntConstByte', 'Int64Const', 'UInt64Const', 'StringConst', 'UnicodeStringConst'):
        return repr(e.get('Value'))
    if tk == 'NameConst':
        return f"N'{e.get('Value')}'"
    if tk == 'TextConst':
        v = e.get('Value') or {}
        return f"T'{json.dumps(v, ensure_ascii=False)[:80]}'"
    if tk in ('True', 'False', 'Self', 'NoObject', 'Nothing', 'NoInterface', 'EndOfScript', 'PopExecutionFlow', 'EndParmValue'):
        return {'True': 'true', 'False': 'false', 'Self': 'self', 'NoObject': 'null', 'NoInterface': 'null'}.get(tk, tk)
    if tk in ('ObjectConst', 'SoftObjectConst'):
        return f"<{short(e.get('Value'))}>"
    if tk == 'StructConst':
        return f"{short(e.get('Struct'))}({fmt(e.get('Properties'))})"
    if tk in ('FinalFunction', 'LocalFinalFunction', 'CallMath', 'VirtualFunction', 'LocalVirtualFunction'):
        fn = e.get('Function') or e.get('StackNode') or e.get('VirtualFunctionName')
        fname = short(fn) if isinstance(fn, dict) else str(fn)
        return f"{fname}({fmt(e.get('Parameters'))})"
    if tk in ('Context', 'Context_FailSilent', 'ClassContext', 'InterfaceContext'):
        return f"{fmt(e.get('ObjectExpression'))}.{fmt(e.get('ContextExpression'))}"
    if tk == 'StructMemberContext':
        return f"{fmt(e.get('StructExpression'))}.{var(e.get('Property') if isinstance(e.get('Property'), dict) and 'Property' in e.get('Property') else {'Property': e.get('Property')})}"
    if tk == 'JumpIfNot':
        return f"if not ({fmt(e.get('BooleanExpression'))}) goto {e.get('CodeOffset')}"
    if tk == 'Jump':
        return f"goto {e.get('CodeOffset')}"
    if tk == 'PushExecutionFlow':
        return f"push_flow {e.get('PushingAddress')}"
    if tk == 'PopExecutionFlowIfNot':
        return f"if not ({fmt(e.get('BooleanExpression'))}) pop_flow"
    if tk == 'ComputedJump':
        return f"goto [{fmt(e.get('CodeOffsetExpression'))}]"
    if tk == 'Return':
        return f"return {fmt(e.get('ReturnExpression'))}"
    if tk in ('DynamicCast', 'MetaCast', 'ObjToInterfaceCast', 'CrossInterfaceCast', 'InterfaceToObjCast'):
        return f"cast<{short(e.get('ClassPtr'))}>({fmt(e.get('Target') or e.get('CastExpression'))})"
    if tk == 'PrimitiveCast':
        return f"{e.get('ConversionType')}({fmt(e.get('Target'))})"
    if tk == 'SetArray':
        return f"{fmt(e.get('AssigningProperty'))} = [{fmt(e.get('Elements'))}]"
    if tk == 'SetMap':
        vals = e.get('Values') or []
        inner = '; '.join(f"{fmt(v.get('Key'))}: {fmt(v.get('Value'))}" for v in vals)
        return f"{fmt(e.get('MapProperty'))} = {{{inner}}}"
    if tk == 'SetSet':
        return f"{fmt(e.get('SetProperty'))} = set({fmt(e.get('Elements'))})"
    if tk == 'SwitchValue':
        cases = '; '.join(f"{fmt(c.get('CaseIndexValueTerm'))} => {fmt(c.get('CaseTerm'))}" for c in e.get('Cases', []))
        return f"switch({fmt(e.get('IndexTerm'))}) {{{cases}; default => {fmt(e.get('DefaultTerm'))}}}"
    if tk == 'ArrayGetByRef':
        return f"{fmt(e.get('ArrayVariable'))}[{fmt(e.get('ArrayIndex'))}]"
    # generic fallback
    parts = []
    for k, v in e.items():
        if k in ('Token', 'StatementIndex'):
            continue
        if isinstance(v, (dict, list)):
            parts.append(f"{k}={fmt(v)}")
        else:
            parts.append(f"{k}={v}")
    return f"{tk}({', '.join(parts)})"


def main():
    sys.stdout.reconfigure(encoding='utf-8')
    path = sys.argv[1]
    rx = re.compile(sys.argv[2] if len(sys.argv) > 2 and not sys.argv[2].startswith('--') else '.', re.I)
    show_props = '--props' in sys.argv
    data = json.load(open(path, encoding='utf-8'))
    for e in data:
        if show_props and e.get('Name', '').startswith('Default__'):
            print(f"## CDO {e['Name']}")
            for k, v in (e.get('Properties') or {}).items():
                print(f"  {k} = {json.dumps(v, ensure_ascii=False)[:600]}")
        if e.get('Type') != 'Function' or not rx.search(e.get('Name', '')):
            continue
        params = [p.get('Name') for p in e.get('ChildProperties', []) if 'Parm' in str(p.get('PropertyFlags', ''))]
        print(f"\n### {e['Name']}({', '.join(params)})")
        for st in e.get('ScriptBytecode') or []:
            print(f"  {st.get('StatementIndex', '?'):>5}: {fmt(st)}")


if __name__ == '__main__':
    main()
