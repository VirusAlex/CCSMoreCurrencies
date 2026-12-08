-- Strong references keep reusable MIDs out of Unreal's pending-destruction queue.
-- A material assigned to a live mesh also has the mesh's own reference.
local Cache = {}
Cache.__index = Cache

local LIMIT = 20000
local IDLE_SECONDS = 60
local SCAN_BUDGET = 512
local RELEASE_BUDGET = 128

local function writeSlot(objects, index, value)
    objects[index] = value
end

function Cache.new(mod, isValid)
    return setmetatable({
        name = mod .. 'PrivateMaterials', valid = isValid,
        byField = {}, byIndex = {}, free = {}, nextIndex = 1, cursor = 1,
        now = os.time(), held = 0, peak = 0, hits = 0, created = 0,
        replaced = 0, expired = 0, unchangedBinds = 0, pinFailures = 0,
    }, Cache)
end

function Cache:holder()
    if self.valid(self.library) then return self.library end
    local lib = StaticFindObject('/Script/Engine.' .. self.name)
    if not self.valid(lib) then
        local cls = StaticFindObject('/Script/Engine.ObjectLibrary')
        lib = StaticConstructObject(cls, cls:GetOuter(), FName(self.name), 0, 0x40000000)
    end
    lib.bUseWeakReferences = false
    self.library = lib
    return lib
end

function Cache:lookup(address, field, denomination, variant)
    local bucket = self.byField[field]
    local entry = bucket and bucket[address]
    if entry and entry.denomination == denomination and entry.variant == variant and self.valid(entry.mid) then
        entry.lastUsed = self.now
        self.hits = self.hits + 1
        return entry.mid
    end
end

local function pin(cache, index, mid)
    cache:holder().Objects[index] = mid
end

function Cache:remember(address, field, denomination, variant, mid)
    self.created = self.created + 1
    local bucket = self.byField[field]
    local previous = bucket and bucket[address]
    local freeCount = #self.free
    local index = previous and previous.index or self.free[freeCount] or self.nextIndex
    if index > LIMIT then return end
    local ok = pcall(pin, self, index, mid)
    if not ok then
        self.pinFailures = self.pinFailures + 1
        return
    end
    if not bucket then
        bucket = {}
        self.byField[field] = bucket
    end
    if previous then
        self.replaced = self.replaced + 1
    else
        if freeCount > 0 then self.free[freeCount] = nil else self.nextIndex = index + 1 end
        self.held = self.held + 1
        self.peak = math.max(self.peak, self.held)
    end
    local entry = previous or {index = index, address = address, bucket = bucket}
    entry.denomination, entry.variant, entry.mid, entry.lastUsed = denomination, variant, mid, self.now
    bucket[address], self.byIndex[index] = entry, entry
end

function Cache:sweep()
    self.now = os.time()
    local size = self.nextIndex - 1
    if self.held == 0 or not self.valid(self.library) then return end
    local objects = self.library.Objects
    local cursor = self.cursor
    local released = 0
    for _ = 1, math.min(size, SCAN_BUDGET) do
        local entry = self.byIndex[cursor]
        if entry and self.now - entry.lastUsed >= IDLE_SECONDS then
            -- Keep the array index stable. A self-reference is a fallback for UE4SS builds
            -- whose UObject array setter does not accept nil.
            local ok = pcall(writeSlot, objects, cursor, nil)
            if not ok or self.valid(objects[cursor]) then
                ok = pcall(writeSlot, objects, cursor, self.library)
            end
            if ok then
                entry.bucket[entry.address] = nil
                self.byIndex[cursor] = nil
                self.free[#self.free + 1] = cursor
                self.held = self.held - 1
                self.expired = self.expired + 1
                released = released + 1
            end
        end
        cursor = cursor % size + 1
        if released >= RELEASE_BUDGET then break end
    end
    self.cursor = cursor
end

function Cache:summary()
    return ('MATERIAL CACHE held=%d peak=%d hits=%d created=%d replaced=%d expired=%d unchanged_binds=%d pin_failures=%d')
        :format(self.held, self.peak, self.hits, self.created, self.replaced, self.expired, self.unchangedBinds, self.pinFailures)
end

return Cache

