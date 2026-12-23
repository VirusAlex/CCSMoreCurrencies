-- Currencies of Currency Framework (another mod, github.com/ekibanu4/CCL_CURRENCY_Studio), hosted by this core
-- when both run (its docs/interop-newcurrency.md). Both mods are separate UE4SS Lua states; they meet through named
-- rooted objects in the /Script/Engine package and through Currency Framework's data files:
--   at script load each mod creates its marker (here NewCurrencyInterop1, there CurrencyFrameworkInterop1);
--   at install this core reads that mod's packs (literal data) and takes their notes into what exists once in the
--   game and is ours to do fast: the bill table and currency symbols (TableMerge, no per-call Lua), the heap pool,
--   the dryer, the XXL counter; then it creates NewCurrencyInterop1_Ready and a marker per hosted system;
--   that mod waits for Ready (or _Failed, or 20 s) and leaves the hosted systems alone. Materials stay with it.
-- A Currency Framework without the handshake (every released build) runs on its own: this core draws its notes in the
-- heaps and the dryer with the materials it gives them (main.lua, NIAG), guards the currency of our orders, and puts
-- its currencies on the XXL counter's cycle after ours (F.external) at the index that mod keeps them at itself.
local F = {
    interop = false, -- Currency Framework with the handshake runs
    legacy = false,  -- Currency Framework without it is installed and enabled
    alone = false,   -- the same, with its packs read: its counter hooks keep steps of their own, ours set every place
    currencies = {}, -- its own currencies hosted here (foreign currency objects, after ours in the XXL cycle)
    external = {},   -- without the handshake: its own currencies in its order (its XXL index 4 + position - 1)
    xxl = {},        -- of those, the ones on our XXL cycle: all but one with the tag of ours (that one is ours)
    notes = {},      -- every note of it to host: {tag, n, cur (its currency or nil), currencyTag, native, rare}
    byTag = {},      -- tag -> note
    byVis = {},      -- index in the game's bill table -> note (set by TABLE.place)
    left = {},       -- its currencies left out (same code as one of ours), by code
    native = {},     -- without the handshake: notes its edits of a game currency have, [code] = {values}
}
local PREFIX = 'Object.Property.Denomination.'
local ENGINE = '/Script/Engine.'
local log = print

local function exists(name)
    local o = StaticFindObject(ENGINE .. name)
    return o ~= nil and o:IsValid()
end
local function create(name)
    if exists(name) then return true end
    local ok, err = pcall(function()
        local cls = StaticFindObject('/Script/Engine.ObjectLibrary')
        StaticConstructObject(cls, cls:GetOuter(), FName(name), 0, 0x40000000)
    end)
    if not ok then log('WARNING INTEROP marker ' .. name .. ' not created: ' .. tostring(err)) end
    return ok
end
local function fileExists(path)
    local f = io.open(path, 'r')
    if f then f:close() end
    return f ~= nil
end
-- a Lua data file of that mod: literal tables only (an empty environment, no globals reachable)
local function data(path)
    local chunk, err = loadfile(path, 't', {})
    if not chunk then return nil, err end
    local ok, value = pcall(chunk)
    if not ok then return nil, value end
    return value
end

-- At script load (top level of main.lua): before any mod installs, so that mod sees it when it installs.
function F.publish(logger)
    log = logger or log
    create('NewCurrencyInterop1')
end
-- After a successful install: one marker per hosted system, then Ready. After a failed one: Failed.
function F.report(hosted, failed)
    if failed then create('NewCurrencyInterop1_Failed'); return end
    for _, name in ipairs(hosted) do create('NewCurrencyInterop1_' .. name) end
    create('NewCurrencyInterop1_Ready')
end

local function enabled(mods, name)
    if fileExists(mods .. '/' .. name .. '/enabled.txt') then return true end
    local f = io.open(mods .. '/mods.txt', 'r')
    if not f then return false end
    local on = false
    for line in f:lines() do
        local n, v = line:match('^%s*([%w_%-]+)%s*:%s*(%d)')
        if n == name then on = v == '1' end
    end
    f:close()
    return on
end

-- A currency of that mod as this core shows it on the XXL counter (signs, menu): its code, tag and picture, and its
-- denominations as the counter cycles them (highest first, then 0 = all; one entry per value: a collectible version
-- of a value is not another denomination, Currency Framework 1.15)
local function currencyOf(id, dir, p, registered)
    local c = {foreign = true, id = id, code = p.code, tag = p.tag, key = {TagName = FName(p.tag)},
        name = p.name, symbol = p.symbol or p.code, cfg = {symbol = p.symbol or p.code},
        texdir = dir .. '/', signFile = p.icon or 'CurrencyIcon.png', fastTextures = false,
        tagRoot = 'CurrencyFramework.' .. p.code, notes = {}, xxl = {}, denoms = {}}
    -- its label: the code, with the series of its tag when it has one (UAH_1992: 'UAH 1992', next to our UAH)
    local tail = p.tag:sub(#PREFIX + 1)
    c.label = tail == p.code and p.code
        or (tail:sub(1, #p.code + 1) == p.code .. '_' and (p.code .. ' ' .. tail:sub(#p.code + 2)) or tail)
    local seen, values = {}, {}
    for _, d in ipairs(p.denominations) do
        if type(d) == 'table' and math.type(d.value) == 'integer' and not seen[d.value] then
            seen[d.value] = true; values[#values + 1] = d.value
        end
    end
    table.sort(values, function(a, b) return a > b end)
    for _, v in ipairs(values) do c.xxl[#c.xxl + 1] = v end
    c.xxl[#c.xxl + 1] = 0
    -- the XXL choice is saved as a tag; Currency Framework builds of the handshake declare them (others do not)
    c.xxlTags = registered(c.tagRoot .. '.XXL.Slot0.All')
    return c
end

-- Currency Framework 2.0 and later: a Core and Project Packs, each in Projects/<project ID>, its project.lua naming its
-- currency folders (in Projects/<ID>/CurrencyPacks). That mod loads them in this order (CFProjects.lua select):
-- project-config.lua priority first, then by project name, then by ID. Discover folders once. CF writes
-- project-status.tsv after registration, so the file at mod load can belong to a different set of projects.
local function projectStatus(root)
    local status = {}
    local f = io.open(root .. '/project-status.tsv', 'r')
    if f then
        for line in f:lines() do
            local id, s = line:match('^([^\t]+)\t([^\t\r]+)')
            if id then status[id] = s end
        end
        f:close()
    end
    return status
end

local function projectPacks(root)
    local okT, tree = pcall(IterateGameDirectories)
    if not okT or type(tree) ~= 'table' then return nil, 'the game folders cannot be listed' end
    local function walk(node)
        for _, name in ipairs({'Binaries', 'Win64', 'ue4ss', 'Mods', 'CurrencyFramework', 'Projects'}) do
            local found
            for key, value in pairs(node) do
                if type(key) == 'string' and key:lower() == name:lower() and type(value) == 'table' then found = value; break end
            end
            if not found then return nil end
            node = found
        end
        return node
    end
    local dir = walk(tree)
    if not dir then
        for _, n in pairs(tree) do if type(n) == 'table' then dir = walk(n); if dir then break end end end
    end
    if not dir then return nil, 'no Projects folder' end
    local config = data(root .. '/project-config.lua')
    local priority = {}
    if type(config) == 'table' and type(config.priority) == 'table' then
        for i, id in ipairs(config.priority) do priority[id] = i end
    end
    local projects = {}
    for id, node in pairs(dir) do
        if type(id) == 'string' and #id <= 64 and id:match('^[a-z0-9][a-z0-9_%-]*$') and type(node) == 'table' then
            local path = root .. '/Projects/' .. id
            local p = data(path .. '/project.lua')
            if type(p) == 'table' and p.id == id and type(p.currencies) == 'table' then
                projects[#projects + 1] = {id = id, path = path, p = p, name = (type(p.name) == 'string' and p.name or id):lower()}
            end
        end
    end
    table.sort(projects, function(a, b)
        local pa, pb = priority[a.id] or math.huge, priority[b.id] or math.huge
        if pa ~= pb then return pa < pb end
        if a.name ~= b.name then return a.name < b.name end
        return a.id < b.id
    end)
    local list = {}
    for _, pr in ipairs(projects) do
        for _, cur in ipairs(pr.p.currencies) do
            if type(cur) == 'string' then list[#list + 1] = {project = pr.id, id = cur, dir = pr.path .. '/CurrencyPacks/' .. cur} end
        end
    end
    return list
end

local function readPacks(list, ours, registered)
    for _, e in ipairs(list) do
        local id, dir = e.id, e.dir
        local p, perr = type(id) == 'string' and id:match('^[%w_%-]+$') and data(dir .. '/currency.lua')
        if type(p) ~= 'table' or type(p.code) ~= 'string' or type(p.tag) ~= 'string' or type(p.denominations) ~= 'table' then
            log('WARNING INTEROP Currency Framework pack ' .. tostring(id) .. ' not read: ' .. tostring(perr or 'no code, tag or notes'))
        elseif F.legacy then
            -- an edit of a game currency (more notes of USD: Grom's Currency Studio Currencies adds USD 1, 2 and
            -- EUR 500): that mod's XXL counter cycles them with the game's notes (CFMachines), so the menu does too
            if p.native then
                local list = F.native[p.code] or {}
                for _, d in ipairs(p.denominations) do
                    if type(d) == 'table' and math.type(d.value) == 'integer' then list[#list + 1] = d.value end
                end
                F.native[p.code] = list
            end
            -- running alone it keeps every one of its own currencies (same code as ours or not) in its cycle
            if not p.native then
                local c = currencyOf(id, dir, p, registered)
                c.sameCode = ours[p.code] ~= nil
                c.sameTag = ours[p.code] == p.tag -- one tag, one currency in the game: ours stays (main.lua)
                F.external[#F.external + 1] = c
                c.cfIndex = #F.external
                if not c.sameTag then F.xxl[#F.xxl + 1] = c end
            end
        elseif not p.native and ours[p.code] then
            F.left[p.code] = true
            log('INTEROP Currency Framework currency ' .. p.code .. ' (' .. id .. ') is left out: ' .. p.code
                .. ' comes from this core (one currency code, one owner; that mod leaves it out as well)')
        else
            local c = not p.native and currencyOf(id, dir, p, registered) or nil
            -- one note per tag: a value's regular and collectible versions share the tag and its row (1.15)
            local byTag = {}
            for _, d in ipairs(p.denominations) do
                if type(d) == 'table' and type(d.tag) == 'string' and math.type(d.value) == 'integer' then
                    local note = byTag[d.tag]
                    if not note then
                        note = {tag = d.tag, n = d.value, cur = c, currencyTag = p.tag, native = p.native == true,
                            rare = d.collectible == true}
                        byTag[d.tag] = note
                        F.notes[#F.notes + 1] = note
                        F.byTag[d.tag] = note
                        if c then c.notes[#c.notes + 1] = note; c.denoms[#c.denoms + 1] = note end
                    elseif not d.collectible then
                        note.rare = false -- a regular version exists: the heaps draw that look
                    end
                end
            end
            if c then F.currencies[#F.currencies + 1] = c end
        end
    end
    if F.legacy then
        F.alone = true
        local codes, same = {}, {}
        for _, c in ipairs(F.external) do
            if c.sameTag then same[#same + 1] = c.label
            else codes[#codes + 1] = c.label .. (c.sameCode and ' (same code as ours, a tag of its own)' or '') end
        end
        log('INTEROP Currency Framework runs without the handshake: its own table rows, heaps and Tier 3 handling; this '
            .. 'core draws its notes in heaps and the dryer' .. (#codes > 0 and (', and puts ' .. table.concat(codes, ', ')
            .. ' on the XXL counter after ours') or '') .. '; orders of ours are guarded'
            .. (#same > 0 and ('; its ' .. table.concat(same, ', ') .. ' has the tag of ours: ours stays') or ''))
        return
    end
    local codes = {}
    for _, c in ipairs(F.currencies) do codes[#codes + 1] = c.code .. ' (' .. #c.notes .. ')' end
    local natives = 0
    for _, n in ipairs(F.notes) do if n.native then natives = natives + 1 end end
    log('INTEROP Currency Framework runs with the handshake: '
        .. (#codes > 0 and ('its currencies ' .. table.concat(codes, ', ')) or 'none of its own currencies')
        .. (natives > 0 and (', ' .. natives .. ' notes of the game\'s currencies') or '') .. ' hosted here')
end

-- Reads Currency Framework's packs. mods: the ue4ss Mods folder; ours: [code] = currency tag for the active packs of
-- this core; registered(tag): is that tag registered.
function F.load(mods, ours, registered)
    local root = mods .. '/CurrencyFramework'
    if not fileExists(root .. '/Scripts/main.lua') then return end
    F.interop = exists('CurrencyFrameworkInterop1')
    if not F.interop then
        F.legacy = enabled(mods, 'CurrencyFramework')
        if not F.legacy then return end
    end
    -- its packs: CurrencyPacks/packs.lua before 2.0, Project Packs since
    local list = {}
    local ids, err = data(root .. '/CurrencyPacks/packs.lua')
    if type(ids) == 'table' then
        for _, id in ipairs(ids) do list[#list + 1] = {id = id, dir = root .. '/CurrencyPacks/' .. tostring(id)} end
    else
        local projects, perr = projectPacks(root)
        if not projects then
            log('WARNING INTEROP Currency Framework packs not read: ' .. tostring(err) .. '; Project Packs: ' .. tostring(perr))
            return
        end
        local function selected()
            local status, chosen = projectStatus(root), {}
            for _, e in ipairs(projects) do
                if status[e.project] == 'Loaded' then chosen[#chosen + 1] = e end
            end
            return chosen
        end
        if F.legacy then
            -- The released CF runs after us. Consume the current result once, after its pile setup or on
            -- entering the playable world (also covers zero accepted projects and builds without pile FX).
            F.finishProjects = function()
                readPacks(selected(), ours, registered)
                F.finishProjects = nil
            end
            return
        end
        list = selected()
    end
    readPacks(list, ours, registered)
end

-- The material Currency Framework gives a note of its own (its hooks on FL_Visual answer for its tags): for the heap
-- pool and the dryer. Nil until that mod has installed (the game's 'Invalid' material is not taken).
local materials = {bill = {}, pack = {}}
function F.material(kind, note, world)
    local cached = materials[kind][note.tag]
    if cached and cached:IsValid() then return cached end
    -- the world of the object asking (never one kept from the start: it is gone once a save is loaded)
    if not (world and world:IsValid()) then return nil end
    local ok, m = pcall(function()
        local fv = StaticFindObject('/Game/Core/Objects/System/FL_Visual.Default__FL_Visual_C')
        local tag = {TagName = FName(note.tag)}
        -- (rare = the collectible version: a note that has only that one answers only for it, Currency Framework 1.15)
        if kind == 'pack' then return fv['Get Desired Pack Material'](fv, note.rare == true, false, tag, world) end
        return fv['Get Desired Bill Material'](fv, note.rare == true, false, false, tag, world)
    end)
    if not ok or m == nil then return nil end
    local okV, good = pcall(function() return m:IsValid() and not m:GetFName():ToString():find('Invalid', 1, true) end)
    if not (okV and good) then return nil end
    materials[kind][note.tag] = m
    return m
end

F.PREFIX = PREFIX
return F
