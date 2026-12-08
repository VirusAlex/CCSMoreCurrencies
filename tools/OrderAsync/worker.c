#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <process.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

#include "ue4ss_lua.inc"

enum { Denoms = 16, MaxNotes = 1000000, MaxOutput = 8000000 };

typedef struct {
    uint32_t count, volume, pack_capacity, mix, seed;
    uint32_t counts[Denoms];
    uint32_t total;
    double scale, fill_min, fill_max, packs_min, packs_max, pack_chance;
} Order;

typedef struct {
    uint32_t *words;
    size_t length, capacity;
} Layout;

static SRWLOCK mutex = SRWLOCK_INIT;
static LONG running;
static Layout ready;

static uint32_t minimum(uint32_t a, uint32_t b) { return a < b ? a : b; }

static double random_weight(Order *order)
{
    order->seed = 1664525u * order->seed + 1013904223u;
    return (double)order->seed / 4294967296.0;
}

static uint32_t fill(Order *order, uint32_t capacity, int mix, uint32_t *out)
{
    uint32_t ids[Denoms], length = 0;
    memset(out, 0, order->count * sizeof(*out));
    for (uint32_t i = 0; i < order->count; ++i)
        if (order->counts[i]) ids[length++] = i;
    if (!length || !capacity) return 0;
    if (!mix) {
        uint32_t idx = ids[0];
        out[idx] = minimum(capacity, order->counts[idx]);
        order->counts[idx] -= out[idx];
        order->total -= out[idx];
        return out[idx];
    }
    for (uint32_t i = length; i > 1; --i) {
        uint32_t j = (uint32_t)(random_weight(order) * i);
        uint32_t tmp = ids[j];
        ids[j] = ids[i - 1];
        ids[i - 1] = tmp;
    }
    double weights[Denoms], sum = 0;
    for (uint32_t i = 0; i < length; ++i) {
        weights[i] = 0.25 + 0.75 * random_weight(order);
        sum += weights[i];
    }
    uint32_t left = capacity, overflow = 0;
    for (uint32_t i = 0; i < length; ++i) {
        uint32_t index = ids[i];
        uint32_t quota = (uint32_t)floor(capacity * weights[i] / sum) + overflow;
        uint32_t n = minimum(quota, minimum(left, order->counts[index]));
        out[index] = n;
        order->counts[index] -= n;
        left -= n;
        overflow = quota - n;
    }
    for (uint32_t i = 0; i < length && left; ++i) {
        uint32_t index = ids[i];
        uint32_t n = minimum(left, order->counts[index]);
        out[index] += n;
        order->counts[index] -= n;
        left -= n;
    }
    uint32_t used = capacity - left;
    order->total -= used;
    return used;
}

static int append(Layout *out, const uint32_t *values, uint32_t count)
{
    const size_t needed = out->length + count;
    if (needed > MaxOutput / sizeof(uint32_t)) return 0;
    if (needed > out->capacity) {
        size_t cap = out->capacity ? out->capacity * 2 : 512;
        if (cap < needed) cap = needed;
        uint32_t *words = realloc(out->words, cap * sizeof(*words));
        if (!words) return 0;
        out->words = words;
        out->capacity = cap;
    }
    memcpy(out->words + out->length, values, count * sizeof(*values));
    out->length = needed;
    return 1;
}

static int plan(Order *order, Layout *out)
{
    uint32_t empty[Denoms + 1] = {0};
    if (!append(out, empty, 1)) return 0;
    while (order->total) {
        uint32_t counts[Denoms], packs = 0;
        const double fill_rate = order->fill_min + (order->fill_max - order->fill_min) * random_weight(order);
        const double packs_rate = order->packs_min + (order->packs_max - order->packs_min) * random_weight(order);
        uint32_t capacity = (uint32_t)(order->volume * fill_rate + 0.5);
        if (!capacity) capacity = 1;
        uint32_t packed = random_weight(order) < order->pack_chance ? (uint32_t)(capacity * packs_rate) : 0;
        const uint32_t loose = capacity - packed;
        const size_t row = out->length;
        if (!append(out, empty, order->count + 1)) return 0;
        while (order->total > 1) {
            const uint32_t half = order->pack_capacity / 2;
            const uint32_t wanted = half + (uint32_t)(random_weight(order) * (order->pack_capacity - half + 1));
            const uint32_t pack_size = packed >= ceil(wanted * order->scale) ?
                wanted : (uint32_t)(packed / order->scale);
            if (pack_size < 2) break;
            uint32_t n = fill(order, pack_size, order->mix != 0, counts);
            if (!n || !append(out, counts, order->count)) return 0;
            ++packs;
            packed -= (uint32_t)ceil(n * order->scale);
        }
        fill(order, loose + packed ? loose + packed : packs ? 0 : 1, 1, counts);
        out->words[row] = packs;
        memcpy(out->words + row + 1, counts, order->count * sizeof(*counts));
        ++out->words[0];
    }
    return 1;
}

static unsigned __stdcall work(void *arg)
{
    Order *order = arg;
    Layout out = {0};
    if (!plan(order, &out)) {
        free(out.words);
        out = (Layout){0};
    }
    free(order);
    AcquireSRWLockExclusive(&mutex);
    ready = out;
    InterlockedExchange(&running, 0);
    ReleaseSRWLockExclusive(&mutex);
    return 0;
}

static int read_order(Order *order, const char *raw, size_t size)
{
    uint32_t header[5];
    double settings[6];
    if (!raw || size < sizeof(header) + sizeof(settings)) return 0;
    memcpy(header, raw, sizeof(header));
    memcpy(settings, raw + sizeof(header), sizeof(settings));
    order->count = header[0];
    order->volume = header[1];
    order->pack_capacity = header[2];
    order->mix = header[3];
    order->seed = header[4];
    order->scale = settings[0];
    order->fill_min = settings[1];
    order->fill_max = settings[2];
    order->packs_min = settings[3];
    order->packs_max = settings[4];
    order->pack_chance = settings[5];
    if (!order->count || order->count > Denoms || order->volume < 1 || order->volume > MaxNotes ||
        order->pack_capacity < 2 || order->pack_capacity > 1024 ||
        !(order->scale >= 0.01 && order->scale <= 10.0) ||
        !(order->fill_min > 0.0 && order->fill_min <= order->fill_max && order->fill_max <= 1.0) ||
        !(order->packs_min >= 0.0 && order->packs_min <= order->packs_max && order->packs_max <= 1.0) ||
        !(order->pack_chance >= 0.0 && order->pack_chance <= 1.0) ||
        size != sizeof(header) + sizeof(settings) + order->count * sizeof(uint32_t))
        return 0;
    memcpy(order->counts, raw + sizeof(header) + sizeof(settings), order->count * sizeof(uint32_t));
    for (uint32_t i = 0; i < order->count; ++i) {
        if (order->counts[i] > MaxNotes - order->total) return 0;
        order->total += order->counts[i];
    }
    return order->total > 0;
}

__declspec(dllexport) int start_order_plan(lua_State *L)
{
    if (!ue4ss_lua_bind()) return 0;
    size_t size = 0;
    const char *raw = ue4ss_lua.tolstring(L, 1, &size);
    Order *order = calloc(1, sizeof(*order));
    HMODULE self;
    if (!order || !read_order(order, raw, size) ||
        !GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_PIN,
                            (LPCWSTR)start_order_plan, &self) ||
        InterlockedCompareExchange(&running, 1, 0)) {
        free(order);
        ue4ss_lua.pushboolean(L, 0);
        return 1;
    }
    AcquireSRWLockExclusive(&mutex);
    free(ready.words);
    ready = (Layout){0};
    ReleaseSRWLockExclusive(&mutex);
    const uintptr_t thread = _beginthreadex(NULL, 0, work, order, 0, NULL);
    if (thread) CloseHandle((HANDLE)thread);
    else {
        free(order);
        InterlockedExchange(&running, 0);
    }
    ue4ss_lua.pushboolean(L, thread != 0);
    return 1;
}

__declspec(dllexport) int take_order_plan(lua_State *L)
{
    if (!ue4ss_lua_bind() || !TryAcquireSRWLockExclusive(&mutex)) return 0;
    Layout out = ready;
    ready = (Layout){0};
    ReleaseSRWLockExclusive(&mutex);
    if (!out.words) return 0;
    ue4ss_lua.pushlstring(L, (const char *)out.words, out.length * sizeof(*out.words));
    free(out.words);
    return 1;
}