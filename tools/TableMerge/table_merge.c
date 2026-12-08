/*
 * table_merge.dll: the currency packs' rows in the game's tables of bills, currency symbols and bill/pack materials,
 * added to the bytecode of the loaded Blueprint functions that build them (FL_InteractiveObject.GetDenominations,
 * .GetCurrencies, FL_Visual."Get Desired Bill Material", "Get Desired Pack Material").
 *
 * The game builds these tables from map literals on every call. NewCurrencyCore's paks bring copies of the two
 * function libraries with the packs' rows in them, but of several copies of a package the game takes the one in the
 * container whose name comes first, and another mod's copy may win (New Banknotes: "NewBanknotes_P"). Its table then
 * lacks the packs' rows, and adding them from Lua on every call costs seconds of game thread a minute. This dll adds
 * them once, at start, to whichever copy is loaded: in the function's map literal (EX_SetMap) it appends, for every
 * row the literal lacks, a copy of the literal's last element with the row's tag, currency, amount or materials.
 *
 * Loaded by NewCurrencyCore (Scripts/table_merge.lua) with package.loadlib(path, "merge_tables"); Lua calls it as a
 * plain C function (it takes the lua_State, returns 0 results, the Lua API is not used). Input: merge_in.txt next to
 * the dll, written by Lua:
 *     dry 0|1                                          1: only check and report
 *     func <UFunction address hex> bills|symbols|materials <anchor name index>
 *     row <tag index> <currency tag index> <units>      (bills)
 *     sym <tag index> <symbol, UTF-8, rest of the line> (symbols)
 *     mat <tag index> <normal> <fake> <rare>           (materials: object addresses hex)
 * The literal changed is the one with a key named by the anchor (the game's USD 10, or USD for the symbols).
 * Output: merge_out.txt, one line per function: "ok <address> <added> <bytes before> <bytes after>" or
 * "skip <address> <reason>". A function whose bytecode is not read exactly as expected is left as it is.
 *
 * Second job, kind "layout": the order layout of NewCurrencyCore_PerfOrders_P (the Performance part) in another mod's
 * copy of BP_QuestGenerator (New Banknotes changes another function of it, so its GenerateStartingMoney is the game's).
 * StoryBuilder perf-orders turns six top-level statements of GenerateStartingMoney that copy an array element again
 * (Array_Get of values the function already has) into a jump over them, padded with EX_Nothing; the bytecode keeps its
 * size and offsets. Here the same is done in memory, when the function is the tested one: the hash of its bytecode
 * with pointers and names left out (they differ from run to run) must be the expected one, and each statement must
 * start at its offset and call the given Array_Get. Input lines after "func <address> layout 0":
 *     call <Array_Get address hex>, hash <expected hash hex>, at <statement offset> (six times)
 * Output: "ok <address> <patched> <size> <size> (...)"; a function already patched (the core's pak won) is left.
 *
 * The function's bytecode (UStruct::Script) and the engine's allocator come from UE4SS.dll's exports
 * (RC::Unreal::UStruct::GetScript, RC::Unreal::FMemory::Realloc), so the new buffer belongs to the game's allocator
 * as the old one did. In-memory bytecode (UE 5.4, 64-bit): object and property pointers 8 bytes, names (FScriptName)
 * 12, jump targets absolute uint32 offsets; the ones after the inserted bytes are moved.
 */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define EXPORT __declspec(dllexport)

typedef struct { uint8_t *data; int32_t num, max; } ByteArray;
typedef ByteArray *(*GetScriptFn)(void *self);
typedef void *(*ReallocFn)(void *original, size_t count, uint32_t alignment);

enum {
    EX_LocalVariable = 0x00, EX_InstanceVariable = 0x01, EX_DefaultVariable = 0x02, EX_Return = 0x04, EX_Jump = 0x06,
    EX_JumpIfNot = 0x07, EX_Nothing = 0x0B, EX_Let = 0x0F, EX_ClassContext = 0x12, EX_MetaCast = 0x13, EX_LetBool = 0x14,
    EX_EndFunctionParms = 0x16, EX_Self = 0x17, EX_Context = 0x19, EX_Context_FailSilent = 0x1A,
    EX_VirtualFunction = 0x1B, EX_FinalFunction = 0x1C, EX_IntConst = 0x1D, EX_FloatConst = 0x1E, EX_StringConst = 0x1F,
    EX_ObjectConst = 0x20, EX_NameConst = 0x21, EX_ByteConst = 0x24, EX_IntZero = 0x25, EX_IntOne = 0x26, EX_True = 0x27,
    EX_False = 0x28, EX_NoObject = 0x2A, EX_IntConstByte = 0x2C, EX_DynamicCast = 0x2E, EX_StructConst = 0x2F,
    EX_EndStructConst = 0x30, EX_SetArray = 0x31, EX_EndArray = 0x32, EX_UnicodeStringConst = 0x34, EX_Int64Const = 0x35,
    EX_UInt64Const = 0x36, EX_DoubleConst = 0x37, EX_Cast = 0x38, EX_SetSet = 0x39, EX_EndSet = 0x3A, EX_SetMap = 0x3B,
    EX_EndMap = 0x3C, EX_StructMemberContext = 0x42, EX_LocalVirtualFunction = 0x45, EX_LocalFinalFunction = 0x46,
    EX_LocalOutVariable = 0x48, EX_PushExecutionFlow = 0x4C, EX_PopExecutionFlow = 0x4D, EX_ComputedJump = 0x4E,
    EX_PopExecutionFlowIfNot = 0x4F, EX_EndOfScript = 0x53, EX_LetObj = 0x5F, EX_LetWeakObjPtr = 0x60,
    EX_ArrayConst = 0x65, EX_EndArrayConst = 0x66, EX_SoftObjectConst = 0x67, EX_CallMath = 0x68, EX_SwitchValue = 0x69,
    EX_ArrayGetByRef = 0x6B, EX_ClassSparseDataVariable = 0x6C, EX_FieldPathConst = 0x6D
};

#define MAX_FIX 1024
#define MAX_ELEMENTS 4096
#define MAX_TOKENS 16

typedef struct {
    const uint8_t *s;
    int n, err, badop, badat;
    int fix[MAX_FIX], nfix;                           /* positions of absolute jump targets (uint32) */
    int collect;                                      /* record the payload positions below */
    int names[MAX_TOKENS], nnames, ints[MAX_TOKENS], nints, objs[MAX_TOKENS], nobjs, strings;
    uint8_t *hidden;                                  /* when set: 1 for the bytes of pointers and names */
} Walk;

typedef struct { int key, value, end; } Element;
typedef struct { int start, numAt, endAt, count; Element *el; } MapLiteral;

static int need(Walk *w, int at, int k)
{
    if (at < 0 || at + k > w->n) { if (!w->err) w->err = 1; return 0; }
    return 1;
}
static void add_fix(Walk *w, int at)
{
    if (w->nfix < MAX_FIX) w->fix[w->nfix++] = at; else w->err = 3;
}
static void hide(Walk *w, int at, int len)
{
    if (w->hidden) memset(w->hidden + at, 1, (size_t)len);
}
static void note(int *list, int *n, int at, Walk *w)
{
    if (!w->collect) return;
    if (*n < MAX_TOKENS) list[(*n)++] = at; else w->err = 4;
}

static int expr(Walk *w, int at);

static int params(Walk *w, int at)
{
    while (at >= 0 && need(w, at, 1)) {
        if (w->s[at] == EX_EndFunctionParms) return at + 1;
        at = expr(w, at);
    }
    return -1;
}

/* the offset after the expression at `at`, -1 when it is not read (w->err says why) */
static int expr(Walk *w, int at)
{
    if (w->err || !need(w, at, 1)) return -1;
    const int op = w->s[at++];
    switch (op) {
    case EX_LocalVariable: case EX_InstanceVariable: case EX_DefaultVariable: case EX_LocalOutVariable:
    case EX_ClassSparseDataVariable:
        if (!need(w, at, 8)) return -1;
        hide(w, at, 8);
        return at + 8;
    case EX_Int64Const: case EX_UInt64Const: case EX_DoubleConst:
        return need(w, at, 8) ? at + 8 : -1;
    case EX_ObjectConst:
        if (!need(w, at, 8)) return -1;
        note(w->objs, &w->nobjs, at, w);
        hide(w, at, 8);
        return at + 8;
    case EX_NameConst:
        if (!need(w, at, 12)) return -1;
        note(w->names, &w->nnames, at, w);
        hide(w, at, 12);
        return at + 12;
    case EX_IntConst:
        if (!need(w, at, 4)) return -1;
        note(w->ints, &w->nints, at, w);
        return at + 4;
    case EX_FloatConst:
        return need(w, at, 4) ? at + 4 : -1;
    case EX_ByteConst: case EX_IntConstByte:
        return need(w, at, 1) ? at + 1 : -1;
    case EX_Nothing: case EX_IntZero: case EX_IntOne: case EX_True: case EX_False: case EX_NoObject: case EX_Self:
    case EX_EndOfScript: case EX_PopExecutionFlow:
        return at;
    case EX_Return: case EX_PopExecutionFlowIfNot: case EX_ComputedJump: case EX_SoftObjectConst: case EX_FieldPathConst:
        return expr(w, at);                           /* the soft object and field paths are a string expression */
    case EX_ArrayConst:                               /* inner property, count, elements, end */
        if (!need(w, at, 12)) return -1;
        hide(w, at, 8);
        at += 12;
        while (at >= 0 && need(w, at, 1)) {
            if (w->s[at] == EX_EndArrayConst) return at + 1;
            at = expr(w, at);
        }
        return -1;
    case EX_Jump: case EX_PushExecutionFlow:
        if (!need(w, at, 4)) return -1;
        add_fix(w, at);
        return at + 4;
    case EX_JumpIfNot:
        if (!need(w, at, 4)) return -1;
        add_fix(w, at);
        return expr(w, at + 4);
    case EX_Let:
        if (!need(w, at, 8)) return -1;
        hide(w, at, 8);
        at = expr(w, at + 8);
        return at < 0 ? -1 : expr(w, at);
    case EX_LetBool: case EX_LetObj: case EX_LetWeakObjPtr: case EX_ArrayGetByRef:
        at = expr(w, at);
        return at < 0 ? -1 : expr(w, at);
    case EX_Context: case EX_Context_FailSilent: case EX_ClassContext:
        at = expr(w, at);                             /* object, then skip size (relative) and r-value property */
        if (at < 0 || !need(w, at, 12)) return -1;
        hide(w, at + 4, 8);
        return expr(w, at + 12);
    case EX_StructMemberContext: case EX_DynamicCast: case EX_MetaCast:
        if (!need(w, at, 8)) return -1;
        hide(w, at, 8);
        return expr(w, at + 8);
    case EX_Cast:
        if (!need(w, at, 1)) return -1;
        return expr(w, at + 1);
    case EX_FinalFunction: case EX_LocalFinalFunction: case EX_CallMath:
        if (!need(w, at, 8)) return -1;
        hide(w, at, 8);
        return params(w, at + 8);
    case EX_VirtualFunction: case EX_LocalVirtualFunction:
        if (!need(w, at, 12)) return -1;
        hide(w, at, 12);
        return params(w, at + 12);
    case EX_StringConst:
        if (w->collect) w->strings++;
        while (need(w, at, 1)) if (w->s[at++] == 0) return at;
        return -1;
    case EX_UnicodeStringConst:
        if (w->collect) w->strings++;
        while (need(w, at, 2)) {
            const int zero = w->s[at] == 0 && w->s[at + 1] == 0;
            at += 2;
            if (zero) return at;
        }
        return -1;
    case EX_StructConst:
        if (!need(w, at, 12)) return -1;              /* struct pointer, serialized size */
        hide(w, at, 8);
        at += 12;
        while (at >= 0 && need(w, at, 1)) {
            if (w->s[at] == EX_EndStructConst) return at + 1;
            at = expr(w, at);
        }
        return -1;
    case EX_SetArray:
        at = expr(w, at);
        while (at >= 0 && need(w, at, 1)) {
            if (w->s[at] == EX_EndArray) return at + 1;
            at = expr(w, at);
        }
        return -1;
    case EX_SetSet: case EX_SetMap: {
        const int end = op == EX_SetMap ? EX_EndMap : EX_EndSet;
        at = expr(w, at);
        if (at < 0 || !need(w, at, 4)) return -1;
        at += 4;
        while (at >= 0 && need(w, at, 1)) {
            if (w->s[at] == end) return at + 1;
            at = expr(w, at);
        }
        return -1;
    }
    case EX_SwitchValue: {
        if (!need(w, at, 6)) return -1;
        uint16_t cases;
        memcpy(&cases, w->s + at, 2);
        add_fix(w, at + 2);                           /* end of the switch */
        at = expr(w, at + 6);                         /* index */
        for (int i = 0; i < cases && at >= 0; i++) {
            at = expr(w, at);                         /* case value */
            if (at < 0 || !need(w, at, 4)) return -1;
            add_fix(w, at);                           /* next case */
            at = expr(w, at + 4);                     /* case result */
        }
        return at < 0 ? -1 : expr(w, at);             /* default */
    }
    default:
        if (!w->err) { w->err = 2; w->badop = op; w->badat = at - 1; }
        return -1;
    }
}

/* a map literal statement at `at` with the positions of its elements */
static int read_map(Walk *w, int at, MapLiteral *m)
{
    m->start = at;
    at = expr(w, at + 1);                             /* the map variable */
    if (at < 0 || !need(w, at, 4)) return -1;
    m->numAt = at;
    at += 4;
    m->count = 0;
    while (at >= 0 && need(w, at, 1)) {
        if (w->s[at] == EX_EndMap) { m->endAt = at; return at + 1; }
        if (m->count >= MAX_ELEMENTS) { w->err = 5; return -1; }
        Element *e = &m->el[m->count];
        e->key = at;
        at = expr(w, at);
        if (at < 0) return -1;
        e->value = at;
        at = expr(w, at);
        if (at < 0) return -1;
        e->end = at;
        m->count++;
    }
    return -1;
}

/* a key of a tag map: StructConst { NameConst } -> the position of its FScriptName, -1 if not that */
static int key_name(const uint8_t *s, int key, int end)
{
    if (end - key != 27 || s[key] != EX_StructConst || s[key + 13] != EX_NameConst || s[key + 26] != EX_EndStructConst)
        return -1;
    return key + 14;
}
static uint32_t u32(const uint8_t *p) { uint32_t v; memcpy(&v, p, 4); return v; }
static void put32(uint8_t *p, uint32_t v) { memcpy(p, &v, 4); }
static void put64(uint8_t *p, uint64_t v) { memcpy(p, &v, 8); }

static wchar_t g_dir[MAX_PATH];
static FILE *g_out;

static void say(const char *fmt, ...)
{
    if (!g_out) return;
    va_list ap;
    va_start(ap, fmt);
    vfprintf(g_out, fmt, ap);
    va_end(ap);
    fputc('\n', g_out);
    fflush(g_out);
}

typedef struct { uint32_t tag, currency; int32_t units; uint64_t obj[3]; char symbol[64]; } Row;
typedef struct {
    uint64_t address; char kind[16]; uint32_t anchor; Row *rows; int nrows;
    uint64_t call, hash; int at[16], nat;            /* layout */
} Func;

/* appends to the buffer; returns 0 when full */
static int append(uint8_t *buf, int *len, int cap, const void *src, int n)
{
    if (*len + n > cap) return 0;
    memcpy(buf + *len, src, n);
    *len += n;
    return 1;
}

static void merge_one(Func *f, int dry, GetScriptFn get_script, ReallocFn realloc_fn)
{
    ByteArray *script = get_script((void *)(uintptr_t)f->address);
    if (!script || !script->data || script->num <= 0 || script->num > script->max) {
        say("skip %llx no bytecode", f->address);
        return;
    }
    const uint8_t *s = script->data;
    const int n = script->num;
    if (s[n - 1] != EX_EndOfScript) { say("skip %llx bytecode does not end with EX_EndOfScript", f->address); return; }
    MapLiteral target = {0};
    int found = 0;
    Walk *w = calloc(1, sizeof(Walk));
    Element *el = calloc(MAX_ELEMENTS, sizeof(Element));
    uint8_t *add = NULL;
    if (!w || !el) { say("skip %llx out of memory", f->address); goto done; }
    w->s = s;
    w->n = n;
    /* every statement read; the map literal with the anchor key kept */
    int at = 0, ended = 0;
    while (at >= 0 && at < n && !ended) {
        if (s[at] == EX_EndOfScript) { ended = 1; at++; break; }
        if (s[at] == EX_SetMap) {
            MapLiteral m = {0};
            m.el = el;
            const int next = read_map(w, at, &m);
            if (next < 0) break;
            int has = 0;
            for (int i = 0; i < m.count && !has; i++) {
                const int name = key_name(s, m.el[i].key, m.el[i].value);
                has = name >= 0 && u32(s + name) == f->anchor;
            }
            if (has) {
                if (found) { say("skip %llx two map literals have the anchor key", f->address); goto done; }
                found = 1;
                target = m;
                target.el = malloc(sizeof(Element) * (m.count ? m.count : 1));
                if (!target.el) { say("skip %llx out of memory", f->address); goto done; }
                memcpy(target.el, m.el, sizeof(Element) * m.count);
            }
            at = next;
        } else {
            at = expr(w, at);
        }
    }
    if (w->err || !ended || at != n) {
        say("skip %llx bytecode not read (error %d, op 0x%02X at %d, stopped at %d of %d)", f->address, w->err, w->badop,
            w->badat, at, n);
        goto done;
    }
    if (!found || target.count == 0) { say("skip %llx no map literal with the anchor key", f->address); goto done; }

    /* the template: the literal's last element */
    const Element t = target.el[target.count - 1];
    const int keyName = key_name(s, t.key, t.value);
    if (keyName < 0) { say("skip %llx the last key is not a tag", f->address); goto done; }
    const uint32_t tCmp = u32(s + keyName), tDisp = u32(s + keyName + 4), tNum = u32(s + keyName + 8);
    /* FScriptName: ComparisonIndex, DisplayIndex, Number. In this build the display index is 0 (names are not case
       preserving), elsewhere it equals the comparison index; the number must be 0 (no "_<n>" suffix) */
    if ((tDisp != tCmp && tDisp != 0) || tNum != 0) {
        say("skip %llx the template name is not a plain one (%u %u %u, anchor %u)", f->address, tCmp, tDisp, tNum, f->anchor);
        goto done;
    }
    const int displayCopy = tDisp == tCmp;
    Walk v = {0};
    v.s = s;
    v.n = n;
    v.collect = 1;
    if (expr(&v, t.value) != t.end || v.err) { say("skip %llx template value not read", f->address); goto done; }
    if (!strcmp(f->kind, "bills")) {
        if (v.nnames != 1 || v.nints != 1 || v.nobjs != 0 || v.strings != 0) {
            say("skip %llx template value is not a money value (%d names, %d ints)", f->address, v.nnames, v.nints);
            goto done;
        }
        const uint32_t cDisp = u32(s + v.names[0] + 4);
        if ((cDisp != u32(s + v.names[0]) && cDisp != 0) || u32(s + v.names[0] + 8) != 0 || (cDisp != 0) != displayCopy) {
            say("skip %llx template currency is not a plain name", f->address);
            goto done;
        }
    } else if (!strcmp(f->kind, "materials")) {
        if (v.nobjs != 3 || v.nnames != 0 || v.nints != 0) {
            say("skip %llx template value is not three materials (%d objects)", f->address, v.nobjs);
            goto done;
        }
    } else if (!strcmp(f->kind, "symbols")) {
        if (s[t.value] != EX_StringConst && s[t.value] != EX_UnicodeStringConst) {
            say("skip %llx template value is not a string", f->address);
            goto done;
        }
    } else {
        say("skip %llx unknown kind %s", f->address, f->kind);
        goto done;
    }

    /* the rows the literal lacks, built from the template */
    const int keyLen = t.value - t.key, valueLen = t.end - t.value;
    const int cap = f->nrows * (keyLen + valueLen + 2 * 64 + 4) + 16;
    add = malloc(cap);
    if (!add) { say("skip %llx out of memory", f->address); goto done; }
    int len = 0, added = 0, present = 0;
    for (int r = 0; r < f->nrows; r++) {
        const Row *row = &f->rows[r];
        int have = 0;
        for (int i = 0; i < target.count && !have; i++) {
            const int name = key_name(s, target.el[i].key, target.el[i].value);
            have = name >= 0 && u32(s + name) == row->tag;
        }
        if (have) { present++; continue; }
        const int keyAt = len;
        if (!append(add, &len, cap, s + t.key, keyLen)) goto full;
        put32(add + keyAt + (keyName - t.key), row->tag);
        put32(add + keyAt + (keyName - t.key) + 4, displayCopy ? row->tag : 0);
        put32(add + keyAt + (keyName - t.key) + 8, 0);
        if (!strcmp(f->kind, "symbols")) {
            wchar_t wide[64];
            const int chars = MultiByteToWideChar(CP_UTF8, 0, row->symbol, -1, wide, 64);
            if (chars <= 0) { say("skip %llx symbol not converted", f->address); goto done; }
            const uint8_t op = EX_UnicodeStringConst;
            if (!append(add, &len, cap, &op, 1) || !append(add, &len, cap, wide, chars * 2)) goto full;
        } else {
            const int valueAt = len;
            if (!append(add, &len, cap, s + t.value, valueLen)) goto full;
            if (!strcmp(f->kind, "bills")) {
                const int name = valueAt + (v.names[0] - t.value);
                put32(add + name, row->currency);
                put32(add + name + 4, displayCopy ? row->currency : 0);
                put32(add + name + 8, 0);
                put32(add + valueAt + (v.ints[0] - t.value), (uint32_t)row->units);
            } else {
                for (int k = 0; k < 3; k++) {
                    if (!row->obj[k]) { say("skip %llx a material is missing", f->address); goto done; }
                    put64(add + valueAt + (v.objs[k] - t.value), row->obj[k]);
                }
            }
        }
        added++;
    }
    if (added == 0) { say("ok %llx 0 %d %d (all %d rows there)", f->address, n, n, present); goto done; }
    const int P = target.endAt, D = len;
    if ((int64_t)n + D > 0x7fffffff) { say("skip %llx too big", f->address); goto done; }
    if (dry) { say("dry %llx %d %d %d (%d rows there, %d jump targets)", f->address, added, n, n + D, present, w->nfix); goto done; }
    for (int i = 0; i < w->nfix; i++) {
        if (w->fix[i] > target.start && w->fix[i] < P) { say("skip %llx jump target field inside the literal", f->address); goto done; }
    }
    uint8_t *buf = realloc_fn(script->data, (size_t)n + D, 0);
    if (!buf) { say("skip %llx the game's allocator gave no memory", f->address); goto done; }
    memmove(buf + P + D, buf + P, (size_t)(n - P));
    memcpy(buf + P, add, (size_t)D);
    put32(buf + target.numAt, u32(buf + target.numAt) + (uint32_t)added);
    for (int i = 0; i < w->nfix; i++) {
        const int field = w->fix[i] >= P ? w->fix[i] + D : w->fix[i];
        const uint32_t to = u32(buf + field);
        if (to >= (uint32_t)P) put32(buf + field, to + (uint32_t)D);
    }
    script->data = buf;
    script->num = n + D;
    script->max = n + D;
    say("ok %llx %d %d %d (%d rows there, %d jump targets moved)", f->address, added, n, n + D, present, w->nfix);
    goto done;
full:
    say("skip %llx row buffer full", f->address);
done:
    free(add);
    if (found) free(target.el);
    free(el);
    free(w);
}

static uint64_t u64(const uint8_t *p) { uint64_t v; memcpy(&v, p, 8); return v; }

static void layout_one(Func *f, int dry, GetScriptFn get_script)
{
    ByteArray *script = get_script((void *)(uintptr_t)f->address);
    if (!script || !script->data || script->num <= 0 || script->num > script->max) {
        say("skip %llx no bytecode", f->address);
        return;
    }
    uint8_t *s = script->data;
    const int n = script->num;
    Walk *w = calloc(1, sizeof(Walk));
    uint8_t *hidden = calloc((size_t)n, 1);
    int *starts = calloc((size_t)n + 1, sizeof(int)), *ends = calloc((size_t)n + 1, sizeof(int));
    if (!w || !hidden || !starts || !ends) { say("skip %llx out of memory", f->address); goto done; }
    w->s = s;
    w->n = n;
    w->hidden = hidden;
    int at = 0, count = 0, ended = 0;
    while (at >= 0 && at < n && !ended) {
        starts[count] = at;
        if (s[at] == EX_EndOfScript) ended = 1;
        at = expr(w, at);
        ends[count++] = at;
    }
    if (w->err || !ended || at != n) {
        say("skip %llx bytecode not read (error %d, op 0x%02X at %d, stopped at %d of %d)", f->address, w->err, w->badop,
            w->badat, at, n);
        goto done;
    }
    /* the statements to skip: at their offsets, already a jump over themselves, or a call of Array_Get */
    int index[16], patched = 0;
    for (int k = 0; k < f->nat; k++) {
        index[k] = -1;
        for (int i = 0; i < count; i++) if (starts[i] == f->at[k]) { index[k] = i; break; }
        if (index[k] < 0) { say("skip %llx no statement at %d", f->address, f->at[k]); goto done; }
        const int a = starts[index[k]], e = ends[index[k]];
        /* patched already: a jump over EX_Nothing padding (read as separate statements, so past this one's end) */
        if (s[a] == EX_Jump && a + 5 <= n) {
            const uint32_t to = u32(s + a + 1);
            int pad = to > (uint32_t)a + 5 && to <= (uint32_t)n;
            for (uint32_t i = (uint32_t)a + 5; pad && i < to; i++) pad = s[i] == EX_Nothing;
            if (pad) { patched++; continue; }
        }
        int calls = 0;
        for (int i = a; i + 9 <= e; i++)
            if ((s[i] == EX_FinalFunction || s[i] == EX_CallMath || s[i] == EX_LocalFinalFunction) && hidden[i + 1] &&
                u64(s + i + 1) == f->call) calls++;
        if (s[a] != EX_Context || calls != 1) {
            say("skip %llx the statement at %d is not the expected Array_Get (op 0x%02X, %d calls)", f->address, a, s[a], calls);
            goto done;
        }
    }
    if (patched == f->nat) { say("ok %llx 0 %d %d (layout already there)", f->address, n, n); goto done; }
    if (patched) { say("skip %llx %d of the %d statements already a jump", f->address, patched, f->nat); goto done; }
    uint64_t h = 0xcbf29ce484222325ULL;
    for (int i = 0; i < n; i++) if (!hidden[i]) h = (h ^ s[i]) * 0x100000001b3ULL;
    if (h != f->hash) {
        say("skip %llx the bytecode is not the tested one (hash %016llx, expected %016llx)", f->address, h, f->hash);
        goto done;
    }
    if (dry) { say("dry %llx %d %d %d (layout, hash %016llx)", f->address, f->nat, n, n, h); goto done; }
    for (int k = 0; k < f->nat; k++) {
        const int a = starts[index[k]], e = ends[index[k]];
        s[a] = EX_Jump;
        put32(s + a + 1, (uint32_t)e);
        memset(s + a + 5, EX_Nothing, (size_t)(e - a - 5));
    }
    say("ok %llx %d %d %d (layout, hash %016llx)", f->address, f->nat, n, n, h);
done:
    free(ends);
    free(starts);
    free(hidden);
    free(w);
}

static void path_of(const wchar_t *file, wchar_t *out)
{
    _snwprintf_s(out, MAX_PATH, _TRUNCATE, L"%s\\%s", g_dir, file);
}

EXPORT int merge_tables(void *lua)
{
    (void)lua;
    wchar_t in_path[MAX_PATH], out_path[MAX_PATH];
    path_of(L"merge_in.txt", in_path);
    path_of(L"merge_out.txt", out_path);
    if (_wfopen_s(&g_out, out_path, L"w")) g_out = NULL;
    HMODULE ue4ss = GetModuleHandleW(L"UE4SS.dll");
    GetScriptFn get_script = ue4ss ? (GetScriptFn)GetProcAddress(ue4ss,
        "?GetScript@UStruct@Unreal@RC@@QEAAAEAV?$TArray@EV?$TSizedDefaultAllocator@$0CA@@Unreal@RC@@@23@XZ") : NULL;
    ReallocFn realloc_fn = ue4ss ? (ReallocFn)GetProcAddress(ue4ss, "?Realloc@FMemory@Unreal@RC@@SAPEAXPEAX_KI@Z") : NULL;
    if (!get_script || !realloc_fn) {
        say("error UE4SS.dll exports not found");
        if (g_out) fclose(g_out);
        g_out = NULL;
        return 0;
    }
    FILE *in = NULL;
    if (_wfopen_s(&in, in_path, L"r") || !in) {
        say("error no merge_in.txt");
        if (g_out) fclose(g_out);
        g_out = NULL;
        return 0;
    }
    Func funcs[8];
    int nfuncs = 0, dry = 1;
    memset(funcs, 0, sizeof(funcs));
    char line[512];
    while (fgets(line, sizeof(line), in)) {
        line[strcspn(line, "\r\n")] = 0;
        Func *f = nfuncs ? &funcs[nfuncs - 1] : NULL;
        if (!strncmp(line, "dry ", 4)) {
            dry = atoi(line + 4) != 0;
        } else if (!strncmp(line, "func ", 5)) {
            if (nfuncs >= 8) continue;
            f = &funcs[nfuncs];
            unsigned long long address = 0;
            unsigned int anchor = 0;
            if (sscanf_s(line + 5, "%llx %15s %u", &address, f->kind, (unsigned)sizeof(f->kind), &anchor) != 3) continue;
            f->address = address;
            f->anchor = anchor;
            f->rows = calloc(512, sizeof(Row));
            if (f->rows) nfuncs++;
        } else if (f && !strncmp(line, "call ", 5)) {
            unsigned long long a = 0;
            if (sscanf_s(line + 5, "%llx", &a) == 1) f->call = a;
        } else if (f && !strncmp(line, "hash ", 5)) {
            unsigned long long h = 0;
            if (sscanf_s(line + 5, "%llx", &h) == 1) f->hash = h;
        } else if (f && !strncmp(line, "at ", 3) && f->nat < 16) {
            f->at[f->nat++] = atoi(line + 3);
        } else if (f && f->nrows < 512 && (!strncmp(line, "row ", 4) || !strncmp(line, "mat ", 4) || !strncmp(line, "sym ", 4))) {
            Row *r = &f->rows[f->nrows];
            memset(r, 0, sizeof(*r));
            unsigned int tag = 0, currency = 0;
            int units = 0, ok = 0;
            if (line[0] == 'r') {
                ok = sscanf_s(line + 4, "%u %u %d", &tag, &currency, &units) == 3;
                r->currency = currency;
                r->units = units;
            } else if (line[0] == 'm') {
                unsigned long long a = 0, b = 0, c = 0;
                ok = sscanf_s(line + 4, "%u %llx %llx %llx", &tag, &a, &b, &c) == 4;
                r->obj[0] = a; r->obj[1] = b; r->obj[2] = c;
            } else {
                int used = 0;
                ok = sscanf_s(line + 4, "%u %n", &tag, &used) == 1 && used > 0;
                if (ok) strncpy_s(r->symbol, sizeof(r->symbol), line + 4 + used, _TRUNCATE);
            }
            r->tag = tag;
            if (ok) f->nrows++;
        }
    }
    fclose(in);
    for (int i = 0; i < nfuncs; i++) {
        if (!strcmp(funcs[i].kind, "layout")) layout_one(&funcs[i], dry, get_script);
        else merge_one(&funcs[i], dry, get_script, realloc_fn);
        free(funcs[i].rows);
    }
    if (g_out) fclose(g_out);
    g_out = NULL;
    return 0;
}

BOOL WINAPI DllMain(HINSTANCE self, DWORD reason, LPVOID reserved)
{
    (void)reserved;
    if (reason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(self);
        GetModuleFileNameW(self, g_dir, MAX_PATH);
        wchar_t *slash = wcsrchr(g_dir, L'\\');
        if (slash) *slash = 0;
    }
    return TRUE;
}
