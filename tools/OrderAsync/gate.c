#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "ue4ss_lua.inc"

typedef void *(__fastcall *Generate)(void *, void *, const void *);

static Generate generate;
static DWORD owner_thread;
static int inside_generation;
static void *expected_quest;
static int held;
static int building;

static void *__fastcall on_timed_generate(void *self, void *outer, const void *name)
{
    if (GetCurrentThreadId() != owner_thread || inside_generation)
        return generate(self, outer, name);
    if (held || building) return NULL;
    inside_generation = 1;
    expected_quest = NULL;
    void *quest = generate(self, outer, name);
    inside_generation = 0;
    if (expected_quest) {
        held = quest == expected_quest;
        if (!held) expected_quest = NULL;
        return NULL;
    }
    expected_quest = NULL;
    return quest;
}

static int install(void)
{
    if (owner_thread) return 1;
    HMODULE exe = GetModuleHandleW(NULL);
    HMODULE dll = GetModuleHandleW(L"UE4SS.dll");
    if (!exe || !dll) return 0;
    unsigned char *base = (unsigned char *)exe;
    const IMAGE_DOS_HEADER *dos = (const IMAGE_DOS_HEADER *)base;
    if (dos->e_magic != IMAGE_DOS_SIGNATURE || dos->e_lfanew < 0 || dos->e_lfanew > 4096)
        return 0;
    const IMAGE_NT_HEADERS64 *nt = (const IMAGE_NT_HEADERS64 *)(base + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE || nt->OptionalHeader.Magic != IMAGE_NT_OPTIONAL_HDR64_MAGIC ||
        nt->FileHeader.TimeDateStamp != 0x0275532f || nt->OptionalHeader.SizeOfImage != 0x089e5000 ||
        nt->OptionalHeader.CheckSum != 0x084a56c4)
        return 0;

    /* the Lua C API of whichever UE4SS build runs (ue4ss_lua.inc); the game build is checked above */
    if (!ue4ss_lua_bind())
        return 0;
    unsigned char *site = base + 0x42c6984;
    const unsigned char suffix[] = {0x48,0x8b,0xf0,0x48,0x85,0xc0,0x74,0x33};
    const unsigned char prefix[] = {0x48,0x8b,0xcb};
    int32_t original;
    if (site[0] != 0xe8 || memcmp(site - sizeof(prefix), prefix, sizeof(prefix)) ||
        memcmp(site + 5, suffix, sizeof(suffix)))
        return 0;
    memcpy(&original, site + 1, sizeof(original));
    if (site + 5 + original != base + 0x42a9760)
        return 0;
    HMODULE self = NULL;
    if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_PIN,
                            (LPCWSTR)on_timed_generate, &self))
        return 0;
    SYSTEM_INFO system;
    GetSystemInfo(&system);
    const uintptr_t granularity = system.dwAllocationGranularity;
    uintptr_t at = ((uintptr_t)site + granularity - 1) & ~(granularity - 1);
    unsigned char *thunk = NULL;
    for (uintptr_t offset = 0; offset < 0x70000000; offset += granularity) {
        thunk = VirtualAlloc((void *)(at + offset), 4096, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
        if (thunk) break;
    }
    if (!thunk) return 0;
    unsigned char code[] = {0x48, 0xb8, 0,0,0,0,0,0,0,0, 0xff, 0xe0};
    const uintptr_t target = (uintptr_t)on_timed_generate;
    memcpy(code + 2, &target, sizeof(target));
    memcpy(thunk, code, sizeof(code));
    DWORD protection;
    if (!VirtualProtect(thunk, 4096, PAGE_EXECUTE_READ, &protection))
        return 0;
    FlushInstructionCache(GetCurrentProcess(), thunk, sizeof(code));
    generate = (Generate)(site + 5 + original);
    owner_thread = GetCurrentThreadId();
    const int32_t relative = (int32_t)((uintptr_t)thunk - (uintptr_t)(site + 5));
    if (!VirtualProtect(site, 5, PAGE_EXECUTE_READWRITE, &protection)) {
        owner_thread = 0;
        return 0;
    }
    memcpy(site + 1, &relative, sizeof(relative));
    FlushInstructionCache(GetCurrentProcess(), site, 5);
    DWORD ignored;
    VirtualProtect(site, 5, protection, &ignored);
    return 1;
}

__declspec(dllexport) int install_order_gate(lua_State *L)
{
    if (!install()) return 0;
    ue4ss_lua.pushboolean(L, 1);
    return 1;
}

__declspec(dllexport) int order_gate_inside(lua_State *L)
{
    if (!ue4ss_lua_bind()) return 0;
    ue4ss_lua.pushboolean(L, inside_generation && !expected_quest && GetCurrentThreadId() == owner_thread);
    return 1;
}

__declspec(dllexport) int order_gate_hold(lua_State *L)
{
    int accept;
    if (!ue4ss_lua_bind()) return 0;
    accept = inside_generation && !expected_quest && GetCurrentThreadId() == owner_thread;
    if (accept) expected_quest = (void *)(uintptr_t)ue4ss_lua.tointegerx(L, 1, NULL);
    ue4ss_lua.pushboolean(L, accept && expected_quest != NULL);
    return 1;
}

__declspec(dllexport) int order_gate_take(lua_State *L)
{
    int found;
    if (!ue4ss_lua_bind()) return 0;
    found = held && GetCurrentThreadId() == owner_thread &&
            expected_quest == (void *)(uintptr_t)ue4ss_lua.tointegerx(L, 1, NULL);
    if (found) {
        held = 0;
        building = 1;
        expected_quest = NULL;
    }
    ue4ss_lua.pushboolean(L, found);
    return 1;
}
__declspec(dllexport) int order_gate_release(lua_State *lua)
{
    (void)lua;
    if (GetCurrentThreadId() == owner_thread && !inside_generation) {
        held = 0;
        building = 0;
        expected_quest = NULL;
    }
    return 0;
}
