-- NewCurrencyCore: new currencies for Cash Cleaner Simulator (UE4SS Lua mod), any combination of them.
--
-- A currency pack is a folder Currencies/<CODE> next to Scripts (currency.lua, Textures, optional
-- story_data.lua) plus its paks in Content/Paks/~mods (gameplay tags, optional story assets). This mod
-- finds the packs, checks that their tags are registered and does everything that exists only once in
-- the game for all of them together:
--   FL_InteractiveObject.GetDenominations  -> denomination tag -> money value (currency + amount)
--   FL_InteractiveObject.GetCurrencies     -> currency tag -> symbol
--   FL_Visual.Get Desired Bill/Pack Material -> denomination -> materials (vanilla material + PNG textures)
--   heaps of bills (Niagara renderers from NewCurrencyCore_Niagara_P), the XXL counter currency button,
--   scanner badges, conversion rates, story chains and endless orders of the packs.
-- UE4SS runs RegisterHook callbacks of Blueprint functions right after the function, with writable
-- out-params (Param:set / TMap:Add) and an optional return-value override (nil keeps the original).
-- The currency signs are drawn into the game's fonts by NewCurrencyCore_P.pak.

local core = require('config')
local Vanilla = require('vanilla')
local Story = require('story')
local Orders = require('direct_orders')
local Compendium = require('compendium')
local H = require('UEHelpers')
local Foreign = require('foreign') -- Currency Framework's currencies, hosted here when both run (foreign.lua)

local VERSION = '1.3.11'
local MOD = 'NewCurrencyCore'

local function log(msg) print('[' .. MOD .. '] ' .. tostring(msg) .. '\n') end
Foreign.publish(log) -- at load, before any mod installs
local logged = {}
local function logOnce(key, msg) if not logged[key] then logged[key] = true; log(msg) end end

-- Periodic work. UE4SS keeps the delayed actions of all mods in one vector and walks it with
-- std::erase_if while it runs their callbacks (engine_tick_hook). A LoopInGameThreadWithDelay registered
-- from inside such a callback can reallocate that vector under the walk, and the game crashes in a
-- memcpy. So the mod has one loop, registered when the script is loaded (see the end of the file), and
-- the modules add their periodic work to this list.
local TICK = 500
local tasks = {}
local function every(ms, name, fn)
    local n = math.max(1, math.floor(ms / TICK + 0.5))
    tasks[#tasks + 1] = {every = n, left = n, name = name, fn = fn}
end

-- The game build the paks were made from (pak_build.lua, written by tools/game_build.py --stamp when the paks are
-- built from the game's own assets). Several paks hold changed copies of the game's Blueprints and tables
-- (BP_MoneyPack, BP_MoneyStack, BP_QuestGenerator, BP_MoneyCoinRoll, FL_Visual, FL_InteractiveObject, the heap effects):
-- after a Steam update they keep replacing the game's new versions until they are rebuilt from the new ones. Another
-- build is reported in the log and, with the Messenger mod, on screen.
local okBuild, GameBuild = pcall(require, 'game_build')
if not okBuild then
    log('WARNING game build check unavailable: ' .. tostring(GameBuild))
    GameBuild = nil
end
if GameBuild then
    local current, problem
    local okI, a, b = pcall(GameBuild.identify)
    if okI then current, problem = a, b else problem = tostring(a) end
    local okP, made = pcall(require, 'pak_build')
    local madeId = okP and type(made) == 'table' and made.id or nil
    if current and madeId and current.id == madeId then
        log('game build: the paks were made for this one')
    else
        log(('WARNING the game build is %s, the paks were made for %s%s: some of them hold the old build\'s versions ' ..
            'of game assets, rebuild them (NewCurrency: python -I tools/after_update.py)'):format(
            current and current.id or '?', madeId or '?', problem and (' (' .. problem .. ')') or ''))
        local shown, tries = false, 0
        every(5000, 'build-warning', function()
            if shown or tries > 120 then return end
            tries = tries + 1
            shown = GameBuild.show('NewCurrency: the game was updated after its paks were built. Rebuild them, ' ..
                'or parts of the mod and the game may break.')
            if shown then log('game build: the warning is on screen') end
        end)
    end
end

local function runTasks()
    for _, t in ipairs(tasks) do
        t.left = t.left - 1
        if t.left <= 0 then
            t.left = t.every
            local ok, err = pcall(t.fn)
            if not ok then logOnce('task-' .. t.name, 'ERROR ' .. t.name .. ': ' .. tostring(err)) end
        end
    end
end

local function unrealParameterType(v) return v:type() end
local function unwrap(v)
    if type(v) == 'userdata' or (type(v) == 'table' and type(v.type) == 'function') then
        local ok, kind = pcall(unrealParameterType, v)
        if ok and (kind == 'RemoteUnrealParam' or kind == 'LocalUnrealParam') then return v:get() end
    end
    return v
end
local function valid(v) v = unwrap(v); return v ~= nil and v:IsValid() end
-- FindFirstOf and FindAllOf walk every UObject of the game, and every bill is a few of them: their cost grows
-- with the money lying around (measured 2026-11-16: object scans of this mod were ~7% of the game thread's
-- samples). The game mode and the player state are found once and kept while valid; a lookup that found
-- nothing is retried at most once a second.
local cachedObjects, cacheMiss = {}, {}
local function findCached(className)
    -- The game mode of the gameplay world: the game's BP_TheMainGameMode, or the native GameplayGameMode it derives
    -- from, which maps of other mods use. AlternateStart's campaign runs on the native class: looked up by the
    -- Blueprint's name, the story chains of the packs, the order converter and the XXL restore never started there
    -- (1.2.1, 2026-11-30, a Nexus report: no quests of the new currencies at reputation 18).
    if className == 'BP_TheMainGameMode_C' then
        local mode = cachedObjects['class GameplayGameMode']
        if not (mode ~= nil and valid(mode)) then
            mode = StaticFindObject('/Script/CashCleanerSim.GameplayGameMode')
            cachedObjects['class GameplayGameMode'] = mode
        end
        local gi = H.GetGameInstance()
        local world = valid(gi) and gi:GetWorld() or nil
        local gm = valid(world) and H.GetGameplayStatics():GetGameMode(world) or nil
        if valid(gm) and valid(mode) and gm:IsA(mode) then return gm end
        return nil
    end
    local o = cachedObjects[className]
    if o ~= nil and valid(o) then return o end
    cachedObjects[className] = nil
    local t = os.clock()
    if cacheMiss[className] and t - cacheMiss[className] < 1 then return nil end
    o = FindFirstOf(className)
    if o ~= nil and valid(o) then cachedObjects[className], cacheMiss[className] = o, nil; return o end
    cacheMiss[className] = t
    return nil
end
local function count(v) v = unwrap(v); if not v then return 0 end; if type(v) == 'table' then return #v end; return v:GetArrayNum() end
local function list(v) local out = {}; for i = 1, count(v) do out[i] = unwrap(v[i]) end; return out end
local function tagName(v)
    v = unwrap(v)
    if v == nil then return nil end
    local ok, s = pcall(function() return v.TagName:ToString() end)
    if ok and s ~= 'None' then return s end
end

-- ---------------------------------------------------------------- currency packs
local PREFIX = 'Object.Property.Denomination.'
local ROOT = debug.getinfo(1, 'S').source:gsub('^@', ''):gsub('\\', '/'):match('^(.*)/Scripts/')
local PACKS = ROOT .. '/Currencies'

local function fileExists(path)
    local f = io.open(path, 'r')
    if f then f:close() end
    return f ~= nil
end

-- Folder names in Currencies. Lua cannot list folders and a shell would open a window, so UE4SS's
-- IterateGameDirectories is used; the core config names packs to probe if that fails.
local function packFolders()
    local names, seen = {}, {}
    local function add(name)
        if not seen[name] and fileExists(PACKS .. '/' .. name .. '/currency.lua') then
            names[#names + 1] = name
            seen[name] = true
        end
    end
    local ok, err = pcall(function()
        local parts = {}
        for p in PACKS:gmatch('[^/]+') do parts[#parts + 1] = p end
        local bin
        for i, p in ipairs(parts) do if p:lower() == 'binaries' then bin = i end end
        if not bin or bin < 2 then return end
        local function child(parent, name)
            if type(parent) ~= 'table' then return nil end
            if type(parent[name]) == 'table' then return parent[name] end
            for key, entry in pairs(parent) do
                if type(key) == 'string' and type(entry) == 'table' and
                        (key:lower() == name:lower() or
                         type(entry.__name) == 'string' and entry.__name:lower() == name:lower()) then
                    return entry
                end
            end
        end
        local node = IterateGameDirectories()
        for i = bin - 1, #parts do node = child(node, parts[i]) end
        for name, sub in pairs(node or {}) do
            if type(name) == 'string' and name:sub(1, 2) ~= '__' and type(sub) == 'table' then add(name) end
        end
    end)
    if not ok then log('WARNING cannot list ' .. PACKS .. ' (' .. tostring(err) .. '): probing the known packs') end
    for _, name in ipairs(core.knownPacks or {}) do add(name) end
    return names
end

local CURRENCIES = {} -- every pack found, in cycle order
local ACTIVE = {}     -- packs whose gameplay tags are registered
local XXL_LIST = {}   -- the XXL counter's currencies after the game's four: ACTIVE, then Currency Framework's (installXXL)
local BY_CODE = {}
local DENOMS, BY_TAG = {}, {} -- denominations of the active packs, in the order they are added to the game
-- Where they sit in the game's table of bills (GetDenominations): the game numbers bills by their row there and heaps
-- draw by that number (d.vis). Set by assignTableIndices and TABLE.place: BY_VIS[number] = denomination, ORDERED_VIS
-- the numbers in ascending order, MAX_VIS the highest; TABLE.pak when NewCurrencyCore_Denoms_P holds the rows,
-- TABLE.rows its count; TABLE.byTag and TABLE.n the game's table as read at start (rows of other mods included).
local BY_VIS, ORDERED_VIS, MAX_VIS = {}, {}, -1
local TABLE = {pak = false, rows = 0}
-- the highest index up to which every one of ours is drawn (has[index]), from below (indices of packs not installed,
-- between ours, are not ours to draw)
local function drawnTop(has, vanillaCount)
    local top = vanillaCount - 1
    for _, vis in ipairs(ORDERED_VIS) do
        if not has[vis] then break end
        top = vis
    end
    return top
end

local function loadPacks()
    for _, name in ipairs(packFolders()) do
        local dir = PACKS .. '/' .. name
        local chunk, err = loadfile(dir .. '/currency.lua')
        local ok, cfg = false, err
        if chunk then ok, cfg = pcall(chunk) end
        if not ok or type(cfg) ~= 'table' or type(cfg.code) ~= 'string' or type(cfg.denominations) ~= 'table' then
            log('ERROR currency pack ' .. name .. ' not loaded: ' .. tostring(ok and 'currency.lua returns no code/denominations' or cfg))
        elseif BY_CODE[cfg.code] then
            log('ERROR currency pack ' .. name .. ': code ' .. cfg.code .. ' already comes from another pack')
        else
            local c = {cfg = cfg, code = cfg.code, dir = dir, texdir = dir .. '/Textures/', tag = PREFIX .. cfg.code,
                tagRoot = cfg.xxlTagRoot or ('NewCurrency' .. cfg.code), order = cfg.order or 100, denoms = {}}
            -- XXL counter cycle: highest denomination first, 0 means "all bills of the currency" (as in the game)
            c.xxl = {}
            for i = #cfg.denominations, 1, -1 do c.xxl[#c.xxl + 1] = cfg.denominations[i] end
            c.xxl[#c.xxl + 1] = 0
            if fileExists(dir .. '/story_data.lua') then
                local sd, serr = loadfile(dir .. '/story_data.lua')
                local okS, data = false, serr
                if sd then okS, data = pcall(sd) end
                if okS and type(data) == 'table' then c.storyData = data
                else log('ERROR ' .. cfg.code .. ' story_data.lua: ' .. tostring(data)) end
            end
            CURRENCIES[#CURRENCIES + 1] = c
            BY_CODE[c.code] = c
        end
    end
    table.sort(CURRENCIES, function(a, b) if a.order ~= b.order then return a.order < b.order end; return a.code < b.code end)
end

-- the first version of the ruble was a mod of its own; both at once would register the ruble twice
local function checkLegacy()
    local mods = ROOT:match('^(.*)/[^/]+$')
    if mods and fileExists(mods .. '/NewCurrencyRUB/enabled.txt') then
        log('WARNING the old NewCurrencyRUB mod is enabled as well: disable it (rename its enabled.txt), '
            .. 'the ruble now comes from Currencies/RUB')
    end
end

-- ---------------------------------------------------------------- engine helpers
local holder
local function retain(obj)
    if not valid(obj) then return obj end
    if not valid(holder) then
        holder = StaticFindObject('/Script/Engine.' .. MOD .. 'References')
        if not valid(holder) then
            local cls = StaticFindObject('/Script/Engine.ObjectLibrary')
            holder = StaticConstructObject(cls, cls:GetOuter(), FName(MOD .. 'References'), 0, 0x40000000)
        end
        holder.bUseWeakReferences = false
    end
    holder.Objects[count(holder.Objects) + 1] = obj
    return obj
end

local function loadClass(path)
    local k = H.GetKismetSystemLibrary()
    local cls = k:LoadClassAsset_Blocking(k:Conv_SoftClassPathToSoftClassRef(k:MakeSoftClassPath(path)))
    if valid(cls) then retain(cls) end
    return cls
end

-- An asset by its path, through the engine (UKismetSystemLibrary::LoadAsset_Blocking): a loaded one comes back at once
-- (the engine's own hash lookup), another is loaded; nil when there is none. Never StaticFindObject first: for an object
-- that is not loaded UE4SS 3.0.1 walks every UObject, comparing outers, and in a big save that walk meets objects being
-- destroyed and crashes in UObject::GetOutermost (2026-12-02, a player's 1100-hour save crashed about 90 s after loading
-- in most runs; the walks were this core's lookups of story quest assets and CCSPerfFix's of the big UV lamp class).
-- StaticFindObject stays for what is always there (/Script classes, their defaults, functions of loaded classes).
local function loadPath(path)
    local k = H.GetKismetSystemLibrary()
    local ok, o = pcall(function() return k:LoadAsset_Blocking(k:Conv_SoftObjPathToSoftObjRef(k:MakeSoftObjectPath(path))) end)
    if ok and valid(o) then return o end
    return nil
end

local objCache = {}
local function loadObject(path)
    local o = objCache[path]
    if valid(o) then return o end
    o = loadPath(path)
    if valid(o) then objCache[path] = retain(o) end
    return o
end

local subsystemLibrary
local subsystemClasses = {} -- StaticFindObject is not free either: classes are looked up once
local function service(name, world)
    if not valid(subsystemLibrary) then subsystemLibrary = StaticFindObject('/Script/Engine.Default__SubsystemBlueprintLibrary') end
    local cls = subsystemClasses[name]
    if not (cls ~= nil and valid(cls)) then cls = StaticFindObject('/Script/CashCleanerSim.' .. name); subsystemClasses[name] = cls end
    if valid(subsystemLibrary) and valid(cls) and valid(world) then return subsystemLibrary:GetWorldSubsystem(world, cls) end
end

local function worldOf(context)
    context = unwrap(context)
    if valid(context) then
        local ok, w = pcall(function() return context:GetWorld() end)
        if ok and valid(w) then return w end
    end
    local gi = H.GetGameInstance()
    if valid(gi) then return gi:GetWorld() end
end

-- ---------------------------------------------------------------- struct field names
-- The money structs changed between game versions, so their field names are read at runtime.
local function structFields(path)
    local s = StaticFindObject(path)
    local names = {}
    if valid(s) then s:ForEachProperty(function(p) names[#names + 1] = p:GetFName():ToString() end) end
    return names
end

local function buildRows()
    local mv = structFields('/Script/CashCleanerSim.MoneyValue')         -- expected: Currency, Value
    local cv = structFields('/Script/CashCleanerSim.ComplexValue')       -- expected: Value, SubValue
    log('MoneyValue fields: ' .. table.concat(mv, ', ') .. '; ComplexValue fields: ' .. table.concat(cv, ', '))
    local curField, valueField = mv[1] or 'Currency', mv[2] or 'Value'
    -- a row of the game's table of bills: denomination tag -> money value (currency tag, whole units)
    function TABLE.row(tag, currencyTag, units)
        local amount
        if #cv >= 1 then amount = {[cv[1]] = units}; if cv[2] then amount[cv[2]] = 0 end else amount = units end
        return {key = {TagName = FName(tag)}, value = {[curField] = {TagName = FName(currencyTag)}, [valueField] = amount}}
    end
    for _, d in ipairs(DENOMS) do d.row = TABLE.row(d.tag, d.cur.tag, d.n) end
end

-- ---------------------------------------------------------------- textures and materials
local KRL, KML
local texCache = {}
local function pngVersion(png)
    if png:read(8) ~= '\137PNG\r\n\26\n' then return end
    local version = 0xcbf29ce484222325
    while true do
        local header = png:read(8)
        if not header or #header ~= 8 then return end
        local size, kind = string.unpack('>I4c4', header)
        if not png:seek('cur', size) then return end
        local crc = png:read(4)
        if not crc or #crc ~= 4 then return end
        version = (version ~ string.unpack('>I4', crc)) * 0x100000001b3
        if kind == 'IEND' then return ('%016x'):format(version) end
    end
end

local function fastTexturePath(c, file, path)
    local dir = c.texdir .. 'Fast/'
    if c.fastTextures == nil then
        local marker = io.open(dir .. 'prepared', 'rb')
        c.fastTextures = marker ~= nil
        if marker then marker:close() end
    end
    if not c.fastTextures or file:sub(-4) ~= '.png' then return end
    local png = io.open(path, 'rb')
    if not png then return end
    local version = pngVersion(png)
    png:close()
    if not version then return end
    local fast = dir .. file:sub(1, -5) .. '.' .. version .. '.tga'
    local cached = io.open(fast, 'rb')
    if cached then cached:close(); return fast end
end

local function texture(c, file, world)
    local path = c.texdir .. file
    local cached = texCache[path]
    if cached ~= nil then return cached or nil end
    KRL = KRL or StaticFindObject('/Script/Engine.Default__KismetRenderingLibrary')
    local ok, t
    local fast = fastTexturePath(c, file, path)
    if fast then ok, t = pcall(function() return KRL:ImportFileAsTexture2D(world, fast) end) end
    if not ok or not valid(t) then
        ok, t = pcall(function() return KRL:ImportFileAsTexture2D(world, path) end)
    end
    if ok and valid(t) then
        retain(t)
        texCache[path] = t
        log('TEXTURE ' .. c.code .. '/' .. file .. ' loaded')
        return t
    end
    texCache[path] = false
    log('WARNING texture ' .. path .. ' not loaded: ' .. tostring(ok and 'invalid result' or t))
end

local function baseMaterial(kind, variant, c)
    local row = Vanilla[kind][c.cfg.baseDenomination or 'Object.Property.Denomination.EUR.50']
    return loadObject(row and row[variant] or Vanilla[kind .. 'Invalid'])
end

-- Material vector parameters are linear colours; the packs hold sRGB hex like the editor shows.
local function linearColor(hex)
    local function ch(i)
        local v = tonumber(hex:sub(i, i + 1), 16) / 255
        return v <= 0.04045 and v / 12.92 or ((v + 0.055) / 1.055) ^ 2.4
    end
    return {R = ch(1), G = ch(3), B = ch(5), A = 1.0}
end

local materialNames
local function applyTapeColors(mid, d, names)
    local tape = d.tape
    if not tape then
        local cfg = d.cur.cfg
        local stripe = cfg.tapeColors and cfg.tapeColors[d.n]
        tape = {base = cfg.tapeBase and linearColor(cfg.tapeBase), stripe = stripe and linearColor(stripe)}
        d.tape = tape
    end
    if tape.base then mid:SetVectorParameterValue(names.tapeA, tape.base) end
    if tape.stripe then mid:SetVectorParameterValue(names.tapeB, tape.stripe) end
end

-- The pack's textures, band colours on a material instance made from a vanilla bill or pack material.
local function applyOurParams(mid, kind, d, world)
    if not materialNames then
        materialNames = {base = FName('Money BaseColor'), uv = FName('MoneyFactoryMark'),
            tapeA = FName('TapeColorA'), tapeB = FName('TapeColorB'), seed = FName('Seed')}
    end
    local textures = d.textures
    if not textures then
        local c = d.cur
        local stem = c.code .. '_' .. d.n
        textures = {base = texture(c, stem .. '.png', world), uv = texture(c, stem .. '_UV.png', world)}
        d.textures = textures
    end
    mid:SetTextureParameterValue(materialNames.base, textures.base)
    if textures.uv then mid:SetTextureParameterValue(materialNames.uv, textures.uv) end
    if kind == 'pack' then
        local okTape, errTape = pcall(applyTapeColors, mid, d, materialNames)
        if not okTape then logOnce('tape', 'WARNING pack band colours: ' .. tostring(errTape)) end
    end
end

-- variant: 1 normal, 2 fake, 3 rare (same order as the game's S_MoneyMaterials).
local function makeMaterial(kind, d, variant, world)
    local parent = baseMaterial(kind, variant, d.cur)
    if not valid(parent) or not texture(d.cur, d.cur.code .. '_' .. d.n .. '.png', world) then return nil, parent end
    KML = KML or StaticFindObject('/Script/Engine.Default__KismetMaterialLibrary')
    local ok, m = pcall(function() return KML:CreateDynamicMaterialInstance(world, parent, FName('None'), 1) end)
    if not ok then ok, m = pcall(function() return KML:CreateDynamicMaterialInstance(world, parent, FName('None')) end) end
    if not ok or not valid(m) then
        logOnce('mid-fail-' .. kind, 'ERROR cannot create a material instance: ' .. tostring(m))
        return nil, parent
    end
    applyOurParams(m, kind, d, world)
    return m, parent
end

-- One shared instance per kind, denomination and variant: what FL_Visual hands to the game.
-- The game expects constant materials there and makes its own dynamic instance per object when it
-- needs per-object parameters (packs: wet, dirt, ink, goo, seed, marks; burning bills). For a dynamic
-- source UPrimitiveComponent::CreateDynamicMaterialInstance returns that same instance, so such
-- objects get a private instance instead (see installPrivateMaterials).
local ourMaterials = {bill = {}, pack = {}}
local sharedInfo, infoCount = {}, 0 -- [shared instance address] = {kind, d, variant, id}

-- Cooked materials (NewCurrencyCore_Materials_P, tools/build_materials.sh, 2026-11-23): every pack denomination's
-- textures (BC1 with mip levels) and material instances (bill and pack; normal, fake, rare: children of the game's
-- materials of the base denomination with the textures and band colours makeMaterial sets here), and the
-- denominations in FL_Visual's own material tables. When the installed PNGs are the ones the pak was made from
-- (materials_manifest.lua) and FL_Visual hands out those materials, the game uses them like its own: no Lua hook on
-- each material request, no private instances, no textures imported at startup. Otherwise everything is made here.
local ASSET_ROOT = '/Game/NewCurrencyCore/Money/'
local VARIANT_SUFFIX = {'', '_Fake', '_Rare'}
local assetMaterials = false
local function assetPath(kind, d, variant)
    local name = 'MI_Money' .. (kind == 'bill' and 'Bill' or 'Pack') .. '_' .. d.cur.code .. d.n .. VARIANT_SUFFIX[variant]
    return ASSET_ROOT .. d.cur.code .. '/' .. name .. '.' .. name
end
-- by soft object path: UE4SS's LoadAsset looks assets up in the asset registry, which has no mod assets
local assetCache = {}
local function loadAsset(path)
    local o = assetCache[path]
    if valid(o) then return o end
    o = loadPath(path)
    if valid(o) then assetCache[path] = retain(o) end
    return o
end

local function useAssetMaterials(world, cookedOnly)
    local okM, manifest = pcall(require, 'materials_manifest')
    if not okM or type(manifest) ~= 'table' then return false, 'no materials_manifest.lua' end
    for _, d in ipairs(DENOMS) do
        local m = manifest[d.tag]
        if not m then return false, d.tag .. ' is not in the materials pak' end
        for key, file in pairs({base = d.cur.code .. '_' .. d.n .. '.png', uv = d.cur.code .. '_' .. d.n .. '_UV.png'}) do
            local f = io.open(d.cur.texdir .. file, 'rb')
            local version = f and pngVersion(f)
            if f then f:close() end
            if version ~= m[key] then return false, d.cur.code .. '/' .. file .. ' is not the one the materials pak was made from' end
        end
        for variant = 1, 3 do
            for _, kind in ipairs({'bill', 'pack'}) do
                if not valid(loadAsset(assetPath(kind, d, variant))) then
                    return false, assetPath(kind, d, variant) .. ' not found (is NewCurrencyCore_Materials_P in ~mods?)'
                end
            end
        end
    end
    if cookedOnly then return true end
    -- the game's own table must hand them out (another mod's FL_Visual would hide ours, unless TableMerge added them)
    local flv = StaticFindObject('/Game/Core/Objects/System/FL_Visual.Default__FL_Visual_C')
    if not valid(flv) then return false, 'FL_Visual not found' end
    for _, d in ipairs({DENOMS[1], DENOMS[#DENOMS]}) do
        for variant = 1, 3 do
            local ok, got = pcall(function()
                return flv['Get Desired Pack Material'](flv, variant == 3, variant == 2, {TagName = FName(d.tag)}, world)
            end)
            got = ok and unwrap(got) or nil
            local want = loadAsset(assetPath('pack', d, variant))
            if not (valid(got) and got:GetAddress() == want:GetAddress()) then
                return false, "FL_Visual's pack table does not hand out " .. assetPath('pack', d, variant)
                    .. ' (' .. (ok and (valid(got) and got:GetFullName() or 'nothing') or tostring(got)) .. ')'
            end
        end
    end
    return true
end

local function ourMaterial(kind, d, variant, world)
    local slot = ourMaterials[kind][d.tag]
    if not slot then slot = {}; ourMaterials[kind][d.tag] = slot end
    if valid(slot[variant]) then return slot[variant] end
    if assetMaterials then
        slot[variant] = loadAsset(assetPath(kind, d, variant))
        if valid(slot[variant]) then return slot[variant] end
    end
    local mid, parent = makeMaterial(kind, d, variant, world)
    if mid then
        retain(mid)
        infoCount = infoCount + 1
        sharedInfo[mid:GetAddress()] = {kind = kind, d = d, variant = variant, id = infoCount}
        logOnce('mid-' .. kind, 'MATERIAL ' .. kind .. ' instances are created from ' .. parent:GetFullName())
    end
    slot[variant] = mid or parent
    return slot[variant]
end

local byNameIndex = {}
local function tagComparisonIndex(tag) return tag.TagName:GetComparisonIndex() end
local function denomOfTag(tag)
    tag = unwrap(tag)
    if tag == nil then return nil end
    local okI, idx = pcall(tagComparisonIndex, tag)
    if okI and idx then
        local d = byNameIndex[idx]
        if d == nil then d = BY_TAG[tagName(tag) or ''] or false; byNameIndex[idx] = d end
        return d or nil
    end
    return BY_TAG[tagName(tag) or '']
end
local function materialFor(kind, rare, fake, denomination, world)
    local d = denomOfTag(denomination)
    if not d then return nil end -- not ours: keep the game's material
    local variant = unwrap(rare) and 3 or (unwrap(fake) and 2 or 1)
    local existing = ourMaterials[kind][d.tag]
    local mid = existing and existing[variant]
    if valid(mid) then return mid end
    local ok, m = pcall(ourMaterial, kind, d, variant, worldOf(world))
    if ok and valid(m) then return m end
    logOnce('mat-err-' .. kind, 'ERROR material for ' .. d.tag .. ': ' .. tostring(m))
    return nil
end

-- ---------------------------------------------------------------- private materials per object
-- Packs, money stacks, the money gun and burning bills write their own parameters into the material
-- instance the game made for them. With our shared instance they would all write into one material
-- (goo, dirt or a burn of one object shown on all of them). After the game has set it up, such an
-- object gets a private instance made the same way; its parameters are applied again and the shared
-- instance gets its own parameters back.
local private = require('private_material_cache').new(MOD, valid)
local hookProfile = os.getenv('CCS_PROFILE_HOOKS') == '1' and require('hook_profile').new() or nil
local function measureHook(path, callback)
    return RegisterHook(path, hookProfile and hookProfile:wrap(path, callback) or callback)
end
every(500, 'private-material-cache', function() private:sweep() end)
if hookProfile then
    every(15000, 'lua-heap-samples', function()
        log(private:summary())
        hookProfile:report(log)
    end)
end

local function clearMaterial(mid) mid:ClearParameterValues() end
local function materialAddress(object)
    return object and object:GetAddress()
end

local function privateMaterial(address, field, kind, d, variant, owner, current)
    local cached = private:lookup(address, field, d, variant)
    if cached then
        -- The pack already owns this exact MID when the selected appearance stayed unchanged.
        -- A pooled owner receiving a new appearance still needs the original clean base.
        if materialAddress(current) ~= cached:GetAddress() then
            pcall(clearMaterial, cached)
            applyOurParams(cached, kind, d, owner:GetWorld())
        end
        return cached, true
    end
    local own = makeMaterial(kind, d, variant, owner:GetWorld())
    if own then private:remember(address, field, d, variant, own) end
    return own, false
end

local function sharedSide(owner, field)
    local mid = owner[field]
    return mid, mid and sharedInfo[mid:GetAddress()]
end

local function privatize(owner, address, mesh, element, field, shared, info)
    if not info then return nil end
    local own, reused = privateMaterial(address, field, info.kind, info.d, info.variant, owner)
    if not own then return nil end
    local sameBinding = false
    if reused then
        local ok, current = pcall(mesh.GetMaterial, mesh, element)
        sameBinding = ok and materialAddress(current) == own:GetAddress()
    end
    if sameBinding then
        private.unchangedBinds = private.unchangedBinds + 1
    else
        mesh:SetMaterial(element, own)
    end
    owner[field] = own
    return shared, info, own
end

local function applySharedParams(mid, info)
    applyOurParams(mid, info.kind, info.d, mid:GetWorld())
end
local function restoreShared(mid, info)
    if mid then
        pcall(clearMaterial, mid)
        pcall(applySharedParams, mid, info)
    end
end
local function restoreSides(top, topInfo, bottom, bottomInfo)
    restoreShared(top, topInfo)
    if bottom and materialAddress(bottom) ~= materialAddress(top) then restoreShared(bottom, bottomInfo) end
end

local busy = {}
local function guarded(kind, address, refresh, ...)
    if busy[address] then return end
    busy[address] = true
    local ok, err = pcall(refresh, ...)
    busy[address] = nil
    if not ok then logOnce('private-' .. kind, 'WARNING private material (' .. kind .. '): ' .. tostring(err)) end
end

local function seedSide(mid, seed)
    if mid then pcall(mid.SetScalarParameterValue, mid, materialNames.seed, seed) end
end

local packClass, stackClass
local packSlot = {}
local sides = {'TopMaterial', 'BottomMaterial'}
local packBases = {'LastTopMaterialBase', 'LastBottomMaterialBase'}
local stackLastTags = {'LastTopTags', 'LastBottomTags'}
local invalidateTag
local function invalidateStackMarks(stack, slot)
    -- Only the last-rendered tags are changed. If that cache is empty, the
    -- Blueprint already handles nonempty desired tags on the new material.
    local field = stackLastTags[slot]
    local tags = stack[field].GameplayTags
    if count(tags) == 0 then return end
    local first = unwrap(tags[1])
    if tagName(first) == 'Invalid' then return end
    invalidateTag = invalidateTag or FName('Invalid')
    first.TagName = invalidateTag
    if tagName(stack[field].GameplayTags[1]) ~= 'Invalid' then
        error('the previous mark tags could not be reset')
    end
    if hookProfile then logOnce('stack-tag-cache-reset', 'MATERIAL stack mark cache invalidation verified') end
end
local function packMaterialFor(rare, fake, denomination, world)
    local pack = unwrap(world)
    local isStack, isPack = false, false
    if valid(pack) then
        isPack = packClass and pack:IsA(packClass)
        isStack = not isPack and stackClass and pack:IsA(stackClass)
    end
    if isPack or isStack then
        -- The Blueprint selects its top, then its bottom material.
        local address = pack:GetAddress()
        local slot = (packSlot[address] or 0) + 1
        packSlot[address] = slot
        local field = sides[slot]
        local d = denomOfTag(denomination)
        if field and d then
            local variant = unwrap(rare) and 3 or (unwrap(fake) and 2 or 1)
            local previous = pack[packBases[slot]]
            local ok, mid = pcall(privateMaterial, address, field, 'pack', d, variant, pack, previous)
            if ok and valid(mid) then
                if isStack then
                    if materialAddress(previous) ~= mid:GetAddress() then
                        local okMarks, markError = pcall(invalidateStackMarks, pack, slot)
                        if not okMarks then
                            logOnce('stack-tags', 'WARNING cannot invalidate stack marks: ' .. tostring(markError))
                            return materialFor('pack', rare, fake, denomination, world)
                        end
                    end
                    logOnce('stack-direct', 'MATERIAL stack slots use stable private bases in UpdateMaterials')
                else
                    logOnce('pack-direct', 'MATERIAL pack slots receive private instances on the first pass')
                end
                return mid
            end
            logOnce('pack-direct-error', 'WARNING direct pack material: ' .. tostring(mid))
        end
        if not d then return nil end
    end
    return materialFor('pack', rare, fake, denomination, world)
end

local function refreshPack(pack)
    pack:UpdateMaterials()
    pack:HandleModifiers()
end

local function repairPack(pack, address, top, topInfo, bottom, bottomInfo)
    local mesh = pack.Mesh
    local topShared, topBase, topOwn = privatize(pack, address, mesh, 0, 'TopMaterial', top, topInfo)
    local bottomShared, bottomBase, bottomOwn = privatize(pack, address, mesh, 1, 'BottomMaterial', bottom, bottomInfo)
    if not topOwn and not bottomOwn then return end
    local seed = pack.Seed
    seedSide(topOwn, seed)
    seedSide(bottomOwn, seed)
    pack.bTopMarksChanged, pack.bBottomMarksChanged = true, true
    local ok, err = pcall(refreshPack, pack)
    restoreSides(topShared, topBase, bottomShared, bottomBase)
    if not ok then error(err, 0) end
end

local function repairStack(stack, address, separate, top, topInfo, bottom, bottomInfo)
    local mesh = stack.Mesh
    local topShared, topBase, topOwn = privatize(stack, address, mesh, 0, 'TopMaterial', top, topInfo)
    local bottomShared, bottomBase, bottomOwn = privatize(stack, address, mesh, 1, 'BottomMaterial', bottom, bottomInfo)
    if not topOwn and not bottomOwn then return end
    local seed = unwrap(separate) and stack.BillSeed or stack.MeshSeed
    seedSide(topOwn, seed)
    seedSide(bottomOwn, seed)
    local ok, err = pcall(stack.HandleModifiers, stack)
    restoreSides(topShared, topBase, bottomShared, bottomBase)
    if not ok then error(err, 0) end
end

local function repairGun(gun, address, shared, info)
    local mid, base = privatize(gun, address, gun.Money, 0, 'MoneyMaterial', shared, info)
    if not mid then return end
    local ok, err = pcall(gun.UpdateMoneyModifiers, gun)
    restoreShared(mid, base)
    if not ok then error(err, 0) end
end

local burn
local function startBurn(mid)
    burn = burn or FName('Burn?')
    mid:SetScalarParameterValue(burn, 1.0)
end
local function repairBill(bill, address, shared, info)
    local mid, base, own = privatize(bill, address, bill.Mesh, 0, 'BurnDown_DynamicMaterial', shared, info)
    if not mid then return end
    local ok, err = pcall(startBurn, own)
    restoreShared(mid, base)
    if not ok then error(err, 0) end
end

local function installPrivateMaterials()
    local OBJ = '/Game/Core/Objects/'
    local function hook(class, fn, cb)
        local path = OBJ .. class .. '.' .. class .. '_C'
        local cls = loadClass(path)
        if not valid(cls) then log('WARNING ' .. class .. ' not found: shared materials stay shared'); return end
        measureHook(path .. ':' .. fn, cb)
        return cls
    end
    packClass = hook('BP_MoneyPack', 'UpdateMaterials', function(ctx)
        local pack = unwrap(ctx)
        local address = pack:GetAddress()
        packSlot[address] = nil
        if next(sharedInfo) == nil or busy[address] then return end
        local top, topInfo = sharedSide(pack, 'TopMaterial')
        local bottom, bottomInfo = sharedSide(pack, 'BottomMaterial')
        if topInfo or bottomInfo then guarded('pack', address, repairPack, pack, address, top, topInfo, bottom, bottomInfo) end
    end)
    stackClass = hook('BP_MoneyStack', 'UpdateMaterials', function(ctx, separate)
        local stack = unwrap(ctx)
        local address = stack:GetAddress()
        packSlot[address] = nil
        if next(sharedInfo) ~= nil then
            local top, topInfo = sharedSide(stack, 'TopMaterial')
            local bottom, bottomInfo = sharedSide(stack, 'BottomMaterial')
            if topInfo or bottomInfo then
                guarded('stack', address, repairStack, stack, address, separate, top, topInfo, bottom, bottomInfo)
            end
        end
    end)
    hook('BP_MoneyGun', 'UpdateMoneyMaterial', function(ctx)
        local gun = unwrap(ctx)
        local mid, info = sharedSide(gun, 'MoneyMaterial')
        if info then
            local address = gun:GetAddress()
            guarded('gun', address, repairGun, gun, address, mid, info)
        end
    end)
    hook('BP_MoneyBill', 'BurnDown', function(ctx)
        local bill = unwrap(ctx)
        local mid, info = sharedSide(bill, 'BurnDown_DynamicMaterial')
        if info then
            local address = bill:GetAddress()
            guarded('bill', address, repairBill, bill, address, mid, info)
        end
    end)
    log('MATERIAL packs, stacks, the money gun and burning bills get private material instances')
end



-- ---------------------------------------------------------------- bill denomination from a stored state
local utils
local function findStoredState(bank, id)
    return unwrap(bank.StoredStates:Find(id))
end
local function denominationOfState(id, world)
    local bank = service('InteractiveObjectBank', world)
    utils = utils or StaticFindObject('/Script/CashCleanerSim.Default__InteractiveObjectUtils')
    if not valid(bank) or not valid(utils) then return nil end
    local ok, state = pcall(findStoredState, bank, id)
    if not ok or not state then return nil end
    local data = {}
    if not utils:FindTypedObjectData_Generic(data, state.Data) then return nil end
    local tags = unwrap(data.GameplayTags.GameplayTags)
    for i = 1, count(tags) do
        local s = tagName(tags[i])
        if s and s:sub(1, #PREFIX) == PREFIX then return s end
    end
end

local function copyGuid(g)
    g = unwrap(g)
    return {A = g.A, B = g.B, C = g.C, D = g.D}
end
-- GUIDs keep their denomination. Retire one old entry at a time, so a long
-- counting session never hands the Lua collector a whole abandoned cache.
local GUID_CACHE_LIMIT = 32768
local denomById, recentIds, guidCursor = {}, {}, 1
local function denominationOfId(idParam, counter)
    local g = unwrap(idParam)
    local a, b, c, d = g.A, g.B, g.C, g.D
    local key = string.pack('<I4I4I4I4', a & 0xffffffff, b & 0xffffffff, c & 0xffffffff, d & 0xffffffff)
    local cached = denomById[key]
    if cached then return cached end
    local value = denominationOfState({A = a, B = b, C = c, D = d}, counter:GetWorld())
    -- StoredStates can still be arriving while the world is being restored.
    if not value then return nil end
    local retired = recentIds[guidCursor]
    if retired then denomById[retired] = nil end
    recentIds[guidCursor], denomById[key] = key, value
    guidCursor = guidCursor % GUID_CACHE_LIMIT + 1
    return value
end

-- ---------------------------------------------------------------- XXL counter (BP_MoneyCounterTier3)
-- The counter cycles USD, EUR, JPY, GBP (CurrencySettingsIndex 0..3). The packs' currencies come after
-- GBP (positions 4, 5, ...): while one is selected, the Blueprint index stays at 3 (GBP) and the hooks
-- answer for that currency. The save keeps only that index, so the choice is also kept as a gameplay tag
-- on the counter (its tags are saved with it): <tag root>.XXL.Slot<slot>.<denomination or All>, present
-- while the slot shows that currency. After a load the counters with such a tag get the currency back.
local counters = {} -- [counter address] = {[slot] = {pos = 0.., denom = index in the currency's xxl list}}
local function cycleLength() return 4 + #XXL_LIST + #(Foreign.xxl or {}) end
local function xxlState(counter, slot)
    local key = counter:GetAddress()
    local t = counters[key]
    if not t then t = {}; counters[key] = t end
    local st = t[slot]
    if not st then st = {}; t[slot] = st end
    return st
end
local function arrayAt(arr, slot) return unwrap(unwrap(arr)[slot + 1]) end
local function xxlActive(counter, slot) -- the slot's state and currency while it shows one of ours
    local t = counters[counter:GetAddress()]
    local st = t and t[slot]
    local c = st and st.pos and XXL_LIST[st.pos - 3]
    if c and arrayAt(counter.CurrencySettingsIndex, slot) == 3 then return st, c end
end
local function xxlTagName(c, slot, v) return c.tagRoot .. '.XXL.Slot' .. slot .. '.' .. (v == 0 and 'All' or tostring(v)) end
-- the choice tags exist for our packs and for Currency Framework builds that declare them (foreign.lua)
local function xxlTagged(c) return c and (not c.foreign or c.xxlTags) end
local function xxlSave(counter, slot, st)
    local holderTags = counter.GameplayTags
    if not valid(holderTags) then return end
    local cur = st.pos and XXL_LIST[st.pos - 3]
    local want = xxlTagged(cur) and xxlTagName(cur, slot, cur.xxl[(st.denom or 0) + 1]) or nil
    for _, c in ipairs(XXL_LIST) do
        for _, v in ipairs(xxlTagged(c) and c.xxl or {}) do
            local name = xxlTagName(c, slot, v)
            local tag = {TagName = FName(name)}
            local has = holderTags:HasTag(tag, true)
            if name == want and not has then holderTags:AddTag(tag, true)
            elseif name ~= want and has then holderTags:RemoveTag(tag, true, true) end
        end
    end
end
local function showSign(w, c)
    local sign = texture(c, c.signFile or (c.code .. '_Sign.png'), w:GetWorld())
    if sign and valid(w.CurrencyImg) then w.CurrencyImg:SetBrushFromTexture(sign, false) end
end
-- Slots of an XXL counter. The game's has three; mods that replace it with more (Tier 3 Counter Expansion: 4, 8 or
-- 14) name the parts of the extra slots the same way, numbered on: screens SCREEN_<n>, denomination button widgets
-- BtnWidget_NOM, BtnWidget_NOM2, ButtonWidget_NOM<n>, currency buttons MoneyCounterButton_CURRENCY,
-- SM_MoneyCounterButton_CURRENCY<n>, denomination buttons MoneyCounterButton_NOM<n> (n = slot + 1, read from that
-- mod's counter Blueprint 2026-11-29). A slot's choice is saved as a tag, registered for slots below xxl.MAX_SLOTS
-- (0-2 in each pack's tags file, the rest in the core's pak, tools/gen_xxl_tags.py).
local xxl = {MAX_SLOTS = 16} -- the slots' helpers (one local: the main chunk is near Lua's 200)
xxl.CLASS = '/Game/Core/Objects/BP_MoneyCounterTier3.BP_MoneyCounterTier3_C'
-- Hooks on the counter's functions. With hooks of several mods on one function the game gets the value of the last
-- one, and they run in the order they were registered. Tier 3 Counter Expansion registers its own (denominations and
-- the money filter) when its first counter is made, after ours, and answered for a slot of ours as for GBP: the screen
-- showed GBP values, our bills were turned away and its index writes hid presses from us (2026-11-29). So ours are
-- registered again once a world has a slot of ours (xxl.wantRehook), behind every hook there by then. An old
-- registration that cannot be removed stays idle (xxl.gen).
xxl.hooks, xxl.gen = {}, 0
function xxl.register(h)
    local gen, callback = xxl.gen, h.callback
    local function current(...) if gen == xxl.gen then return callback(...) end end
    h.pre, h.post = (h.measured and measureHook or RegisterHook)(xxl.CLASS .. ':' .. h.fn, current)
end
function xxl.hook(fn, callback, measured)
    local h = {fn = fn, callback = callback, measured = measured}
    xxl.hooks[#xxl.hooks + 1] = h
    xxl.register(h)
end
function xxl.wantRehook()
    if not xxl.rehooked then xxl.rehooked, xxl.rehookWanted = true, true end
end
function xxl.rehook() -- from the mod's loop only, never inside a hook
    xxl.rehookWanted = false
    xxl.gen = xxl.gen + 1
    for _, h in ipairs(xxl.hooks) do
        local ok, err = pcall(UnregisterHook, xxl.CLASS .. ':' .. h.fn, h.pre, h.post)
        if not ok then logOnce('xxl-unhook', 'WARNING XXL counter: an old hook stays (idle): ' .. tostring(err)) end
        local okR, errR = pcall(xxl.register, h)
        if not okR then log('WARNING XXL counter: hook ' .. h.fn .. ' not registered again: ' .. tostring(errR)) end
    end
    log('XXL counter: hooks registered again, after those of other mods')
end
function xxl.slots(counter)
    local ok, n = pcall(function() return counter.CurrencySettingsIndex:GetArrayNum() end)
    return math.min(ok and tonumber(n) or 3, xxl.MAX_SLOTS)
end
function xxl.screenField(slot) return 'SCREEN_' .. (slot + 1) end
function xxl.denomWidgetField(slot)
    if slot == 0 then return 'BtnWidget_NOM' elseif slot == 1 then return 'BtnWidget_NOM2' end
    return 'ButtonWidget_NOM' .. (slot + 1)
end
function xxl.currencyButtonField(slot)
    return slot == 0 and 'MoneyCounterButton_CURRENCY' or ('SM_MoneyCounterButton_CURRENCY' .. (slot + 1))
end
function xxl.denomButtonField(slot) return 'MoneyCounterButton_NOM' .. (slot + 1) end -- slot 0: PushDenominationSettingButton
-- a component of the counter by name, nil when the counter has none of that name
function xxl.part(counter, field)
    local ok, part = pcall(function() return counter[field] end)
    return ok and valid(part) and part or nil
end
-- the slot's screen shows the slot's denomination of ours (also after another mod wrote its own there)
function xxl.showValue(counter, slot, st, c)
    local comp = xxl.part(counter, xxl.screenField(slot))
    if not comp then return end
    local w = comp:GetWidget()
    if valid(w) then pcall(function() w:SetValueSetting(c.xxl[st.denom + 1]) end) end
    pcall(function() comp:RequestRenderUpdate() end)
end
-- Currency Framework running alone (foreign.lua, F.external) cycles the counter itself: the game's four, then its
-- currencies at index 4 and on. Its hook on the currency button runs before ours (ours are registered again after it,
-- xxl.rehook) and sets its next index; ours then puts the slot where the whole cycle says (the game's four, ours, that
-- mod's), at the index that mod keeps its currency at (4 + its position - 1), so that its own hooks answer for it
-- (screen, denominations, money filter) and saves keep it as it keeps it alone (2026-12-03: its UAK could not be
-- reached, and USD was skipped after the last of ours).
-- Which of its indices holds which of its currencies is asked of that mod itself, not taken from the order of its
-- packs.lua (a later version may order or leave out currencies otherwise): on the first counter this core touches, a
-- slot is set to 4, 5, ... for a moment and its GetCurrencySetting read (that mod's hook answers by the index) until the
-- answer is no currency of its own. Its currencies it does not answer for leave our cycle; with no answer at all none
-- stays on it (logged). Until then the order of packs.lua stands (cfIndex from foreign.lua).
function xxl.cfIndices(counter, slot)
    if xxl.cf or #Foreign.external == 0 then return end
    local arr = unwrap(counter.CurrencySettingsIndex)
    local saved = arrayAt(counter.CurrencySettingsIndex, slot)
    local mine = {}
    for _, e in ipairs(Foreign.external) do mine[e.tag] = e end
    local byIndex, count = {}, 0
    local ok, err = pcall(function()
        for i = 4, 4 + #Foreign.external + 8 do
            arr[slot + 1] = i
            local out = {}
            counter:GetCurrencySetting(slot, out)
            local tag = tagName(out)
            local e = tag and mine[tag]
            if not e or e.cfAnswered then break end
            e.cfAnswered = true
            byIndex[i] = e; count = count + 1
        end
    end)
    pcall(function() arr[slot + 1] = saved end)
    if not ok then log('WARNING XXL counter: Currency Framework\'s indices not read: ' .. tostring(err)); return end
    xxl.cf = {count = count, byIndex = byIndex}
    local shown, lost = {}, {}
    for i = 4, 3 + count do
        local e = byIndex[i]
        e.cfIndex = i - 3
        if not e.sameTag then shown[#shown + 1] = e end
    end
    for _, e in ipairs(Foreign.external) do if not e.cfAnswered then lost[#lost + 1] = e.label end end
    for k in pairs(Foreign.xxl) do Foreign.xxl[k] = nil end
    for i, e in ipairs(shown) do Foreign.xxl[i] = e end
    local where = {}
    for _, e in ipairs(shown) do where[#where + 1] = e.label .. ' ' .. (3 + e.cfIndex) end
    log('XXL counter: Currency Framework answers for ' .. count .. ' of its currencies'
        .. (#where > 0 and (' (' .. table.concat(where, ', ') .. ')') or '')
        .. (#lost > 0 and ('; not for ' .. table.concat(lost, ', ') .. ': left out of our cycle') or ''))
end
-- position in the cycle of a slot's index as that mod writes it
-- (a currency of it with the tag of one of ours is ours: its index stands for ours)
function xxl.posOfIndex(idx)
    local count = xxl.cf and xxl.cf.count or #Foreign.external
    local k = idx % (4 + count)
    if k < 4 then return k end
    local e
    if xxl.cf then e = xxl.cf.byIndex[k] else e = Foreign.external[k - 3] end
    for i, s in ipairs(Foreign.xxl) do if s == e then return 3 + #XXL_LIST + i end end
    for i, c in ipairs(XXL_LIST) do if e and c.tag == e.tag then return 3 + i end end
    return 3
end
-- the slot's screen and denomination button for a currency the game or that mod draws (its own hooks paint it)
function xxl.refreshPlain(counter, slot, tag)
    local comp = xxl.part(counter, xxl.screenField(slot))
    if comp then
        local w = comp:GetWidget()
        if valid(w) then
            pcall(function() w:SetCurrencySettings({TagName = FName(tag)}) end)
            pcall(function() local o = {}; counter:GetDenominationSetting(slot, o); w:SetValueSetting(o.DenominationSetting) end)
        end
        pcall(function() comp:RequestRenderUpdate() end)
    end
    local ok, err = pcall(function() counter['Update Denomitaion Btn Currency'](counter, slot) end)
    if not ok then logOnce('xxl-btn', 'WARNING XXL button refresh: ' .. tostring(err)) end
    local btn = xxl.part(counter, xxl.denomWidgetField(slot))
    if btn then pcall(function() btn:RequestRenderUpdate() end) end
end
local function xxlRefresh(counter, slot, st, c)
    local comp = xxl.part(counter, xxl.screenField(slot))
    if comp then
        local w = comp:GetWidget()
        if valid(w) then
            pcall(function() w:SetCurrencySettings(c.key) end)
            pcall(function() w:SetValueSetting(c.xxl[st.denom + 1]) end)
            pcall(showSign, w, c)
        end
        pcall(function() comp:RequestRenderUpdate() end)
    end
    local ok, err = pcall(function() counter['Update Denomitaion Btn Currency'](counter, slot) end)
    if not ok then logOnce('xxl-btn', 'WARNING XXL button refresh: ' .. tostring(err)) end
    local btn = xxl.part(counter, xxl.denomWidgetField(slot))
    if btn then
        pcall(function()
            showSign(btn:GetUserWidgetObject(), c)
            btn:RequestRenderUpdate()
        end)
    end
end

local function installXXL()
    local counterClass = loadClass(xxl.CLASS)
    if not valid(counterClass) then log('WARNING XXL counter class not found; currency button not extended'); return end
    -- ours, then Currency Framework's when it lets this core handle the counter (foreign.lua; it skips its own)
    for i = #XXL_LIST, 1, -1 do XXL_LIST[i] = nil end
    for _, c in ipairs(ACTIVE) do XXL_LIST[#XXL_LIST + 1] = c end
    for _, c in ipairs(Foreign.currencies) do XXL_LIST[#XXL_LIST + 1] = c end
    xxl.hook('HandleCurrencySetting', function(ctx, slotParam)
        local counter, slot = unwrap(ctx), unwrap(slotParam)
        -- Every slot the counter has (the game's three, or more with a mod that replaces it), up to xxl.MAX_SLOTS: the
        -- parts of a slot are found by name (xxl.screenField and the others), and a slot beyond the registered tags
        -- keeps the game's four currencies (1.0.1, 2026-11-29: a press on slot 7 of a 14-slot counter reached a
        -- refresh made for three slots and crashed the game, reading a property by a nil name).
        if type(slot) ~= 'number' or slot < 0 or slot >= xxl.slots(counter) then
            logOnce('xxl-extra-slots', 'XXL counter: slot ' .. tostring(slot) .. ' is beyond the ' .. xxl.MAX_SLOTS
                .. ' this mod supports: there it cycles the game\'s four currencies')
            return
        end
        local st = xxlState(counter, slot)
        local idx = arrayAt(counter.CurrencySettingsIndex, slot)
        local n = cycleLength()
        local ext = Foreign.external
        if #ext > 0 then
            xxl.cfIndices(counter, slot)
            n = cycleLength()
            -- that mod has stepped its own index already: the press before it is one step back in its cycle
            if st.pos == nil then st.pos = xxl.posOfIndex((idx - 1) % (4 + (xxl.cf and xxl.cf.count or #ext))) end
            st.pos = (st.pos + 1) % n
            local c = XXL_LIST[st.pos - 3]
            local e = Foreign.xxl[st.pos - 3 - #XXL_LIST]
            if c then
                unwrap(counter.CurrencySettingsIndex)[slot + 1] = 3
                st.denom = 0
                xxlRefresh(counter, slot, st, c)
                logOnce('xxl-on-' .. c.code, 'XXL counter: ' .. c.code .. ' selected')
            else
                unwrap(counter.CurrencySettingsIndex)[slot + 1] = e and (3 + e.cfIndex) or st.pos
                unwrap(counter.DenominationSettingIndex)[slot + 1] = 0
                xxl.refreshPlain(counter, slot, e and e.tag or (PREFIX .. ({'USD', 'EUR', 'JPY', 'GBP'})[st.pos + 1]))
                if e then logOnce('xxl-on-cf-' .. e.tag, 'XXL counter: ' .. e.label .. ' of Currency Framework selected') end
            end
            xxl.wantRehook()
            local okS, errS = pcall(xxlSave, counter, slot, st)
            if not okS then logOnce('xxl-save', 'WARNING XXL choice not saved: ' .. tostring(errS)) end
            return
        end
        if st.pos == nil then st.pos = (idx + 3) % 4 end -- first press seen: the index before it
        st.pos = (st.pos + 1) % n
        local c = XXL_LIST[st.pos - 3]
        if c then
            unwrap(counter.CurrencySettingsIndex)[slot + 1] = 3
            st.denom = 0
            xxlRefresh(counter, slot, st, c)
            xxl.wantRehook()
            logOnce('xxl-on-' .. c.code, 'XXL counter: ' .. c.code .. ' selected')
        elseif st.pos ~= idx then
            st.pos = idx -- the index was changed by something else (another mod, a loaded save)
        end
        local ok, err = pcall(xxlSave, counter, slot, st)
        if not ok then logOnce('xxl-save', 'WARNING XXL choice not saved: ' .. tostring(err)) end
    end)
    -- A press of the denomination button (the hook runs after the Blueprint's own handler) steps the slot's
    -- denomination of ours. Each call is one press: before 1.1.0 a press was found by a change of the slot's
    -- denomination index, which another mod may write as well (Tier 3 Counter Expansion writes the index of its GBP
    -- choice there, and a press could leave it as it was). A reset (second parameter true) comes with a change of
    -- currency, which sets ours itself. The screen then shows ours: another mod may have written its own value there.
    xxl.hook('HandleDenominationSetting', function(ctx, slotParam, resetParam)
        local counter, slot = unwrap(ctx), unwrap(slotParam)
        local st, c = xxlActive(counter, slot)
        if not st or unwrap(resetParam) == true then return end
        st.denom = ((st.denom or 0) + 1) % #c.xxl
        local ok, err = pcall(xxlSave, counter, slot, st)
        if not ok then logOnce('xxl-save', 'WARNING XXL choice not saved: ' .. tostring(err)) end
        xxl.showValue(counter, slot, st, c)
    end)
    xxl.hook('GetCurrencySetting', function(ctx, slotParam, out)
        local _, c = xxlActive(unwrap(ctx), unwrap(slotParam))
        if c then out:set(c.key) end
    end, true)
    xxl.hook('GetDenominationSetting', function(ctx, slotParam, out)
        local st, c = xxlActive(unwrap(ctx), unwrap(slotParam))
        if st then out:set(c.xxl[(st.denom or 0) + 1]) end
    end, true)
    xxl.hook('MatchesMoneyFilter', function(ctx, idParam, slotParam, out)
        local counter, slot = unwrap(ctx), unwrap(slotParam)
        local st, c = xxlActive(counter, slot)
        if not st then return end
        local tag = denominationOfId(idParam, counter) or ''
        local d = BY_TAG[tag] or Foreign.byTag[tag]
        local want = c.xxl[(st.denom or 0) + 1]
        out:set(d ~= nil and d.cur == c and (want == 0 or d.n == want))
    end, true)
    every(500, 'xxl-rehook', function() if xxl.rehookWanted then xxl.rehook() end end)
    -- after a load: counters whose tags say a slot showed one of our currencies get it back
    -- Search for actors of this class in the loaded world, including counters initialized later.
    local world, pending, since = nil, {}, 0
    every(2000, 'xxl-restore', function()
        local ok, err = pcall(function()
            local gm = findCached('BP_TheMainGameMode_C')
            local w = gm and gm:GetWorld() or nil
            local key = valid(w) and w:GetAddress() or nil
            if key ~= world then -- another save: forget old counters
                world, counters, pending, since = key, {}, {}, os.clock()
                xxl.rehooked = false
                if key and #Foreign.external > 0 then xxl.wantRehook() end
            end
            if not key or os.clock() - since > 60 then return end
            local found = {}
            H.GetGameplayStatics():GetAllActorsOfClass(w, counterClass, found)
            for _, counter in ipairs(list(found)) do
                local addr = valid(counter) and counter:GetAddress()
                local holderTags = addr and counter.GameplayTags
                local p = addr and pending[addr]
                if not p and addr then p = {tries = 0, done = {}, refresh = {}}; pending[addr] = p end
                -- the saved index may arrive a moment after the counter: look for 30 s, never drop a tag here
                -- (a stale tag goes away on the next press of the currency button, see xxlSave)
                if p and p.tries < 15 and valid(holderTags) and counter.CurrencySettingsIndex:GetArrayNum() >= 3 then
                    p.tries = p.tries + 1
                    for slot = 0, xxl.slots(counter) - 1 do
                        local idx = arrayAt(counter.CurrencySettingsIndex, slot)
                        -- a counter Currency Framework set up alone keeps its currency as an index past GBP
                        -- (4 + its currency, the note in DenominationSettingIndex): taken over as the game's index 3
                        -- with our choice (and its tag when that mod declares them)
                        if not p.done[slot] and idx >= 4 and #Foreign.currencies > 0 then
                            local k = (idx % (4 + #Foreign.currencies)) - 3
                            local c = Foreign.currencies[k]
                            if c then
                                local st = xxlState(counter, slot)
                                st.pos = 3 + #ACTIVE + k
                                st.denom = arrayAt(counter.DenominationSettingIndex, slot) % #c.xxl
                                unwrap(counter.CurrencySettingsIndex)[slot + 1] = 3
                                pcall(xxlSave, counter, slot, st)
                                p.done[slot], p.refresh[slot] = true, 3
                                xxl.wantRehook()
                                local v = c.xxl[st.denom + 1]
                                log('XXL counter: slot ' .. slot .. ' taken over from Currency Framework: ' .. c.code .. ' '
                                    .. (v == 0 and 'all' or v))
                            end
                        end
                        if not p.done[slot] and arrayAt(counter.CurrencySettingsIndex, slot) == 3 then
                            for ci, c in ipairs(XXL_LIST) do
                                for i, v in ipairs(xxlTagged(c) and c.xxl or {}) do
                                    if not p.done[slot] and holderTags:HasTag({TagName = FName(xxlTagName(c, slot, v))}, true) then
                                        local st = xxlState(counter, slot)
                                        st.pos, st.denom = 3 + ci, i - 1
                                        p.done[slot], p.refresh[slot] = true, 3
                                        xxl.wantRehook()
                                        log('XXL counter: slot ' .. slot .. ' restored to ' .. c.code .. ' ' .. (v == 0 and 'all' or v))
                                    end
                                end
                            end
                        end
                    end
                end
                -- the screens may be built after the load: refresh restored slots a few times
                for slot, n in pairs(p and p.refresh or {}) do
                    if n > 0 then
                        p.refresh[slot] = n - 1
                        local st, c = xxlActive(counter, slot)
                        if st then xxlRefresh(counter, slot, st, c) end
                    end
                end
            end
        end)
        if not ok then logOnce('xxl-restore', 'WARNING XXL restore: ' .. tostring(err)) end
    end)
    local codes = {}
    for _, c in ipairs(XXL_LIST) do codes[#codes + 1] = c.code .. (c.foreign and (c.xxlTags and ' (Currency Framework)'
        or ' (Currency Framework; its build declares no choice tags: the choice is not kept in saves)') or '') end
    for _, e in ipairs(Foreign.xxl) do codes[#codes + 1] = e.label .. ' (Currency Framework\'s own, its index ' .. (3 + e.cfIndex) .. ')' end
    log('XXL counter: ' .. table.concat(codes, ', ') .. ' added after GBP on the currency button')
end

-- ---------------------------------------------------------------- XXL counter: radial menu (radial.lua)
-- With the packs' currencies, pressing the XXL counter's currency or denomination button again and again to reach
-- the wanted one got slow. With xxlMenu = true a press of one of these buttons by the player opens a radial menu
-- made of the game's inventory wheel instead (mouse, keyboard and gamepad as the inventory): currencies with their
-- signs, denominations with pictures of the bills. The press itself still goes through the game: the slot is first set one step back, so the counter's own
-- cycle lands on what the slot already shows. A choice is made the same way: one step before it, then one call of
-- the counter's own handler, which updates the screens, the buttons and the hooks above. Only the player's presses
-- open the menu (the game plays the button animation before the handler); other mods that call the handlers
-- (hotkeys) still cycle.
local Radial = require('radial')
local menuTick -- set by installXXLMenu, run by the menu loop at the end of this file
local VANILLA_XXL = {
    {code = 'USD', sign = '/Game/Art/UI/Textures/T_DollarSign.T_DollarSign', values = {100, 50, 20, 10, 0}},
    {code = 'EUR', sign = '/Game/Art/UI/Textures/T_EuroSign.T_EuroSign', values = {100, 50, 20, 0}},
    {code = 'JPY', sign = '/Game/Art/UI/Textures/T_YenSign.T_YenSign', values = {10000, 5000, 1000, 0}},
    {code = 'GBP', sign = '/Game/Art/UI/Textures/T_PoundSign.T_PoundSign', values = {50, 20, 10, 5, 0}},
}
local ALL_ICON = '/Game/Art/UI/Textures/Objects/T_Object_MoneyStack.T_Object_MoneyStack'
local FACE_UV = {8 / 1024, 6 / 1024, 1017 / 1024, 436 / 1024} -- the face of a bill on its texture (all currencies)

-- what a slot shows: its position in the cycle (0..3 the game's, 4.. ours), its denominations (highest first,
-- 0 = all) and the index of the chosen one
local function slotNow(counter, slot)
    local st, c = xxlActive(counter, slot)
    if st then return {pos = st.pos, ours = c, values = c.xxl, denom = st.denom or 0, st = st} end
    local ext = Foreign.external
    if #ext > 0 then -- a currency of Currency Framework running alone (its index 4 and on)
        xxl.cfIndices(counter, slot)
        local pos = xxl.posOfIndex(arrayAt(counter.CurrencySettingsIndex, slot))
        local e = Foreign.xxl[pos - 3 - #XXL_LIST]
        if e then return {pos = pos, ext = e, values = e.xxl, denom = arrayAt(counter.DenominationSettingIndex, slot) % #e.xxl} end
    end
    local k = arrayAt(counter.CurrencySettingsIndex, slot) % 4
    local values = VANILLA_XXL[k + 1].values
    return {pos = k, values = values, denom = arrayAt(counter.DenominationSettingIndex, slot) % #values}
end

-- one step back, so that the counter's next cycle step lands where the slot is now
local function stepBackCurrency(counter, slot)
    local now = slotNow(counter, slot)
    local st = xxlState(counter, slot)
    if now.ours or #Foreign.external > 0 then -- (with that mod alone our hook decides every position)
        st.pos = (now.pos - 1) % cycleLength()
    else
        unwrap(counter.CurrencySettingsIndex)[slot + 1] = (now.pos + 3) % 4
        st.pos = (now.pos - 1) % cycleLength()
    end
end
local function stepBackDenomination(counter, slot)
    local now = slotNow(counter, slot)
    if now.ext then return end -- that mod steps its own: the menu sets it back (selectDenomination)
    if now.ours then now.st.denom = (now.denom - 1) % #now.values
    else unwrap(counter.DenominationSettingIndex)[slot + 1] = (now.denom - 1) % #now.values end
end

local function selectCurrency(counter, slot, pos)
    if slotNow(counter, slot).pos == pos then return end
    local st = xxlState(counter, slot)
    if pos >= 4 or #Foreign.external > 0 then
        st.pos = (pos - 1) % cycleLength()
    else
        unwrap(counter.CurrencySettingsIndex)[slot + 1] = (pos + 3) % 4
        st.pos = (pos - 1) % cycleLength()
    end
    counter:HandleCurrencySetting(slot)
end
local function selectDenomination(counter, slot, q)
    local now = slotNow(counter, slot)
    if now.denom == q then return end
    if now.ext then -- that mod keeps its step itself: pressed until it shows that one
        for _ = 1, #now.values do
            counter:HandleDenominationSetting(slot, false)
            if slotNow(counter, slot).denom == q then return end
        end
        return
    end
    if now.ours then now.st.denom = (q - 1) % #now.values
    else unwrap(counter.DenominationSettingIndex)[slot + 1] = (q - 1) % #now.values end
    counter:HandleDenominationSetting(slot, false)
end

local menuTex = {}
local function vanillaTexture(path)
    local t = menuTex[path]
    if t == nil then t = loadObject(path) or false; menuTex[path] = t end
    return t or nil
end
-- the bill picture of a denomination: ours from the pack, the game's from its bill material
local function billTexture(code, ours, v, world)
    if ours and not ours.foreign then return texture(ours, ours.code .. '_' .. v .. '.png', world) end
    -- A series has a display label such as 'DKK 1997' and a different gameplay tag ('DKK_1997').
    local key = (ours and ours.tag or PREFIX .. code) .. '.' .. v
    local t = menuTex[key]
    if t == nil then
        t = false
        local row = Vanilla.bill[key]
        -- a note Currency Framework reskins or adds shows its picture (the material that mod gives it)
        local mi = row and not Foreign.byTag[key] and loadObject(row[1])
        if not mi then -- a bill of another mod (New Banknotes: USD 5, EUR 5, 10, 200): the material the game gives it
            for _, rare in ipairs({false, true}) do -- (a collectible-only note of Currency Framework: only rare)
                local ok, m = pcall(function()
                    local fv = StaticFindObject('/Game/Core/Objects/System/FL_Visual.Default__FL_Visual_C')
                    return fv['Get Desired Bill Material'](fv, rare, false, false, -- rare, fake, mark
                        {TagName = FName(key)}, world)
                end)
                if not mi and ok and valid(m) and not m:GetFName():ToString():find('Invalid', 1, true) then mi = m end
            end
        end
        if mi then
            local arr = mi.TextureParameterValues
            for i = 1, count(arr) do
                local e = arr[i]
                local okN, name = pcall(function() return e.ParameterInfo.Name:ToString() end)
                if okN and name == 'Money BaseColor' then t = e.ParameterValue end
            end
        end
        if not t then logOnce('menu-bill-' .. key, 'WARNING XXL menu: no bill picture for ' .. code .. ' ' .. v) end
        menuTex[key] = t
    end
    return t or nil
end
local function currencyLook(pos, world)
    local c = XXL_LIST[pos - 3]
    if c then return c.code, texture(c, c.signFile or (c.code .. '_Sign.png'), world), c end
    local e = Foreign.xxl[pos - 3 - #XXL_LIST]
    if e then return e.label, texture(e, e.signFile, world), e end
    local v = VANILLA_XXL[pos + 1]
    return v.code, vanillaTexture(v.sign), nil
end

-- the wheel's appearance animation speed (config xxlMenuSpeed; 1 as the game, 0.35 s)
local function menuSpeed()
    local v = tonumber(core.xxlMenuSpeed) or 1.5
    return math.max(0.25, math.min(10, v))
end
local function openMenu(want)
    local counter, slot = want.counter, want.slot
    if not valid(counter) then return end
    local world = counter:GetWorld()
    local pc = H.GetPlayerController()
    if want.restore and (want.kind ~= 'currency' or want.restore ~= 0) then
        pcall(selectDenomination, counter, slot, want.restore) -- the press reset (or stepped) the denomination
    end
    local now = slotNow(counter, slot)
    local code, sign, ours = currencyLook(now.pos, world)
    local items, map = {}, {}
    if want.kind == 'currency' then
        for pos = 0, cycleLength() - 1 do
            local label, icon = currencyLook(pos, world)
            items[#items + 1] = {label = label, icon = icon}
            map[#items] = pos
        end
        Radial.open{world = world, pc = pc, title = 'Currency', titleIcon = sign, items = items,
            current = now.pos + 1, hover = now.pos + 1, speed = menuSpeed(),
            onPick = function(i) if valid(counter) then selectCurrency(counter, slot, map[i]) end end}
    else
        local order = {#now.values} -- "all" (the last value, 0) at the top, then highest to lowest
        for q = 1, #now.values - 1 do order[#order + 1] = q end
        local current
        for _, q in ipairs(order) do
            local v = now.values[q]
            local item = {label = v == 0 and 'All' or tostring(v)}
            if v == 0 then item.icon = vanillaTexture(ALL_ICON)
            else item.icon = billTexture(code, ours, v, world); item.uv = FACE_UV end
            items[#items + 1] = item
            map[#items] = q - 1
            if q - 1 == now.denom then current = #items end
        end
        Radial.open{world = world, pc = pc, title = code, titleIcon = sign, items = items,
            current = current, hover = current, speed = menuSpeed(),
            onPick = function(i) if valid(counter) then selectDenomination(counter, slot, map[i]) end end}
    end
end

local function installXXLMenu()
    local T3 = xxl.CLASS
    if not valid(loadClass(T3)) then return end
    if not Radial.setup{log = log, retain = retain, loadClass = loadClass} then return end
    local wanted
    local function pressed(counter, kind, slot)
        local ok, err = pcall(function()
            local now = slotNow(counter, slot)
            if kind == 'currency' then stepBackCurrency(counter, slot) else stepBackDenomination(counter, slot) end
            -- (a denomination press on a currency of Currency Framework alone: it steps itself, set back by the menu)
            wanted = {counter = counter, slot = slot, kind = kind,
                restore = (kind == 'currency' or now.ext) and now.denom or nil}
        end)
        if not ok then logOnce('xxl-menu-press', 'WARNING XXL menu: ' .. tostring(err)) end
    end
    RegisterHook(T3 .. ':PlayButtonPushAnimation', function(ctx, meshParam)
        if Radial.isOpen() then return end
        local counter, mesh = unwrap(ctx), unwrap(meshParam)
        if not valid(mesh) then return end
        local addr = mesh:GetAddress()
        -- the button pressed, on any slot of the counter (xxl.currencyButtonField and the others)
        for slot = 0, xxl.slots(counter) - 1 do
            local m = xxl.part(counter, xxl.currencyButtonField(slot))
            if m and m:GetAddress() == addr then pressed(counter, 'currency', slot); return end
            if slot > 0 then
                m = xxl.part(counter, xxl.denomButtonField(slot))
                if m and m:GetAddress() == addr then pressed(counter, 'denomination', slot); return end
            end
        end
    end)
    RegisterHook(T3 .. ':PushDenominationSettingButton', function(ctx)
        if Radial.isOpen() then return end
        pressed(unwrap(ctx), 'denomination', 0)
    end)
    -- the wheel takes clicks, the gamepad and B / Esc itself (CommonUI); a right click also closes it
    RegisterKeyBind(Key.RIGHT_MOUSE_BUTTON, function() Radial.input('cancel') end)
    RegisterKeyBind(Key.ESCAPE, function() Radial.input('cancel') end)
    -- console (UE4SS or the game's with ConsoleEnablerMod), also for tests: ncmenu hover <n> | pick [n] | cancel
    pcall(function()
        RegisterConsoleCommandHandler('ncmenu', function(full, params)
            local what, n = params and params[1], tonumber(params and params[2])
            if what == 'hover' and n then Radial.hover(n)
            elseif what == 'pick' and n then Radial.pick(n)
            elseif what == 'cancel' then Radial.input('cancel') end
            return true
        end)
    end)
    menuTick = function()
        if wanted and not Radial.isOpen() then
            local w = wanted
            wanted = nil
            local ok, err = pcall(openMenu, w)
            if not ok then log('WARNING XXL menu not opened: ' .. tostring(err)); pcall(Radial.close) end
        end
        Radial.tick()
    end
    log('XXL counter: currency and denomination buttons open a radial menu')
end

-- Scanner result: W_ScanCurrencyIcon.PickColors picks the badge colours of a denomination by a switch
-- over the vanilla ones (unknown: grey with a white border). Our bills get the colours of their pack
-- band: the stripe colour as the background, the band base as the border.
local SCAN_ICON = '/Game/Core/UI/HUD/ScanObjects/W_ScanCurrencyIcon.W_ScanCurrencyIcon_C'
local function installScanColors()
    if not valid(loadClass(SCAN_ICON)) then log('WARNING scanner icon widget not found'); return end
    RegisterHook(SCAN_ICON .. ':PickColors', function(ctx, denomination, bBill, back, borderOut)
        local d = BY_TAG[tagName(denomination) or '']
        local cfg = d and d.cur.cfg
        local stripe = cfg and cfg.tapeColors and cfg.tapeColors[d.n]
        if not stripe then return end
        bBill:set(true)
        back:set(linearColor(stripe))
        borderOut:set(linearColor(cfg.tapeBase or 'F6EDBC'))
    end)
    log('SCANNER badge colours follow the pack bands')
end

-- The counter screen and its denomination button pick the currency picture (CurrencyImg) by a switch
-- over the four vanilla currencies; for an unknown tag the previous picture stays. After the game's
-- SetCurrencySettings / SetCurency with a pack's tag, the picture becomes Textures/<code>_Sign.png.
local SIGN_WIDGETS = {
    {class = '/Game/Core/UI/3D/W_MoneyCounterScreen.W_MoneyCounterScreen_C', fn = 'SetCurrencySettings'},
    {class = '/Game/Core/UI/3D/W_MoneyCounterButton_DenominationSetting.W_MoneyCounterButton_DenominationSetting_C', fn = 'SetCurency'},
}
local function installSignIcons()
    local byCurrencyTag = {}
    for _, c in ipairs(XXL_LIST) do byCurrencyTag[c.tag] = c end
    for _, s in ipairs(SIGN_WIDGETS) do
        if valid(loadClass(s.class)) then
            local short = s.class:match('%.([%w_]+)_C$')
            RegisterHook(s.class .. ':' .. s.fn, function(ctx, tagParam)
                local c = byCurrencyTag[tagName(tagParam) or '']
                if not c then return end
                local ok, err = pcall(showSign, unwrap(ctx), c)
                if ok then logOnce('sign-' .. short .. c.code, 'ICON ' .. short .. ': ' .. c.code .. ' sign shown')
                else logOnce('sign-err-' .. short, 'WARNING ' .. short .. ' sign: ' .. tostring(err)) end
            end)
            log('ICON hook ' .. short .. ':' .. s.fn)
        else
            log('WARNING widget class not found: ' .. s.class)
        end
    end
end

-- ---------------------------------------------------------------- Niagara heaps
-- A heap draws its bills or packs as particles; a particle's denomination is the index of the mesh renderer that
-- draws it (RendererVisibility): its position in GetDenominations, 0-13 the game's, 14 + n - 1 the n-th of the
-- packs. Every renderer costs frame time on every heap whose system has it, used or not (measured 2026-11-17: 24
-- heaps with 14 + 29 renderers 32.2 FPS, with the game's 14 37.0), so NewCurrencyCore_Niagara_P
-- (tools/build_niagara.sh) leaves the game's heap systems alone and brings a pool of copies with empty slots:
-- <System>_NCP<size>n<nn>, renderers cloned from the game's own (they differ only in material and index). Whenever a
-- heap's denominations change (its UpdateDenomination, installHeaps), the core gives it a copy that has exactly
-- them: one already set up for the same denominations (heaps share it), else a free one of the smallest size, whose
-- slots get these indices and materials (the game's from its own system, ours from the packs). A copy is only set
-- up while no heap uses it: its renderers are not changed under a running effect (switching renderers off under
-- one crashed the game). So a heap pays for the denominations it has, fewer than with the game's system.
-- <System>_NCAll (the game's renderers and all of ours) takes the heaps the pool cannot. The dryer (one or two in a
-- world) has all renderers in its own system. Without the pool (older pak) the earlier per-pack variants
-- <System>_NC<CODE> are used the same way, else denominations without a renderer are drawn as a similar vanilla bill
-- (installPileRemap).
local HEAPS = {
    {system = '/Game/Art/FX/NS_MoneyDryer.NS_MoneyDryer', kind = 'bill', owner = 'BP_Dryer_C', cooked = true},
    {system = '/Game/Art/FX/NS_MoneyPacksPile.NS_MoneyPacksPile', kind = 'pack', owner = 'BP_MoneyPackPile_C', variants = true},
    {system = '/Game/Art/FX/NS_MoneyPile.NS_MoneyPile', kind = 'bill', owner = 'BP_MoneyPile_C', variants = true},
}
local POOL_SIZES = {1, 2, 4, 8, 16, 32, 64}
local POOL_FREE_VIS = 60000 -- RendererVisibility of an empty slot (no particle has it)
-- helpers of the heaps' and the dryer's Niagara systems (one local: the main chunk is near Lua's 200)
local NIAG = {SPARE_ALL = {16, 32, 64}} -- SPARE_ALL: empty slots of the <System>_NCAllS<k> copies (build_niagara.sh)
-- the game's index whose look a pool slot gets for a row of a pack not installed: EUR 50, the renderers' template
local UNKNOWN_LOOK = 0
for i, tag in ipairs(Vanilla.billOrder) do if tag == PREFIX .. 'EUR.50' then UNKNOWN_LOOK = i - 1 end end
local covered = {} -- [owner class] = highest renderer index up to which our denominations are drawn
-- [owner class] = {base = the game's system, list = {variant: {system, has = {[index] = true}, n, name}},
--                  pool = {{system, size, slots = {[j] = {renderer, ...}}, key, holders = {[addr] = heap}}},
--                  material = function(index) -> material}
local heapSystems = {}
local function coveredFor(caller)
    local ok, name = pcall(function() return caller:GetClass():GetFName():ToString() end)
    return ok and covered[name] or nil
end

-- Engine-side synchronous load (UKismetSystemLibrary::LoadAsset_Blocking), logged before and after so
-- that a crash while loading an asset is visible in UE4SS.log.
local function loadLogged(path)
    log('LOAD ' .. path .. ' ...')
    local obj = loadPath(path)
    log('LOAD ' .. path .. (valid(obj) and ' ok' or ' FAILED'))
    return valid(obj) and retain(obj) or nil
end
-- a copy that may be missing (not built, or a pack added after the pak was built): no log for those
local function loadOptional(path)
    local obj = loadPath(path)
    return valid(obj) and retain(obj) or nil
end

-- Group the loaded renderers by their owning Niagara system and visibility index.
local function indexRenderers(renderers)
    local systems = {}
    for _, r in ipairs(renderers) do
        if valid(r) then
            local owner = r:GetFullName():match('^%S+ ([^:]+):')
            local visibility = owner and unwrap(r.RendererVisibility)
            if visibility then
                local byIndex = systems[owner] or {}
                systems[owner] = byIndex
                byIndex[visibility] = byIndex[visibility] or {}
                table.insert(byIndex[visibility], r)
            end
        end
    end
    return systems
end

local function renderersOf(system, systems)
    return systems[system:GetFullName():gsub('^%S+ ', '')] or {}
end

-- every material slot of a renderer: a bill renderer has one, a pack renderer two (its mesh has two parts, both
-- with the pack material; with only the first set, the other part stayed EUR 50); true when all hold mat
local function setRendererMaterial(r, mat)
    if not valid(mat) then return false end
    local slots = unwrap(r.OverrideMaterials)
    local okN, num = pcall(function() return slots:GetArrayNum() end)
    num = okN and num or #slots
    local function slotIs(i)
        local m = unwrap(unwrap(slots[i]).ExplicitMat)
        return valid(m) and m:GetAddress() == mat:GetAddress()
    end
    local all = num > 0
    for i = 1, num do -- only existing elements: reading past Num grows the array
        pcall(function() unwrap(slots[i]).ExplicitMat = mat end)
        if not slotIs(i) then -- the element came back as a copy: write it whole
            pcall(function() slots[i] = {ExplicitMat = mat} end)
        end
        all = all and slotIs(i)
    end
    return all
end
-- the material of a renderer's first slot, nil when it has none
function NIAG.material(r)
    local m
    pcall(function() m = unwrap(unwrap(unwrap(r.OverrideMaterials)[1]).ExplicitMat) end)
    return valid(m) and m or nil
end

-- The mesh renderers of a loaded Niagara system by their RendererVisibility now. Another mod may change them after
-- this core has read them: Currency Framework 1.13.1 and later moves its renderers to the rows of its notes in the
-- game's table of bills when it installs, after this core (2026-12-03: read at our start, its notes were looked
-- for at 10001 and on, and were drawn as EUR 50 in heaps and not at all in the dryer).
function NIAG.live(system)
    local byIndex = {}
    if not valid(system) then return byIndex end
    pcall(function()
        local handles = system.EmitterHandles
        for i = 1, handles:GetArrayNum() do
            local e = unwrap(handles[i]).VersionedInstance.Emitter
            if valid(e) then
                for v = 1, e.VersionData:GetArrayNum() do
                    local rs = unwrap(e.VersionData[v]).RendererProperties
                    for j = 1, rs:GetArrayNum() do
                        local r = rs[j]
                        if valid(r) and r:GetClass():GetFName():ToString() == 'NiagaraMeshRendererProperties' then
                            local vis = unwrap(r.RendererVisibility)
                            byIndex[vis] = byIndex[vis] or {}
                            table.insert(byIndex[vis], r)
                        end
                    end
                end
            end
        end
    end)
    return byIndex
end

-- The notes of other mods that a system of the game draws past the rows this core knows (the game's and ours): an
-- index past the table read at start (Currency Framework adds its rows when it installs), or another mod's row in
-- it (New Banknotes), with the material that mod put on that renderer. A renderer with the look of one of the game's
-- notes is a slot that mod keeps free (Currency Framework has a reserve of 64), not a note. Returns
-- {[index] = material}.
function NIAG.others(system, vanillaCount)
    local byIndex = NIAG.live(system)
    local meshes = NIAG.meshLooks(system)
    local gameLook, out = {}, {}
    for vis = 0, vanillaCount - 1 do
        local m = byIndex[vis] and NIAG.material(byIndex[vis][1])
        if m then gameLook[m:GetAddress()] = true end
        if valid(meshes[vis]) then gameLook[meshes[vis]:GetAddress()] = true end
    end
    for vis, list in pairs(byIndex) do
        if vis >= vanillaCount and not BY_VIS[vis] and vis < POOL_FREE_VIS - 1000 then
            local m = NIAG.material(list[1])
            if m and not gameLook[m:GetAddress()] then out[vis] = m end
        end
    end
    for k, m in pairs(meshes) do
        if k >= vanillaCount and not BY_VIS[k] and not out[k] and valid(m) and not gameLook[m:GetAddress()] then out[k] = m end
    end
    return out
end

-- The material of each row a mesh array draws (Currency Framework 1.20 and later: its bill piles have one mesh per row
-- of the game's table, the row's material on the mesh): {[row] = material}, empty for a system without one.
function NIAG.meshLooks(system)
    local looks = {}
    pcall(function()
        local handles = system.EmitterHandles
        for i = 1, handles:GetArrayNum() do
            local e = unwrap(handles[i]).VersionedInstance.Emitter
            if valid(e) and next(looks) == nil then
                for v = 1, e.VersionData:GetArrayNum() do
                    local rs = unwrap(e.VersionData[v]).RendererProperties
                    for j = 1, rs:GetArrayNum() do
                        local r = rs[j]
                        local bound = false
                        pcall(function() bound = r.MeshIndexBinding.DataSetName:ToString() == 'VisibilityTag' end)
                        if bound and next(looks) == nil then
                            for k = 1, r.meshes:GetArrayNum() do
                                pcall(function()
                                    local m = unwrap(unwrap(r.meshes[k]).Mesh.StaticMaterials[1]).MaterialInterface
                                    if valid(m) then looks[k - 1] = m end
                                end)
                            end
                        end
                    end
                end
            end
        end
    end)
    return looks
end

-- The rows of the game's table a system draws: every mesh of a renderer that picks its mesh by the particle's row
-- (a mesh array: Currency Framework 1.20 and later binds MeshIndex to VisibilityTag, one mesh per row with that row's
-- material), else the RendererVisibility of each mesh renderer with a material of its own below the unused ids
-- (10000 and on). Currency Framework's pack template has four renderers without one at 14-17, our first rows.
function NIAG.drawnBy(system)
    local draws, n, meshArray = {}, 0, false
    pcall(function()
        local handles = system.EmitterHandles
        for i = 1, handles:GetArrayNum() do
            local e = unwrap(handles[i]).VersionedInstance.Emitter
            if valid(e) then
                for v = 1, e.VersionData:GetArrayNum() do
                    local rs = unwrap(e.VersionData[v]).RendererProperties
                    for j = 1, rs:GetArrayNum() do
                        local r = rs[j]
                        if valid(r) and r:GetClass():GetFName():ToString() == 'NiagaraMeshRendererProperties' then
                            local meshes, bound = 0, false
                            pcall(function() meshes = r.meshes:GetArrayNum() end)
                            pcall(function() bound = r.MeshIndexBinding.DataSetName:ToString() == 'VisibilityTag' end)
                            if meshes > 1 and bound then
                                for k = 0, meshes - 1 do draws[k] = true end
                                meshArray = true
                            else
                                local vis = unwrap(r.RendererVisibility)
                                if vis < 10000 and NIAG.material(r) then draws[vis] = true end
                            end
                        end
                    end
                end
            end
        end
    end)
    for _ in pairs(draws) do n = n + 1 end
    return draws, n, meshArray
end

-- Another mod's system as the template of a heap class: Currency Framework 1.20 and later selects whole cooked systems
-- at its start (NS_CF_Bill<N>: one mesh per row of the game's table, ours included; NS_CF_Pack<N> and NS_CF_Dryer<N>:
-- a renderer per row of its own) and sets them on the class's Niagara template and on the heaps that have the game's
-- system. Returns that system and the rows it draws; nil while the template has the game's system (or ours, the same
-- name with a suffix). Heaps get ours, with that mod's notes read from its system (NIAG.others), and keep its system
-- only where it draws them better: a mesh array for a heap of NIAG.MESH_ARRAY_ROWS rows and more, a renderer per row for
-- a heap with notes of that mod, when it draws every row of the heap. Measured 2026-12-15, 16 piles of 30 000 bills
-- (PileBench): Currency Framework's mesh array costs about the same for any number of rows (+7.1 ms a frame with 4 rows
-- a pile, +8.1 ms with 72), our pool copies by the rows they have (+2.6 ms with 4, +12.3 ms with 72).
NIAG.TEMPLATE = {BP_MoneyPile_C = 'NS_MoneyPile', BP_MoneyPackPile_C = 'NS_MoneyPacksPile', BP_Dryer_C = 'NS_MoneyDryer'}
NIAG.MESH_ARRAY_ROWS = 40
NIAG.foreignState = {}
function NIAG.foreign(class)
    local original = NIAG.TEMPLATE[class]
    if not original then return nil end
    local st = NIAG.foreignState[class]
    if not st then st = {}; NIAG.foreignState[class] = st end
    if not valid(st.template) then
        local short = class:gsub('_C$', '')
        st.template = StaticFindObject('/Game/Core/Objects/' .. short .. '.' .. class .. ':Niagara_GEN_VARIABLE')
        if not valid(st.template) then return nil end
    end
    local asset = st.template.Asset
    if not valid(asset) then return nil end
    local addr = asset:GetAddress()
    if st.addr ~= addr then
        st.addr = addr
        local name = asset:GetFName():ToString()
        if name == original or name:sub(1, #original + 1) == original .. '_' then
            st.system, st.draws, st.name = nil, nil, nil
        else
            local n
            st.system, st.name = asset, name
            st.draws, n, st.meshArray = NIAG.drawnBy(asset)
            local ours = 0
            for _, d in ipairs(DENOMS) do if st.draws[d.vis] then ours = ours + 1 end end
            st.ours = ours
            log(string.format('HEAP %s: another mod\'s %s is its template (%s), drawing %d rows, %d of our %d', class, name,
                st.meshArray and 'a mesh array' or 'a renderer per row', n, ours, #DENOMS))
        end
        st.changed = true
    end
    return st.system, st.draws
end

-- our materials into the renderers of a system for our denominations (index >= vanillaCount); returns the
-- indices drawn with them, how many, and the highest one up to which all are drawn
local function patchSystem(byIndex, kind, world, vanillaCount)
    local has, n = {}, 0
    for vis, list in pairs(byIndex) do
        local d = BY_VIS[vis]
        if d then
            local mat = ourMaterial(kind, d, 1, world)
            local all = true
            for _, r in ipairs(list) do all = setRendererMaterial(r, mat) and all end
            if all then has[vis] = true; n = n + 1 end
        end
    end
    return has, n, drawnTop(has, vanillaCount)
end

local function patchHeaps(world, vanillaCount)
    -- all systems first: their renderers exist only once they are loaded
    local jobs = {}
    for _, heap in ipairs(HEAPS) do
        local job = {heap = heap, variants = {}, pool = {}}
        local short = heap.system:match('[^.]+$')
        job.base = loadLogged(heap.system)
        if heap.variants then
            for _, size in ipairs(POOL_SIZES) do
                local k = 1
                while k <= 99 do
                    local name = string.format('%s_NCP%dn%02d', short, size, k) -- no "_<digits>" at the end: FName would read it as an instance number
                    local v = loadOptional('/Game/Art/FX/' .. name .. '.' .. name)
                    if not v then break end
                    job.pool[#job.pool + 1] = {system = v, size = size, name = name}
                    k = k + 1
                end
            end
            local names = {}
            if #job.pool == 0 then for _, c in ipairs(CURRENCIES) do names[#names + 1] = short .. '_NC' .. c.code end end
            names[#names + 1] = short .. '_NCAll'
            for _, name in ipairs(names) do
                local v = loadOptional('/Game/Art/FX/' .. name .. '.' .. name)
                if v then job.variants[#job.variants + 1] = {system = v, name = name} end
            end
            -- NCAll with empty slots (<System>_NCAllS<k>): for a heap with notes of other mods that gets no pool copy
            job.spareAll = {}
            for _, k in ipairs(NIAG.SPARE_ALL) do
                local name = short .. '_NCAllS' .. k
                local v = loadOptional('/Game/Art/FX/' .. name .. '.' .. name)
                if v then job.spareAll[#job.spareAll + 1] = {system = v, size = k, name = name} end
            end
        end
        -- the dryer's copies with empty slots (loaded below, once it is known that they are needed)
        job.spare = {}
        jobs[#jobs + 1] = job
    end
    local renderers = indexRenderers(FindAllOf('NiagaraMeshRendererProperties') or {})
    for _, job in ipairs(jobs) do
        local heap = job.heap
        local ok, err = pcall(function()
            local first = ORDERED_VIS[1] or vanillaCount -- the lowest row of ours
            local top, list = first - 1, {}
            local systems = {}
            if valid(job.base) then systems[1] = {system = job.base, name = heap.system:match('[^.]+$')} end
            for _, v in ipairs(job.variants) do systems[#systems + 1] = v end
            local baseRaw = valid(job.base) and renderersOf(job.base, renderers) or {}
            -- The dryer's system is ours (NewCurrencyCore_Niagara_P) when it has a renderer for each of our rows. Another
            -- mod's copy can win over ours (Currency Framework 1.13 ships its NS_MoneyDryer in a pak of a higher priority,
            -- New Banknotes another): it is left as it is (rebasing it would move that mod's renderers onto our rows), and
            -- the dryers get our copy with empty slots, where that mod's notes are drawn as well (2026-12-02).
            local baseOurs = 0
            for _, d in ipairs(DENOMS) do if baseRaw[d.bakedVis or d.vis] then baseOurs = baseOurs + 1 end end
            local baseForeign = heap.cooked and valid(job.base) and baseOurs < #DENOMS
            local baseRenderers = baseRaw
            if heap.cooked and not baseForeign then baseRenderers = TABLE.rebase(baseRaw) end
            for _, s in ipairs(systems) do
                local byIndex = s.system == job.base and baseRenderers or TABLE.rebase(renderersOf(s.system, renderers))
                local has, n, t = patchSystem(byIndex, heap.kind, world, first)
                if n > 0 then list[#list + 1] = {system = s.system, has = has, n = n, name = s.name} end
                top = math.max(top, t)
            end
            -- the pool: its slots, and the game's material of each of the game's denominations from its own system
            local pool, gameMat = {}, {}
            for vis = 0, math.max(vanillaCount, TABLE.n or 0) - 1 do -- the game's rows (and another mod's), not ours
                local r = not BY_VIS[vis] and baseRenderers[vis] and baseRenderers[vis][1]
                if r then pcall(function() gameMat[vis] = unwrap(unwrap(unwrap(r.OverrideMaterials)[1]).ExplicitMat) end) end
            end
            for _, p in ipairs(job.pool) do
                local byIndex = renderersOf(p.system, renderers)
                local slots = {}
                for j = 1, p.size do slots[j] = byIndex[POOL_FREE_VIS + j - 1] end
                if #slots == p.size then
                    pool[#pool + 1] = {system = p.system, size = p.size, slots = slots, holders = {}, name = p.name}
                end
            end
            -- the dryer's copies with empty slots: for Currency Framework's notes hosted here, or for those of a mod whose
            -- own system won over ours or is set on the dryers later (their renderers are read from it when a dryer
            -- first needs the copy). Loaded always: Currency Framework 1.20 sets its system on the dryers after start.
            local copies = {}
            if heap.cooked then
                local short = heap.system:match('[^.]+$')
                for _, k in ipairs({16, 32, 64, 128}) do
                    local name = short .. '_NCS' .. k
                    local v = loadOptional('/Game/Art/FX/' .. name .. '.' .. name)
                    if v then job.spare[#job.spare + 1] = {system = v, size = k, name = name} end
                end
                if #job.spare > 0 then renderers = indexRenderers(FindAllOf('NiagaraMeshRendererProperties') or {}) end
                for _, s in ipairs(job.spare) do
                    local byIndex = TABLE.rebase(renderersOf(s.system, renderers))
                    patchSystem(byIndex, heap.kind, world, first)
                    local slots = {}
                    for j = 1, s.size do slots[j] = byIndex[POOL_FREE_VIS + j - 1] end
                    if #slots == s.size then copies[#copies + 1] = {system = s.system, size = s.size, slots = slots, byIndex = byIndex, name = s.name} end
                end
                if #copies > 0 then
                    heapSystems[heap.owner] = {spare = copies, baseSystem = job.base, baseForeign = baseForeign}
                    top = MAX_VIS -- the copies draw every one of ours
                end
            end
            if heap.variants then
                local kind, w, base = heap.kind, world, job.base
                -- NCAll with empty slots: our materials on its renderers of ours, its slots
                local spareAll = {}
                for _, s in ipairs(job.spareAll or {}) do
                    local byIndex = TABLE.rebase(renderersOf(s.system, renderers))
                    patchSystem(byIndex, heap.kind, world, first)
                    local slots = {}
                    for j = 1, s.size do slots[j] = byIndex[POOL_FREE_VIS + j - 1] end
                    if #slots == s.size then spareAll[#spareAll + 1] = {system = s.system, size = s.size, slots = slots, name = s.name} end
                end
                -- notes of other mods in the game's system (NIAG.others), and in another mod's system set as the
                -- template (NIAG.foreign), read when first asked and again (at most every 2 s) when an index is not
                -- found: that mod may set its renderers up after this core
                local looks, readAt, owner = {}, nil, heap.owner
                local function others(index)
                    if index ~= nil and valid(looks[index]) then return looks[index] end
                    if not readAt or os.clock() - readAt > 2 then
                        readAt = os.clock(); looks = NIAG.others(base, vanillaCount)
                        local lib = NIAG.foreign(owner)
                        if lib then
                            for vis, m in pairs(NIAG.others(lib, vanillaCount)) do if looks[vis] == nil then looks[vis] = m end end
                        end
                    end
                    if index == nil then return looks end
                    return looks[index]
                end
                local material = function(index, heapWorld)
                    local d = BY_VIS[index]
                    if d then return ourMaterial(kind, d, 1, valid(heapWorld) and heapWorld or w) end
                    -- a note of Currency Framework (its own, or one of the game's it reskins): the material it gives,
                    -- asked with the heap's world (w is the world of the start, gone once a save is loaded: FL_Visual
                    -- read it and the game crashed, 2026-12-01)
                    local f = Foreign.byVis[index]
                    if f then return Foreign.material(kind, f, heapWorld) or gameMat[index] or gameMat[UNKNOWN_LOOK] end
                    -- another mod's note past the table (Currency Framework running alone: at its rows since 1.13.1, at
                    -- 10001 and on before): the material it put on the renderer of that index in the game's system now
                    if not gameMat[index] then
                        local m = others(index)
                        if m then return m end
                    end
                    -- not ours: the game's look (or another mod's) from its system; a row of a pack not installed (its
                    -- bills left in a save): the look of the renderers' template
                    return gameMat[index] or gameMat[UNKNOWN_LOOK]
                end
                heapSystems[heap.owner] = {base = base, list = list, pool = pool, material = material, kind = kind,
                    spareAll = spareAll, others = others, gameMat = gameMat, vanillaCount = vanillaCount}
                if #pool > 0 then top = MAX_VIS end -- the pool draws every denomination
            end
            covered[heap.owner] = top
            local drawn = 0
            for _, vis in ipairs(ORDERED_VIS) do if vis <= top then drawn = drawn + 1 end end
            local names = {}
            for _, e in ipairs(list) do names[#names + 1] = e.name .. ' ' .. e.n end
            local sa = heap.variants and heapSystems[heap.owner] and heapSystems[heap.owner].spareAll or {}
            if #sa > 0 then names[#names + 1] = 'for notes of other mods ' .. sa[1].name .. '..' .. sa[#sa].size end
            if #copies > 0 then
                names[#names + 1] = 'copies with empty slots ' .. copies[1].name .. '..' .. copies[#copies].size
                    .. (baseForeign and (' (the game\'s ' .. heap.system:match('[^.]+$') .. ' is another mod\'s, ' .. baseOurs
                        .. ' of ours in it)') or '')
            end
            local sizes = {}
            for _, p in ipairs(pool) do sizes[p.size] = (sizes[p.size] or 0) + 1 end
            local poolText = {}
            for _, size in ipairs(POOL_SIZES) do if sizes[size] then poolText[#poolText + 1] = sizes[size] .. 'x' .. size end end
            log(string.format('HEAP %s: %d of %d denominations drawn with their own %ss (%s%s)', heap.system:match('[^.]+$'),
                drawn, #DENOMS, heap.kind, #poolText > 0 and ('pool ' .. table.concat(poolText, ' ') .. '; ') or '',
                #names > 0 and table.concat(names, ', ') or 'no spare renderers'))
            if #list == 0 and #pool == 0 and #copies == 0 then error('no spare renderers: is NewCurrencyCore_Niagara_P.pak in Content/Paks/~mods?') end
        end)
        if not ok then log('WARNING heap ' .. heap.system:match('[^.]+$') .. ' draws look-alike bills: ' .. tostring(err)) end
    end
end

-- a pool copy for these denominations (sorted indices, key their text): one set up for them already, else a free
-- one of the smallest size that fits, set up now; nil when none is left
local function poolFor(hs, heap, indices, key)
    local addr = heap:GetAddress()
    for _, p in ipairs(hs.pool) do
        if p.key == key then p.holders[addr] = heap; return p end
    end
    local best
    for _, p in ipairs(hs.pool) do
        if p.size >= #indices and (not best or p.size < best.size) then
            -- free: no heap holds it any more (a holder may be gone, or have another system by now)
            local free = true
            for a, h in pairs(p.holders) do
                local holds = false
                pcall(function() holds = valid(h) and h.Niagara:GetAsset():GetAddress() == p.system:GetAddress() end)
                if holds then free = false else p.holders[a] = nil end
            end
            if free then best = p end
        end
    end
    if not best then return nil end
    local heapWorld = heap:GetWorld()
    for j = 1, best.size do
        local index = indices[j]
        local mat = index and hs.material(index, heapWorld)
        for _, r in ipairs(best.slots[j]) do
            r.RendererVisibility = index or (POOL_FREE_VIS + j - 1)
            if mat then setRendererMaterial(r, mat) end
        end
    end
    best.key = key
    best.holders[addr] = heap
    return best
end

-- without the pool: the system a heap of this class should have for these of our denominations (indices >= the
-- game's count): the game's own for none, else the smallest variant that draws them all (else the one that draws most)
local function systemFor(owner, ours)
    local hs = heapSystems[owner]
    if not hs then return nil end
    if #ours == 0 then return hs.base end
    local best, most, mostN
    for _, e in ipairs(hs.list) do
        local c = 0
        for _, i in ipairs(ours) do if e.has[i] then c = c + 1 end end
        if c == #ours and (not best or e.n < best.n) then best = e end
        if not mostN or c > mostN then most, mostN = e, c end
    end
    return (best or most or {}).system
end

-- A heap with notes of other mods (indices neither the game's system nor NCAll draws: Currency Framework's, New
-- Banknotes' rows) that gets no pool copy (all taken, or more denominations than the largest has): NCAll with empty
-- slots (<System>_NCAllS<k>), shared by all such heaps. A copy's slots get every such note known (the heap's own
-- first) while no heap runs it (its renderers are never changed under a running effect, see the pool above). A heap
-- bringing a note the copy in use lacks gets another free copy filled anew (the others are known by then: those mods
-- install before a save is loaded); none free: it gets the copy in use, without that note. nil when there is no such
-- copy (the heap then gets NCAll and those notes are not drawn).
NIAG.spareAllState = {}
function NIAG.spareAllFree(c)
    for a, h in pairs(c.holders) do
        local holds = false
        pcall(function() holds = valid(h) and h.Niagara:GetAsset():GetAddress() == c.system:GetAddress() end)
        if holds then return false end
        c.holders[a] = nil
    end
    return true
end
function NIAG.spareAllFor(owner, hs, needed, heap)
    if #(hs.spareAll or {}) == 0 then return nil end
    local st = NIAG.spareAllState[owner]
    if st then
        local missing = false
        for _, v in ipairs(needed) do if not st.placed[v] then missing = true end end
        if not missing then st.copy.holders[heap:GetAddress()] = heap; return st.copy.system end
    end
    local heapWorld = heap:GetWorld()
    local looks, order = {}, {}
    local function add(vis)
        if looks[vis] == nil and not BY_VIS[vis] and vis >= hs.vanillaCount then
            looks[vis] = hs.material(vis, heapWorld) or false; order[#order + 1] = vis
        end
    end
    for _, v in ipairs(needed) do add(v) end -- this heap's first: they are drawn for sure
    local rest = {}
    for vis in pairs(hs.gameMat) do rest[#rest + 1] = vis end
    for vis in pairs(hs.others(nil)) do rest[#rest + 1] = vis end
    for vis in pairs(Foreign.byVis) do rest[#rest + 1] = vis end
    table.sort(rest)
    for _, vis in ipairs(rest) do add(vis) end
    local copy
    for _, c in ipairs(hs.spareAll) do
        c.holders = c.holders or {}
        if not copy and c.size >= #order and c ~= (st and st.copy) and NIAG.spareAllFree(c) then copy = c end
    end
    if not copy then -- none fits all: the largest free one
        for i = #hs.spareAll, 1, -1 do
            local c = hs.spareAll[i]
            if not copy and c ~= (st and st.copy) and NIAG.spareAllFree(c) then copy = c end
        end
    end
    if not copy then
        if st then
            logOnce('spare-all-' .. owner, 'HEAP no free copy with empty slots for a note of another mod: not drawn in a heap')
            st.copy.holders[heap:GetAddress()] = heap
            return st.copy.system
        end
        return nil
    end
    local placed = {}
    for j = 1, copy.size do
        local vis = order[j]
        local m = vis and looks[vis]
        for _, r in ipairs(copy.slots[j]) do
            r.RendererVisibility = vis or (POOL_FREE_VIS + j - 1)
            if m then setRendererMaterial(r, m) end
        end
        if vis then placed[vis] = true end
    end
    copy.holders[heap:GetAddress()] = heap
    NIAG.spareAllState[owner] = {copy = copy, placed = placed}
    local shown = {}
    for i = 1, math.min(#order, copy.size, 12) do shown[#shown + 1] = tostring(order[i]) end
    log(string.format('HEAP %s draws %d notes of other mods in its empty slots (rows %s%s)%s', copy.name,
        math.min(#order, copy.size), table.concat(shown, ' '), math.min(#order, copy.size) > #shown and ' ...' or '',
        #order > copy.size and (', ' .. (#order - copy.size) .. ' more are not drawn') or ''))
    return copy.system
end

-- A pack pile's list of denominations (its 'denomination' aggregation: of every pack, the denomination of its last
-- bill, the pack's own 'denomination_last') keeps packs taken out of the pile; it is saved with the game. Checked
-- 2026-11-18 in a copy of a save: a pile of 85 RUB 1000 packs listed 118 (85 RUB 1000, then 30 RUB 5000 and 3 RUB
-- 1000 taken out long before), so the heap still drew RUB 5000 packs; 14 of 23 pack piles listed more packs than
-- they had (piles of bills were right). When the list and the pile disagree, the heap's array is made from the
-- packs themselves; the game's list is left as it is.
local PILE_SKIP = 2  -- the game draws every 2nd pack of a pile (SkipElementsInlineInt32 in UpdateDenomination)
local heapRemap      -- set by installPileRemap: (heap, index) -> the index drawn by a heap without our renderers
local packDen, packDenCount = {}, 0 -- [pack state id] = tag of the denomination of its last bill, or false
-- the bank keeps a state in one of three maps (2026-11-24: packs of a pile just poured out of an order were not in
-- StoredStates; read there only, a pile of seven BYN denominations was drawn as two of them, its packs not found
-- being left out of its array)
local BANK_MAPS = {'StoredStates', 'SerializedStates', 'ReserveStates'}
-- the denomination tag of a pack's last bill, false when the state has none, nil when the bank has no state for it
local function packDenomination(bank, g)
    local key = string.format('%x:%x:%x:%x', g.A, g.B, g.C, g.D)
    local v = packDen[key]
    if v ~= nil then return v end
    local id, st = {A = g.A, B = g.B, C = g.C, D = g.D}, nil
    for _, field in ipairs(BANK_MAPS) do
        local okF, found = pcall(function() return unwrap(bank[field]:Find(id)) end)
        if okF and found then st = found; break end
    end
    if not st then return nil end -- not in the bank (yet): asked again next time
    utils = utils or StaticFindObject('/Script/CashCleanerSim.Default__InteractiveObjectUtils')
    v = false
    local data = {}
    if utils:FindTypedObjectData_Composition(data, st.Data) then
        for k, r in pairs(data.Aggregations or {}) do
            if unwrap(k):ToString() == 'denomination_last' then
                local ordered = unwrap(unwrap(r).OrderedList)
                if count(ordered) > 0 then v = tagName(ordered[1]) or false end
            end
        end
    end
    if packDenCount > 200000 then packDen, packDenCount = {}, 0 end
    packDen[key], packDenCount = v, packDenCount + 1
    return v
end
-- nil while the game's list has as many entries as the pile has packs; else the array to draw (every 2nd pack, as
-- the game does), the number of packs and the length of the list. (The game does take packs out of the list when a
-- pickup takes them from the pile, checked in the same copy; how the extra entries came is not known, so which of
-- them are stale cannot be told from the list: the packs are read, each pack once, see packDenomination.)
local function packPileValues(heap, tagIndex, den)
    local comp = heap.CompositionObject
    local ids = comp.InnerStates
    local n = count(ids)
    local res = unwrap(comp.InnerStatesTagAggregationResults:Find(den))
    local listed = res and count(res.OrderedList) or n
    if listed == n then return nil end
    local bank = service('InteractiveObjectBank', heap:GetWorld())
    if not valid(bank) then return nil end
    local out = {}
    for i = 1, n, PILE_SKIP do
        local tag = packDenomination(bank, unwrap(ids[i]))
        -- a pack not found in the bank: an array from the others would leave its denomination out of the heap
        -- (more of a heap gone than the stale entries of the game's list draw): the game's array stays
        if tag == nil then return nil end
        local index = tag and tagIndex[tag]
        if index then out[#out + 1] = heapRemap and heapRemap(heap, index) or index end
    end
    if #out == 0 then return nil end -- nothing read: the game's array stays
    return out, n, listed
end

-- After a heap's UpdateDenomination (it fills the heap's 'denomination' array whenever bills or packs come or go):
--   - a pack pile whose list in the game still has packs taken out gets its array from its packs (packPileValues);
--   - the heap gets the system for its denominations (a pool copy, see above); changing it restarts the effect;
--   - with restart (config heapRestart), a heap whose set of denominations changed is restarted as at load:
--     particles already drawn keep their look, and the game restarts a heap's effect only when the heap is made
--     or loaded. More or fewer of the denominations it has change nothing.
local function installHeaps(restart, vanillaCount)
    local NAL = StaticFindObject('/Script/Niagara.Default__NiagaraDataInterfaceArrayFunctionLibrary')
    if not valid(NAL) then log('WARNING Niagara array library not found: heaps keep their system'); return end
    local DEN = FName('denomination')
    local sets = {} -- [heap address] = its denominations as text
    local tagIndex = {} -- denomination tag -> index in the game's table of bills (what heaps draw)
    for i, tag in ipairs(Vanilla.billOrder) do tagIndex[tag] = i - 1 end
    for tag, at in pairs(TABLE.byTag or {}) do tagIndex[tag] = at end
    for _, d in ipairs(DENOMS) do tagIndex[d.tag] = d.vis end
    for _, f in ipairs(Foreign.notes) do if f.vis then tagIndex[f.tag] = f.vis end end
    local fixes, slowFixes = 0, 0
    local logged = 0
    -- every system change of a heap is logged (up to 300 a session): where the heap is and how big, for heaps
    -- reported drawn wrongly (2026-11-18: a pile of 19 433 bills of the game's money stayed invisible until picked up)
    local function note(msg)
        logged = logged + 1
        if logged <= 300 then log(msg) end
    end
    local function where(heap)
        local ok, text = pcall(function()
            local l = heap:K2_GetActorLocation()
            return string.format('at %.0f,%.0f,%.0f, %d states', l.X, l.Y, l.Z, heap.CompositionObject.InnerStates:GetArrayNum())
        end)
        return ok and text or '?'
    end
    local function onUpdate(ctx)
        local heap = unwrap(ctx)
        local ok, err = pcall(function()
            local fx = heap.Niagara
            if not valid(fx) then return end
            local class = heap:GetClass():GetFName():ToString()
            local arr = NAL:GetNiagaraArrayInt32(fx, DEN)
            -- values copied into a Lua table: the array UE4SS returns refers to engine memory, which SetAsset below
            -- resets (given back after it, it put zeros in the heap: particles of no slot, an invisible heap)
            local values = {}
            for i = 1, count(arr) do
                local v = arr[i]
                if type(v) ~= 'number' then v = v:get() end
                values[i] = v
            end
            if class == 'BP_MoneyPackPile_C' then
                local t0 = os.clock()
                local okF, fixed, n, listed = pcall(packPileValues, heap, tagIndex, DEN)
                if not okF then
                    logOnce('pile-list', 'WARNING pack pile list not checked: ' .. tostring(fixed))
                elseif fixed then
                    values = fixed
                    NAL:SetNiagaraArrayInt32(fx, DEN, values)
                    fixes = fixes + 1
                    local slow = os.clock() - t0 > 0.02
                    if slow then slowFixes = slowFixes + 1 end
                    if fixes <= 5 or (slow and slowFixes <= 10) then
                        log(string.format('HEAP a pile of %d packs is listed by the game as %d (packs taken out stay in'
                            .. ' its list): drawn from its packs (%.1f ms)', n, listed, (os.clock() - t0) * 1000))
                    end
                end
            end
            local seen, list, ours = {}, {}, {}
            for _, v in ipairs(values) do
                if not seen[v] then
                    seen[v] = true
                    list[#list + 1] = v
                    if BY_VIS[v] then ours[#ours + 1] = v end
                end
            end
            table.sort(list)
            table.sort(ours)
            local key = table.concat(list, ',')
            local addr = heap:GetAddress()
            local prev = sets[addr]
            sets[addr] = key
            local hs = heapSystems[class]
            local want
            local lib, draws = NIAG.foreign(class)
            if lib and #list > 0 then
                local all, theirs = true, false
                for _, v in ipairs(list) do
                    if not draws[v] then all = false; break end
                    if v >= vanillaCount and not BY_VIS[v] then theirs = true end
                end
                local meshArray = NIAG.foreignState[class].meshArray
                if all and (meshArray and #list >= NIAG.MESH_ARRAY_ROWS or not meshArray and theirs) then want = lib end
            end
            if want then
                -- another mod's system draws this heap better (NIAG.foreign): the heap keeps it, or gets it back
            elseif hs and #hs.pool > 0 then
                if #list == 0 then return end -- empty: it keeps what it has
                local cur = fx:GetAsset()
                for _, p in ipairs(hs.pool) do
                    if p.key == key and valid(cur) and cur:GetAddress() == p.system:GetAddress() then
                        p.holders[addr] = heap
                        return -- it already has the copy for its denominations
                    end
                end
                local p = poolFor(hs, heap, list, key)
                if p then
                    want = p.system
                else
                    -- no pool copy: NCAll, with empty slots when the heap has notes of other mods
                    local needed = {}
                    for _, v in ipairs(list) do if not BY_VIS[v] and v >= vanillaCount then needed[#needed + 1] = v end end
                    want = #needed > 0 and NIAG.spareAllFor(class, hs, needed, heap) or systemFor(class, ours)
                end
            else
                want = systemFor(class, ours)
            end
            local cur = fx:GetAsset()
            if valid(want) and not (valid(cur) and cur:GetAddress() == want:GetAddress()) then
                -- the effect restarts with the new system's own values: the heap's are given to it again (its
                -- denomination array, which SetAsset resets to the asset's, its size, wetness, dirt..., its marks)
                fx:SetAsset(want, false)
                NAL:SetNiagaraArrayInt32(fx, DEN, values)
                local okB, back = pcall(function()
                    local b = NAL:GetNiagaraArrayInt32(fx, DEN)
                    local v = b[#values]
                    if type(v) ~= 'number' then v = v:get() end
                    return v
                end)
                if #values > 0 and (not okB or back ~= values[#values]) then
                    logOnce('heap-array', 'WARNING a heap did not get its denominations back after a system change: ' .. tostring(back))
                end
                pcall(function()
                    local r = heap.SphereRadius
                    heap.SphereRadius = r + 1 -- SetSphereRadius does nothing for the radius it already has
                    heap:SetSphereRadius(r)
                end)
                pcall(function() heap:UpdateModifiers() end)
                pcall(function() heap['Update Mark Parameters of Material instances'](heap, heap.CompositionObject, FName('mark')) end)
                note('HEAP ' .. class .. ' ' .. where(heap) .. ' (' .. key .. ') now drawn by ' .. want:GetFName():ToString()
                    .. ' (was ' .. (valid(cur) and cur:GetFName():ToString() or 'none') .. ')')
            elseif restart and prev ~= nil and prev ~= key then
                fx:ReinitializeSystem()
                note('HEAP ' .. class .. ' ' .. where(heap) .. ' redrawn: its denominations changed (' .. prev .. ' to ' .. key .. ')')
            end
        end)
        if not ok then logOnce('heap-update-err', 'WARNING heap update: ' .. tostring(err)) end
    end
    -- Big piles of bills (config heapBigPile bills and more). Their whole array costs about 1 ms per 1000 bills drawn
    -- (UE4SS copies it element by element; a pile of bills draws every 4th bill), and a pile taking in a stream of
    -- bills updates several times a second, every frame without the Performance part (its pileTickInterval).
    -- Measured 2026-12-08: a pile of 37 000-39 000 bills fed 100 bills a second, 7 updates a second of 8-12 ms each;
    -- a player measured 14 ms, 45 times a second with a pile of 62 000. Such a pile is read at most every heapBigEvery
    -- seconds, and at once when its number of bills changed by more than 5% since the last read; an update skipped
    -- meanwhile is read by the core's loop when that time is over. So a new denomination of a big pile is drawn up to
    -- that many seconds late. (os.clock: the time since the game started, on Windows.)
    local bigPile, bigEvery = tonumber(core.heapBigPile) or 2000, tonumber(core.heapBigEvery) or 2
    local looked, waiting = {}, {} -- [heap address] = {at, n} of its last read; = the heap, while an update waits
    local function skipBig(heap)
        if bigPile <= 0 or bigEvery <= 0 then return false end
        local n = heap.CompositionObject.InnerStates:GetArrayNum()
        if n < bigPile then return false end
        local addr, now = heap:GetAddress(), os.clock()
        local last = looked[addr]
        if last and now - last.at < bigEvery and math.abs(n - last.n) <= last.n * 0.05 then
            waiting[addr] = heap
            logOnce('heap-big', string.format('HEAP a pile of %d bills is read at most every %s s while it changes'
                .. ' (heapBigPile, heapBigEvery)', n, bigEvery))
            return true
        end
        looked[addr] = {at = now, n = n}
        waiting[addr] = nil
        return false
    end
    local function onPileUpdate(ctx)
        local okS, skip = pcall(skipBig, unwrap(ctx))
        if okS and skip then return end
        onUpdate(ctx)
    end
    every(500, 'heap-big', function()
        if next(waiting) == nil then return end
        local now = os.clock()
        for addr, heap in pairs(waiting) do
            local last = looked[addr]
            if not last or now - last.at >= bigEvery then
                waiting[addr] = nil
                if valid(heap) then
                    local okN, n = pcall(function() return heap.CompositionObject.InnerStates:GetArrayNum() end)
                    looked[addr] = {at = now, n = okN and n or 0}
                    onUpdate(heap)
                end
            end
        end
    end)
    local n = 0
    for _, class in ipairs({'BP_MoneyPackPile', 'BP_MoneyPile'}) do
        local path = '/Game/Core/Objects/' .. class .. '.' .. class .. '_C'
        if valid(loadClass(path)) then
            -- piles of packs are not delayed: the game writes their stale list again on every update, and the array
            -- drawn from their packs (packPileValues) has to be put back each time
            RegisterHook(path .. ':UpdateDenomination', class == 'BP_MoneyPile' and onPileUpdate or onUpdate)
            n = n + 1
        end
    end
    log('HEAP ' .. n .. ' heap classes get the system for their denominations' .. (restart and ' and are redrawn when they change' or ''))
    -- The dryer draws the notes of other mods with a copy of its system that has empty slots: Currency Framework's
    -- notes hosted here (foreign.lua), and, when another mod's NS_MoneyDryer won over ours, the notes that system draws
    -- and ours does not (Currency Framework running alone: at the rows it adds to the table since 1.13.1, at 10001 and
    -- on before; New Banknotes its own rows), with the materials that mod put on its renderers. Those are read from
    -- that system when a dryer is set up (Initialize, BeginPlay), before it blows and sets the effect's values: the
    -- other mods install after this core and may move their renderers then (NIAG.others). The smallest copy that fits
    -- them is filled, and filled again when a later dryer finds another set. Without such notes the dryers keep the
    -- plain system (empty slots cost frame time).
    local dryer = heapSystems.BP_Dryer_C or {}
    local spare = dryer.spare or {}
    if #spare > 0 then
        -- a copy is filled once, before a dryer runs it (never under a running effect): another set of notes found
        -- by a later dryer (a mod that set its renderers up late) gets a copy not filled yet, if any is left
        local chosen, chosenKey, filled = nil, nil, {}
        local function prepare(world)
            -- another mod's system set on the dryers (NIAG.foreign): kept when it draws all of ours, else its notes are
            -- drawn with our copy as those of another mod's NS_MoneyDryer are
            local lib, draws = NIAG.foreign('BP_Dryer_C')
            if lib then
                local all = true
                for _, d in ipairs(DENOMS) do if not draws[d.vis] then all = false; break end end
                if all then return lib end
            end
            local full = spare[#spare].byIndex
            local others, seen = {}, {} -- {vis, note (Currency Framework's, hosted) or mat (of the other system's renderer)}
            for _, f in ipairs(Foreign.notes) do if f.vis then others[#others + 1] = {vis = f.vis, note = f}; seen[f.vis] = true end end
            if dryer.baseForeign then
                for vis, m in pairs(NIAG.others(dryer.baseSystem, vanillaCount or 14)) do
                    -- (with Currency Framework hosted here its notes have rows in the table: no particle has 10001 and on)
                    local unused = #Foreign.notes > 0 and vis > 10000
                    if not Foreign.byVis[vis] and not full[vis] and not unused then others[#others + 1] = {vis = vis, mat = m}; seen[vis] = true end
                end
            end
            if lib then
                for vis, m in pairs(NIAG.others(lib, vanillaCount or 14)) do
                    if not seen[vis] and not Foreign.byVis[vis] and not full[vis] then others[#others + 1] = {vis = vis, mat = m}; seen[vis] = true end
                end
            end
            -- nothing of another mod to draw: the plain system (ours), which the dryers have unless that mod's is set
            if #others == 0 and not dryer.baseForeign then return lib and dryer.baseSystem or nil end
            table.sort(others, function(a, b) return a.vis < b.vis end)
            for _, o in ipairs(others) do
                if o.note then
                    o.mat = Foreign.material('bill', o.note, world)
                    if not o.mat then return chosen end -- that mod has not installed yet: asked again by the next dryer
                end
            end
            local parts = {}
            for _, o in ipairs(others) do parts[#parts + 1] = o.vis .. ':' .. string.format('%x', o.mat:GetAddress()) end
            local key = table.concat(parts, ',')
            if chosenKey == key then return chosen end
            local lacking = 0
            for _, o in ipairs(others) do if not full[o.vis] then lacking = lacking + 1 end end
            local copy
            for _, c in ipairs(spare) do if not copy and c.size >= lacking and not filled[c] then copy = c end end
            for i = #spare, 1, -1 do if not copy and not filled[spare[i]] then copy = spare[i] end end
            if not copy then return chosen end -- all filled already: the dryers keep what they have
            local j, placed, fromNotes, fromSystem = 0, 0, 0, 0
            for _, o in ipairs(others) do
                local own = copy.byIndex[o.vis] -- a note of the game's that Currency Framework reskins: its own renderer
                local done = false
                if own then
                    for _, r in ipairs(own) do setRendererMaterial(r, o.mat) end
                    done = true
                elseif j < copy.size then
                    j = j + 1
                    for _, r in ipairs(copy.slots[j]) do r.RendererVisibility = o.vis; setRendererMaterial(r, o.mat) end
                    done = true
                end
                if done then
                    placed = placed + 1
                    if o.note then fromNotes = fromNotes + 1 else fromSystem = fromSystem + 1 end
                end
            end
            chosen, chosenKey, filled[copy] = copy.system, key, true
            local shown = {}
            for _, o in ipairs(others) do if #shown < 12 then shown[#shown + 1] = tostring(o.vis) end end
            log(string.format('HEAP the dryer draws %d of %d notes of other mods with %s (%d of Currency Framework hosted '
                .. 'here, %d from %s%s)', placed, #others, copy.name, fromNotes, fromSystem,
                dryer.baseForeign and 'the other mod\'s NS_MoneyDryer' or lib and ('the other mod\'s ' .. lib:GetFName():ToString())
                    or 'no other system',
                #shown > 0 and ('; rows ' .. table.concat(shown, ' ') .. (#others > #shown and ' ...' or '')) or ''))
            return chosen
        end
        local function swap(ctx)
            local ok, err = pcall(function()
                local dryer = unwrap(ctx)
                local fx = valid(dryer) and dryer.Niagara
                if not valid(fx) then return end
                local system = prepare(dryer:GetWorld())
                local cur = fx:GetAsset()
                if system and not (valid(cur) and cur:GetAddress() == system:GetAddress()) then fx:SetAsset(system, false) end
            end)
            if not ok then logOnce('dryer-swap', 'WARNING dryer system not changed: ' .. tostring(err)) end
        end
        local path = '/Game/Core/Objects/BP_Dryer.BP_Dryer_C'
        if valid(loadClass(path)) then
            RegisterHook(path .. ':Initialize', swap)
            RegisterHook(path .. ':ReceiveBeginPlay', swap)
        end
        NIAG.swapDryer = swap
    end
    -- Currency Framework 1.20 and later sets its systems on the templates, and on the heaps and dryers that have the
    -- game's system, once it has started (after this core, after a save is loaded). When a template gets another mod's
    -- system (or the game's back), the heaps and dryers there now are looked at again; later ones get theirs from
    -- their own update or set-up.
    every(2000, 'heap-foreign', function()
        for class in pairs(NIAG.TEMPLATE) do
            local okF = pcall(NIAG.foreign, class)
            local st = NIAG.foreignState[class]
            if okF and st and st.changed then
                st.changed = false
                if st.system or st.wasForeign then
                    local n = 0
                    for _, a in ipairs(FindAllOf(class) or {}) do
                        if valid(a) and not a:GetFullName():find('Default__', 1, true) then
                            n = n + 1
                            if class == 'BP_Dryer_C' then
                                if NIAG.swapDryer then NIAG.swapDryer(a) end
                            else
                                onUpdate(a)
                            end
                        end
                    end
                    log(string.format('HEAP %s: template now %s, %d in the world looked at again', class,
                        st.name or 'the game\'s system', n))
                end
                st.wasForeign = st.system ~= nil
            end
        end
    end)
end

local stats = {denominations = 0}
local installPileRemap = function() end
local FLI = '/Game/Core/Objects/System/FL_InteractiveObject.FL_InteractiveObject_C'
local FLV = '/Game/Core/Objects/System/FL_Visual.FL_Visual_C'

local function installCurrencyMap()
    local active, inactive, list = {}, {}, {}
    for _, c in ipairs(ACTIVE) do list[#list + 1] = c end
    for _, c in ipairs(Foreign.currencies) do list[#list + 1] = c end -- Currency Framework's, hosted here
    for _, c in ipairs(list) do active[c.tag] = c.cfg.symbol or c.code end
    for _, code in ipairs(core.knownPacks or {}) do
        local name = PREFIX .. code
        if not active[name] then inactive[name] = {TagName = FName(name)} end
    end
    local path = FLI .. ':GetCurrencies'
    local pre, post, checked, direct, missing, extra
    pre, post = RegisterHook(path, function(_, _, currencies)
        if direct then return end
        stats.currencies = (stats.currencies or 0) + 1
        local map = unwrap(currencies)
        if not checked then
            local found = {}
            local ok, err = pcall(function()
                map:ForEach(function(k, v)
                    local name, value = tagName(k), unwrap(v)
                    if name then found[name] = type(value) == 'string' and value or value:ToString() end
                end)
            end)
            missing, extra = {}, {}
            for _, c in ipairs(list) do
                if not ok or found[c.tag] ~= active[c.tag] then missing[#missing + 1] = c end
            end
            -- Packs not installed whose symbols NewCurrencyCore_Denoms_P has (only some packs installed) keep them:
            -- the game calls this ~95 000 times a minute (the currency and the symbol of every bill; measured
            -- 2026-11-24 with the zloty alone), and taking them out on every call kept this hook on. Harmless: the
            -- currency of a bill and its symbol are only looked up, and the order generator's second currency
            -- (GetAnotherCurrencyDenominations) gets no bills for such a currency (GetBillDenominationsByCurrency
            -- matches its rows with MatchesTag, false for tags not registered, the check activatePacks makes), so
            -- that order comes without a second currency, as for a pack with allowInCurrencyMix = false.
            local kept = 0
            for name, tag in pairs(inactive) do
                if found[name] then
                    if TABLE.pak then kept = kept + 1 else extra[#extra + 1] = tag end
                end
            end
            checked = true
            if not ok then logOnce('currency-map', 'WARNING cannot check the native currency map: ' .. tostring(err)) end
            if #missing == 0 and #extra == 0 then
                direct = true
                log('CURRENCIES ' .. #list .. ' pack symbols in the native table'
                    .. (kept > 0 and (' (and ' .. kept .. ' of packs not installed, left there)') or '') .. '; the Lua hook is removed')
                local unhooked = false
                every(1000, 'currencies-unhook', function()
                    if unhooked then return end
                    unhooked = true
                    local done, errorText = pcall(UnregisterHook, path, pre, post)
                    if not done then log('WARNING CURRENCIES hook not removed: ' .. tostring(errorText)) end
                end)
                return
            end
        end
        for _, tag in ipairs(extra) do map:Remove(tag) end
        for _, c in ipairs(missing) do map:Add(c.key, active[c.tag]) end
    end)
end

-- NewCurrencyCore_Denoms_P keeps the rows of every pack it was built with, in denoms_manifest.lua's order, whether or
-- not those packs are installed: with only some packs, theirs are not right after the game's bills (2026-11-24: the
-- zloty alone sat at 23-28 while the core took 14-19, and its heaps drew other bills). Without the pak the rows are
-- added from Lua right after the game's, in DENOMS order.
local function assignTableIndices(vanillaCount)
    local okM, manifest = pcall(require, 'denoms_manifest')
    local cut = ROOT:lower():find('/binaries/win64/', 1, true)
    local pak = cut and (ROOT:sub(1, cut - 1) .. '/Content/Paks/~mods/NewCurrencyCore_Denoms_P.utoc')
    local position = {}
    if okM and type(manifest) == 'table' and pak and fileExists(pak) then
        for i, tag in ipairs(manifest) do position[tag] = i end
        TABLE.pak, TABLE.rows = true, #manifest
        local lacking = {}
        for _, d in ipairs(DENOMS) do if not position[d.tag] then lacking[#lacking + 1] = d.tag end end
        if #lacking > 0 then
            TABLE.pak = false
            log('ERROR DENOMINATIONS denoms_manifest.lua (NewCurrencyCore_Denoms_P) lacks ' .. table.concat(lacking, ', ')
                .. ': install the core and the packs of one build')
        end
    end
    if not TABLE.pak then TABLE.rows = #DENOMS end
    TABLE.position = position
    for k, d in ipairs(DENOMS) do
        d.vis = vanillaCount + (TABLE.pak and position[d.tag] or k) - 1
        d.bakedVis = d.vis -- the index NewCurrencyCore_Niagara_P's renderers for it were cooked with
    end
    TABLE.index()
end
function TABLE.index() -- BY_VIS, ORDERED_VIS and MAX_VIS from the denominations' indices
    for k in pairs(BY_VIS) do BY_VIS[k] = nil end
    for i = #ORDERED_VIS, 1, -1 do ORDERED_VIS[i] = nil end
    MAX_VIS = -1
    for _, d in ipairs(DENOMS) do
        BY_VIS[d.vis] = d
        ORDERED_VIS[#ORDERED_VIS + 1] = d.vis
        if d.vis > MAX_VIS then MAX_VIS = d.vis end
    end
    table.sort(ORDERED_VIS)
end
-- The game's table of bills as the installed paks make it, read at start before the core adds anything to it: tag ->
-- index (what heaps draw by), and the number of rows. The table may be another mod's. New Banknotes (USD 5, EUR 5, 10
-- and 200) brings one with the game's 14 bills and then its four, and it wins over NewCurrencyCore_Denoms_P: our rows
-- are then added from Lua after its rows, at 18 and on. Counted from the game's 14, as before 1.2.0, our heaps drew
-- each bill of ours as the one four rows later (a pile of UAH 200 as other bills), and that mod's bills got the look
-- of our first four (2026-11-29, Nexus reports; reproduced in a hidden copy with both mods).
function TABLE.read(world)
    local lib = StaticFindObject('/Game/Core/Objects/System/FL_InteractiveObject.Default__FL_InteractiveObject_C')
    if not valid(lib) then error('FL_InteractiveObject defaults not found') end
    local out = {}
    lib:GetDenominations(world, out, {}, {}) -- UE4SS puts all the out parameters into the first table
    local byTag, n, seen, own = {}, 0, {}, {}
    for _, tag in ipairs(Vanilla.billOrder) do own[tag] = true end
    for _, d in ipairs(DENOMS) do own[d.tag] = true end
    for k in pairs(out.Bills or {}) do
        local tag = tagName(k)
        if tag then
            local o = {}
            lib:GetDenominationIndex({TagName = FName(tag)}, world, o)
            local at = tonumber(o.Index)
            if not at then error('no index for ' .. tag) end
            if seen[at] then
                -- another mod's second tag on one row (Currency Framework: a collectible variant shares its banknote's
                -- row, seen when its hooks are in before this read): kept with that row. The game's bills and ours
                -- need a row each. Another mod's tag on a row of the game's or ours: that mod's index is not settled
                -- yet (Currency Framework 2.0 while it installs gave VEF 100000 the index of USD 50, 2026-12-15); the
                -- row stays its own tag's, that mod adds its rows after ours itself.
                if own[tag] and own[seen[at]] then error('no index of its own for ' .. tag) end
                if own[tag] then
                    byTag[seen[at]] = nil
                    seen[at] = tag
                elseif own[seen[at]] then
                    tag = nil
                end
            else
                seen[at], n = tag, n + 1
            end
            if tag then byTag[tag] = at end
        end
    end
    if n == 0 then error('no bills in it') end
    for at = 0, n - 1 do if not seen[at] then error('index ' .. at .. ' of ' .. n .. ' missing') end end
    return byTag, n
end
function TABLE.menuValues(byTag)
    for _, v in ipairs(VANILLA_XXL) do
        local values, seen = {}, {}
        for tag in pairs(byTag) do
            local num = tag:match('^' .. PREFIX:gsub('%.', '%%.') .. v.code .. '%.(%d+)$')
            if num and not seen[tonumber(num)] then seen[tonumber(num)] = true; values[#values + 1] = tonumber(num) end
        end
        -- notes Currency Framework adds to a game currency: its rows come after this read, and its counter cycles
        -- them with the game's (Foreign.native), so the menu shows them too
        for _, n in ipairs(Foreign.native[v.code] or {}) do
            if not seen[n] then seen[n] = true; values[#values + 1] = n end
        end
        table.sort(values, function(a, b) return a > b end)
        values[#values + 1] = 0
        if #values > 1 and table.concat(values, ',') ~= table.concat(v.values, ',') then
            v.values = values
            log('XXL menu: ' .. v.code .. " denominations from the game's table: " .. table.concat(values, ', ', 1, #values - 1) .. ', all')
        end
    end
end

-- Our denominations at their rows of the table read at start, and what the hook of GetDenominations changes in it on
-- every call (installCore): it adds the rows of ours the table lacks (in DENOMS order), then takes out the rows whose
-- tags are not registered (TABLE.dead). Rows added go after the table's, and rows taken out leave no gaps (in this
-- order: adding after a removal would fill the freed places), so the indices are those of the table's other rows,
-- then the added ones. Rows not registered: a table made for the bills of a mod that is not installed (the game could
-- ask for them in orders); rows of packs of ours that are not installed stay (NewCurrencyCore_Denoms_P keeps them;
-- harmless, see installCurrencyMap). Also the game's denominations of the XXL counter's menu (VANILLA_XXL) from the
-- table. With TableMerge (TABLE.native) the table has our rows before this runs.
function TABLE.place(world)
    local ok, raw, rawN = pcall(TABLE.read, world)
    if not ok then
        log("WARNING DENOMINATIONS the game's table not read (" .. tostring(raw) .. "): our rows are taken to follow the game's "
            .. #Vanilla.billOrder .. ' bills')
        return
    end
    TABLE.raw = raw
    local tags = StaticFindObject('/Script/GameplayTags.Default__BlueprintGameplayTagLibrary')
    local function registered(tag)
        local key = {TagName = FName(tag)}
        local okM, res = pcall(function() return tags:MatchesTag(key, key, false) end)
        return okM and res == true
    end
    local live, dead = {}, {}
    for tag, at in pairs(raw) do
        if registered(tag) or (TABLE.position or {})[tag] then live[#live + 1] = {tag = tag, at = at}
        else dead[#dead + 1] = tag end
    end
    table.sort(live, function(a, b) return a.at < b.at end)
    table.sort(dead)
    local byTag, n, last = {}, 0, nil
    for _, r in ipairs(live) do
        if r.at ~= last then n, last = n + 1, r.at end
        byTag[r.tag] = n - 1 -- tags sharing a row (another mod's collectible variants) share its place
    end
    local ours, added = {}, 0
    for _, d in ipairs(DENOMS) do
        ours[d.tag] = true
        local at = byTag[d.tag]
        if not at then at = n + added; added = added + 1 end
        d.vis = at
    end
    -- Currency Framework's notes (foreign.lua) after ours: in the table already (TableMerge), else added by the hook
    TABLE.foreignRows = {}
    for k in pairs(Foreign.byVis) do Foreign.byVis[k] = nil end
    for _, f in ipairs(Foreign.notes) do
        local at = byTag[f.tag]
        if not at then
            at = n + added; added = added + 1
            f.row = f.row or TABLE.row(f.tag, f.currencyTag, f.n)
            TABLE.foreignRows[#TABLE.foreignRows + 1] = f.row
        end
        f.vis = at
        Foreign.byVis[at] = f
    end
    TABLE.addOurs = added > 0
    TABLE.dead = {}
    for _, tag in ipairs(dead) do TABLE.dead[#TABLE.dead + 1] = {TagName = FName(tag)} end
    TABLE.byTag, TABLE.n = byTag, n
    TABLE.index()
    UNKNOWN_LOOK = byTag[PREFIX .. 'EUR.50'] or UNKNOWN_LOOK
    local vanilla, others = {}, {}
    for _, tag in ipairs(Vanilla.billOrder) do vanilla[tag] = true end
    for tag in pairs(byTag) do
        if not ours[tag] and not vanilla[tag] and not (TABLE.position or {})[tag] and not Foreign.byTag[tag] then
            others[#others + 1] = tag:sub(#PREFIX + 1)
        end
    end
    table.sort(others)
    TABLE.others = others
    TABLE.menuValues(byTag)
    if #dead > 0 then
        log('DENOMINATIONS the game\'s table has rows whose tags are not registered (' .. table.concat(dead, ', ')
            :gsub(PREFIX:gsub('%.', '%%.'), '') .. '): taken out on every call')
    end
    if #others > 0 or added > 0 or #dead > 0 then
        log(string.format("DENOMINATIONS the game's table has %d rows%s; ours are drawn at %d-%d%s", rawN,
            #others > 0 and (', with bills of another mod (' .. table.concat(others, ', ') .. ')') or '',
            ORDERED_VIS[1] or -1, MAX_VIS, added > 0 and (', ' .. added .. ' rows added from Lua after its rows') or ''))
    end
end
-- Our cooked systems (the dryer's, the variants) have a renderer for each of our rows at the index it had when
-- NewCurrencyCore_Niagara_P was built (d.bakedVis); in another table the rows sit elsewhere (d.vis). Those renderers
-- get the rows' indices, at start, while no heap runs these systems. A renderer left at an index taken now by one of
-- ours (a pack not installed) is switched off (an index no particle has). Returns the renderers by their new index.
function TABLE.rebase(byIndex)
    local from = {}
    for _, d in ipairs(DENOMS) do
        if d.bakedVis and d.bakedVis ~= d.vis and byIndex[d.bakedVis] then from[d.bakedVis] = d end
    end
    if next(from) == nil then return byIndex end
    local out = {}
    for vis, l in pairs(byIndex) do if not from[vis] then out[vis] = l end end
    local off = 0
    for b, d in pairs(from) do
        for _, r in ipairs(out[d.vis] or {}) do
            off = off + 1
            r.RendererVisibility = POOL_FREE_VIS - off
        end
        out[d.vis] = byIndex[b]
        for _, r in ipairs(byIndex[b]) do r.RendererVisibility = d.vis end
    end
    return out
end

-- The packs' rows in the copies of the function libraries in use, when they are not the core's (another mod's copy of
-- FL_InteractiveObject or FL_Visual won: New Banknotes, its pak's name comes first). Before 1.2.0 the core added them
-- from Lua on every call (in a copy with New Banknotes 1-3 s of game thread a minute for the bills, ~95 000 calls a
-- minute for the currency symbols, and the materials from Lua). TableMerge/table_merge.dll appends them once to the
-- map literals in the bytecode of the loaded functions (Scripts/table_merge.lua, tools/TableMerge), so the table is
-- whole, whichever version of the other mod is installed, and the Lua hooks come off as with the core's own paks. The
-- materials only when the cooked ones (NewCurrencyCore_Materials_P) are those of the installed pictures. A function the
-- dll does not read as expected is left as it is, and the Lua hooks below do the work as before.
-- the hash of the quest generator's GenerateStartingMoney that the order layout was tested on (game build of
-- 2026-08-26, the same in New Banknotes 2.3.2), without pointers and names: table_merge.c layout_one
TABLE.LAYOUT_HASH = '32c6c4b00422a680'
function TABLE.native(world)
    if core.nativeTables == false then return end
    local lib = StaticFindObject('/Game/Core/Objects/System/FL_InteractiveObject.Default__FL_InteractiveObject_C')
    if not valid(lib) then return end
    local function index(name) return FName(name):GetComparisonIndex() end
    local function fn(path) local f = StaticFindObject(path); return valid(f) and f or nil end
    local funcs = {}
    local okR, raw = pcall(TABLE.read, world)
    local billsMissing = not okR
    for _, d in ipairs(DENOMS) do if okR and not raw[d.tag] then billsMissing = true end end
    -- the notes of Currency Framework (foreign.lua) the table lacks: after ours (a reskinned note of the game's
    -- currencies, or one New Banknotes brings, is there already)
    local foreignRows = {}
    for _, f in ipairs(Foreign.notes) do
        if not (okR and raw[f.tag]) then foreignRows[#foreignRows + 1] = string.format('row %d %d %d', index(f.tag), index(f.currencyTag), f.n) end
    end
    if billsMissing or #foreignRows > 0 then
        local rows = {}
        if billsMissing then
            for _, d in ipairs(DENOMS) do rows[#rows + 1] = string.format('row %d %d %d', index(d.tag), index(d.cur.tag), d.n) end
        end
        for _, r in ipairs(foreignRows) do rows[#rows + 1] = r end
        funcs[#funcs + 1] = {object = fn(FLI .. ':GetDenominations'), kind = 'bills', anchor = index(PREFIX .. 'USD.10'),
            rows = rows, what = 'bills'}
    end
    local okC, symbolsMissing, foreignMissing = pcall(function()
        local out = {}
        lib:GetCurrencies(world, out)
        local found = {}
        for k in pairs(out.Currencies or {}) do local name = tagName(k); if name then found[name] = true end end
        local lacking = {}
        for _, c in ipairs(Foreign.currencies) do if not found[c.tag] then lacking[#lacking + 1] = c end end
        for _, c in ipairs(ACTIVE) do if not found[c.tag] then return true, lacking end end
        return false, lacking
    end)
    if not okC or symbolsMissing or #(foreignMissing or {}) > 0 then
        local rows = {}
        if not okC or symbolsMissing then
            for _, c in ipairs(ACTIVE) do rows[#rows + 1] = string.format('sym %d %s', index(c.tag), c.cfg.symbol or c.code) end
        end
        for _, c in ipairs(okC and foreignMissing or Foreign.currencies) do
            rows[#rows + 1] = string.format('sym %d %s', index(c.tag), c.cfg.symbol)
        end
        funcs[#funcs + 1] = {object = fn(FLI .. ':GetCurrencies'), kind = 'symbols', anchor = index(PREFIX .. 'USD'),
            rows = rows, what = 'currency symbols'}
    end
    local okA, handedOut = pcall(useAssetMaterials, world)
    local okK, cooked = pcall(useAssetMaterials, world, true)
    if not (okA and handedOut == true) and okK and cooked == true then
        for _, kind in ipairs({'bill', 'pack'}) do
            local rows = {}
            for _, d in ipairs(DENOMS) do
                local addr = {}
                for variant = 1, 3 do
                    local m = loadAsset(assetPath(kind, d, variant))
                    if valid(m) then retain(m); addr[variant] = string.format('%x', m:GetAddress()) end
                end
                if #addr == 3 then rows[#rows + 1] = string.format('mat %d %s %s %s', index(d.tag), addr[1], addr[2], addr[3]) end
            end
            local name = kind == 'bill' and 'Get Desired Bill Material' or 'Get Desired Pack Material'
            funcs[#funcs + 1] = {object = fn(FLV .. ':' .. name), kind = 'materials', anchor = index(PREFIX .. 'USD.10'),
                rows = rows, what = kind .. ' materials'}
        end
    end
    -- The order layout of the Performance part (NewCurrencyCore_PerfOrders_P: six statements of
    -- BP_QuestGenerator.GenerateStartingMoney that copy array elements the function already has become a jump over
    -- them, StoryBuilder perf-orders) when another mod's copy of the quest generator won: New Banknotes changes another
    -- function of it, so its GenerateStartingMoney is the game's. The dll does the same in memory, only to the tested
    -- bytecode (TABLE.LAYOUT_HASH: its hash without pointers and names) and only with that pak installed; a generator
    -- that has it already (the pak's) is left.
    local cut = ROOT:lower():find('/binaries/win64/', 1, true)
    local QG = '/Game/Core/Quests/Generation/BP_QuestGenerator.BP_QuestGenerator_C'
    if cut and fileExists(ROOT:sub(1, cut - 1) .. '/Content/Paks/~mods/NewCurrencyCore_PerfOrders_P.utoc') and valid(loadClass(QG)) then
        local get = fn('/Script/Engine.KismetArrayLibrary:Array_Get')
        if get then
            local rows = {string.format('call %x', get:GetAddress()), 'hash ' .. TABLE.LAYOUT_HASH}
            for _, at in ipairs({1022, 1675, 1923, 2339, 2398, 3893}) do rows[#rows + 1] = 'at ' .. at end
            funcs[#funcs + 1] = {object = fn(QG .. ':GenerateStartingMoney'), kind = 'layout', anchor = 0, rows = rows,
                what = 'order layout'}
        end
    end
    for i = #funcs, 1, -1 do if not funcs[i].object then table.remove(funcs, i) end end
    if #funcs == 0 then return end
    local okM, Merge = pcall(require, 'table_merge')
    if not okM then log('WARNING TABLES table_merge.lua: ' .. tostring(Merge)); return end
    local okRun, results, why = pcall(Merge.run, ROOT, funcs, core.nativeTablesDry == true)
    if not okRun or not results then log('WARNING TABLES not merged: ' .. tostring(okRun and why or results)); return end
    if results.error then log('WARNING TABLES ' .. results.error) end
    for _, f in ipairs(funcs) do
        local r = results[f.object:GetAddress()]
        if not r then
            log('WARNING TABLES ' .. f.what .. ': no answer from table_merge.dll; the Lua hooks do the work')
        elseif r.skip then
            log('WARNING TABLES ' .. f.what .. ' not ' .. (f.kind == 'layout' and 'patched (' .. r.skip .. '): the game\'s order layout'
                or 'merged (' .. r.skip .. '); the Lua hooks do the work'))
        elseif f.kind == 'layout' then
            log('TABLES order layout: ' .. (r.added == 0 and 'already in the quest generator in use (the Performance pak\'s)'
                or (r.added .. ' statements of GenerateStartingMoney ' .. (r.dry and 'would be' or 'are')
                .. ' jumps, as in NewCurrencyCore_PerfOrders_P (' .. r.text:match('hash %x+') .. ')')))
        else
            log(string.format('TABLES %s: %d rows of the packs %s the loaded table (bytecode %d -> %d bytes)', f.what,
                r.added, r.dry and 'would be added to' or 'added to', r.before, r.after))
        end
    end
end

-- A currency of Currency Framework (running alone) with the tag of one of ours, e.g. a UAH 1992 pack built without a
-- series of its own (Object.Property.Denomination.UAH): one tag is one currency in the game (one rate, one table row per
-- value), so the two cannot both work. Ours stays: its rate (that mod writes its own when it installs, after this core)
-- and its looks (that mod's material hook answers for the tag; ours is registered behind it once it does) are put
-- back, and that mod's currency leaves our XXL cycle (foreign.lua). Its orders and stories then come in our notes. A
-- pack of that mod with a series (Object.Property.Denomination.UAH_1992) is another currency and works next to ours.
function Foreign.installSameTag()
    local clash = {}
    for _, e in ipairs(Foreign.external) do
        if e.sameTag then
            for _, c in ipairs(ACTIVE) do if c.tag == e.tag then clash[#clash + 1] = {e = e, c = c} end end
        end
    end
    if #clash == 0 then return end
    for _, x in ipairs(clash) do
        log('WARNING INTEROP Currency Framework currency ' .. x.e.code .. ' (' .. x.e.id .. ') has the tag of ours (' .. x.e.tag
            .. '): one tag is one currency in the game, so ours stays (its rate, looks and XXL place) and that mod\'s orders '
            .. 'and stories of it come in our notes. To have both, that pack needs a series of its own (another tag); to '
            .. 'have that mod\'s, remove our ' .. x.c.code .. ' pack')
    end
    local settings = StaticFindObject('/Script/CashCleanerSim.Default__ProjectSettings')
    local tags, probe = {}, nil
    for _, x in ipairs(clash) do
        for _, d in ipairs(DENOMS) do if d.cur == x.c then tags[d.tag] = d; probe = probe or d end end
    end
    local hooked = false
    every(500, 'same-tag', function()
        -- the rate: that mod writes its own when it installs
        for _, x in ipairs(clash) do
            local ok, cur = pcall(function() return unwrap(settings.MoneyCurrencyConversionRate:Find(x.c.key)) end)
            if ok and type(cur) == 'number' and math.abs(cur - x.c.cfg.ratePerUSD) > 1e-6 then
                settings.MoneyCurrencyConversionRate:Add(x.c.key, x.c.cfg.ratePerUSD)
                logOnce('same-tag-rate-' .. x.c.code, 'INTEROP rate of ' .. x.c.code .. ' put back: 1 USD = ' .. x.c.cfg.ratePerUSD
                    .. ' ' .. x.c.code .. ' (Currency Framework had set ' .. tostring(cur) .. ')')
            end
        end
        if hooked or not probe then return end
        -- the looks: once the game hands out that mod's material for our note, ours goes behind its hook (of the hooks
        -- of one function the last one's value counts)
        local world = worldOf(nil)
        local okM, m = pcall(function()
            local fv = StaticFindObject(FLV:gsub('FL_Visual_C$', 'Default__FL_Visual_C'))
            return fv['Get Desired Bill Material'](fv, false, false, false, {TagName = FName(probe.tag)}, world)
        end)
        local okO, mine = pcall(ourMaterial, 'bill', probe, 1, world)
        if not (okM and valid(m) and okO and valid(mine)) or m:GetAddress() == mine:GetAddress() then return end
        hooked = true
        local function variantOf(rare, fake) return unwrap(rare) and 3 or (unwrap(fake) and 2 or 1) end
        RegisterHook(FLV .. ':Get Desired Bill Material', function(ctx, rare, fake, mark, denomination, w)
            local d = tags[tagName(denomination) or '']
            if d then return ourMaterial('bill', d, variantOf(rare, fake), worldOf(w)) end
        end)
        RegisterHook(FLV .. ':Get Desired Pack Material', function(ctx, rare, fake, denomination, w)
            local d = tags[tagName(denomination) or '']
            if d then return ourMaterial('pack', d, variantOf(rare, fake), worldOf(w)) end
        end)
        log('INTEROP looks of ' .. clash[1].c.code .. ' put back: our material hook runs after Currency Framework\'s')
    end)
end

local function installCore()
    assert(valid(loadClass(FLI)), 'FL_InteractiveObject not found')
    assert(valid(loadClass(FLV)), 'FL_Visual not found')
    buildRows()
    assignTableIndices(#Vanilla.billOrder)
    local okN, errN = pcall(TABLE.native, worldOf(nil))
    if not okN then log('WARNING TABLES ' .. tostring(errN)) end
    TABLE.place(worldOf(nil))

    local checked = false
    -- The packs' rows are normally in the game's own table already (NewCurrencyCore_Denoms_P, tools/build_denoms.sh):
    -- the first call checks that each pack denomination is there, at its index after the game's bills (the heaps'
    -- renderer), and the hook is then removed. The game calls this function tens of thousands of times a minute
    -- (value, heap index and currency of every bill); adding the rows from Lua on each call cost 12-14 s of
    -- game-thread time a minute (2026-11-19). Without that pak, or with a table that does not match the packs, the
    -- rows are added here as before.
    local builtIn = false
    local denomPre, denomPost
    denomPre, denomPost = RegisterHook(FLI .. ':GetDenominations', function(ctx, world, bills)
        if builtIn then return end
        stats.denominations = stats.denominations + 1
        local t0 = os.clock()
        local map = unwrap(bills)
        if not checked then
            checked = true
            local keys = {}
            pcall(function() map:ForEach(function(k) keys[#keys + 1] = unwrap(k).TagName:ToString() end) end)
            local ours, placed = 0, 0
            for _, d in ipairs(DENOMS) do
                for _, k in ipairs(keys) do if k == d.tag then ours = ours + 1; break end end
                local at = TABLE.raw and TABLE.raw[d.tag] or (not TABLE.raw and d.vis) or -1 -- its row in the table
                if keys[at + 1] == d.tag then placed = placed + 1 end
            end
            local fixes = #(TABLE.dead or {})
            if #(TABLE.foreignRows or {}) > 0 then
                log('DENOMINATIONS ' .. #TABLE.foreignRows .. ' notes of Currency Framework are added from Lua on every call'
                    .. ' (TableMerge did not add them)')
            elseif placed == #DENOMS and fixes > 0 then
                log('DENOMINATIONS the rows of the packs are in the game\'s table; on every call ' .. fixes
                    .. ' rows are taken out of it (see TABLE.place)')
            elseif placed == #DENOMS then
                builtIn = true
                log("DENOMINATIONS in the game's table (" .. (#(TABLE.others or {}) > 0 and 'one with the rows of another mod too'
                    or 'NewCurrencyCore_Denoms_P') .. '): ' .. #DENOMS .. ' rows of the packs at their places'
                    .. ((TABLE.rows > #DENOMS and #(TABLE.others or {}) == 0) -- only our pak's table keeps the other packs' rows
                        and (' (the table has ' .. TABLE.rows .. ': packs not installed keep theirs)') or '')
                    .. ', the Lua hook is removed')
                local unhooked = false
                every(1000, 'denoms-unhook', function()
                    if unhooked then return end
                    unhooked = true
                    local ok, err = pcall(UnregisterHook, FLI .. ':GetDenominations', denomPre, denomPost)
                    if not ok then log('WARNING DENOMINATIONS hook not removed (' .. tostring(err) .. '): it returns at once') end
                end)
                return
            elseif ours == 0 and #(TABLE.others or {}) > 0 then
                log("DENOMINATIONS another mod's table of bills is in use (" .. #keys .. ' rows, with ' .. table.concat(TABLE.others, ', ')
                    .. '): the rows of the packs are added from Lua on every call, after its rows (slower than with'
                    .. ' NewCurrencyCore_Denoms_P)')
            elseif ours > 0 then
                log(string.format("ERROR DENOMINATIONS the game's table has %d of the %d pack rows, %d at their places (%d rows in all): "
                    .. 'NewCurrencyCore_Denoms_P does not match the installed packs (install the core and the packs of one build); '
                    .. 'heaps may draw other bills for some denominations', ours, #DENOMS, placed, #keys))
            elseif TABLE.pak then
                log("ERROR DENOMINATIONS NewCurrencyCore_Denoms_P is in ~mods, but the game's table has none of its rows"
                    .. ' (' .. #keys .. ' rows): heaps may draw other bills for some denominations; reinstall the core')
            end
        end
        -- adds first, then removals (an add after a removal would take the freed place, see TABLE.place)
        if TABLE.addOurs ~= false then
            for _, d in ipairs(DENOMS) do map:Add(d.row.key, d.row.value) end
            for _, r in ipairs(TABLE.foreignRows or {}) do map:Add(r.key, r.value) end
        end
        for _, key in ipairs(TABLE.dead or {}) do map:Remove(key) end
        stats.denomTime = (stats.denomTime or 0) + (os.clock() - t0)
        if stats.denominations == 1 and TABLE.addOurs ~= false and #DENOMS > 0 then
            local last = DENOMS[#DENOMS]
            local ok, v = pcall(function() return unwrap(map:Find(last.row.key)) end)
            local ok2, text = pcall(function()
                local amount = v.Value
                local units = type(amount) == 'number' and amount or (amount.Value or amount[1])
                return tagName(v.Currency) .. ' ' .. tostring(units)
            end)
            log('DENOMINATIONS added from Lua; last = ' .. ((ok and ok2) and text or ('check failed: ' .. tostring(ok and text or v))))
        end
    end)
    -- Heaps without a renderer for a denomination of ours draw a similar vanilla bill instead.
    local vanillaCount = ORDERED_VIS[1] or #Vanilla.billOrder -- the lowest row of ours
    local position = {}
    for i, tag in ipairs(Vanilla.billOrder) do position[tag] = i - 1 end
    for tag, at in pairs(TABLE.byTag or {}) do position[tag] = at end
    local remap = {}
    for _, d in ipairs(DENOMS) do
        local look = d.cur.cfg.pileLookalike and d.cur.cfg.pileLookalike[d.n]
        remap[d.vis] = position[look and (PREFIX .. look) or '']
            or position[d.cur.cfg.baseDenomination or ''] or 0
    end
    -- registered after the heaps are patched and only if one of them lacks renderers: the hook runs for
    -- every heap update and walks the whole index array (measured: ~3% of the game thread under load)
    installPileRemap = function()
        local all = true
        for _, heap in ipairs(HEAPS) do
            if (covered[heap.owner] or (vanillaCount - 1)) < MAX_VIS then all = false end
        end
        if all then log('PILE every heap draws every denomination with its own renderer: no index remap'); return end
        heapRemap = function(heap, v)
            local top = coveredFor(heap) or (vanillaCount - 1)
            return (v > top and remap[v]) or v
        end
        RegisterHook(FLI .. ':GetBillDenominationIndices', function(ctx, denominations, world, indices)
            local caller = unwrap(world)
            local top = valid(caller) and coveredFor(caller) or (vanillaCount - 1)
            if top >= MAX_VIS then return end
            local arr = unwrap(indices)
            for i = 1, count(arr) do
                local v = unwrap(arr[i])
                local to = v > top and remap[v]
                if to then
                    arr[i] = to
                    logOnce('pile', 'PILE index ' .. v .. ' drawn as vanilla index ' .. to .. ' (no renderer of its own)')
                end
            end
        end)
    end

    installCurrencyMap()
    local noMix = {}
    for _, c in ipairs(ACTIVE) do if c.cfg.allowInCurrencyMix == false then noMix[#noMix + 1] = c end end
    if #noMix > 0 then
        local QG = '/Game/Core/Quests/Generation/BP_QuestGenerator.BP_QuestGenerator_C'
        if valid(loadClass(QG)) then
            RegisterHook(QG .. ':GetAnotherCurrencyDenominations', function(ctx, currency, denominations)
                local map = unwrap(denominations)
                for _, c in ipairs(noMix) do
                    if map:Contains(c.denoms[1].row.key) then map:Empty(); return end
                end
            end)
        end
    end

    local okA, useAssets, why = pcall(useAssetMaterials, worldOf(nil))
    assetMaterials = okA and useAssets == true
    if assetMaterials then
        log('MATERIAL cooked materials (NewCurrencyCore_Materials_P) for ' .. #DENOMS .. ' denominations: '
            .. "FL_Visual's own tables hand them out, the Lua material hooks are off")
    else
        log('MATERIAL Lua materials: ' .. tostring(okA and why or useAssets))
        measureHook(FLV .. ':Get Desired Bill Material', function(ctx, rare, fake, mark, denomination, world)
            return materialFor('bill', rare, fake, denomination, world)
        end)
        measureHook(FLV .. ':Get Desired Pack Material', function(ctx, rare, fake, denomination, world)
            return packMaterialFor(rare, fake, denomination, world)
        end)
    end

    local settings = StaticFindObject('/Script/CashCleanerSim.Default__ProjectSettings')
    if valid(settings) then
        for _, c in ipairs(ACTIVE) do
            settings.MoneyCurrencyConversionRate:Add(c.key, c.cfg.ratePerUSD)
            log('Conversion rate: 1 USD = ' .. c.cfg.ratePerUSD .. ' ' .. c.code)
        end
    else
        log('WARNING ProjectSettings not found; no conversion rates')
    end
end

-- ---------------------------------------------------------------- startup
-- A pack takes part only when the game knows its tags (its _P.pak is installed).
local function activatePacks()
    local lib = StaticFindObject('/Script/GameplayTags.Default__BlueprintGameplayTagLibrary')
    for _, c in ipairs(CURRENCIES) do
        c.key = {TagName = FName(c.tag)}
        local first = c.tag .. '.' .. c.cfg.denominations[1]
        local ok, res = pcall(function() return lib:MatchesTag({TagName = FName(first)}, c.key, false) end)
        if ok and res == true then
            ACTIVE[#ACTIVE + 1] = c
            for i, n in ipairs(c.cfg.denominations) do
                local d = {n = n, tag = c.tag .. '.' .. n, cur = c, index = #DENOMS + 1}
                DENOMS[#DENOMS + 1] = d
                c.denoms[i] = d
                BY_TAG[d.tag] = d
            end
            log('CURRENCY ' .. c.code .. ': ' .. #c.cfg.denominations .. ' denominations, tags registered')
        else
            log('ERROR CURRENCY ' .. c.code .. ': gameplay tags ' .. c.tag .. '.* are not registered: is NewCurrency'
                .. c.code .. '_P.pak in Content/Paks/~mods? The currency is left out until this is fixed.')
        end
    end
end

local function installPackModules()
    local lifecycle = {log = log, logOnce = logOnce, valid = valid, service = service, find = findCached, every = every}
    local chatsReady = Story.installChatCleanup(lifecycle, ACTIVE)
    for _, c in ipairs(ACTIVE) do
        local story = c.cfg.story or {}
        if c.storyData and story.enabled ~= false then
            local prefix = '[' .. c.code .. '] '
            local ctx = {log = function(m) log(prefix .. m) end, logOnce = function(k, m) logOnce(c.code .. k, prefix .. m) end,
                valid = valid, unwrap = unwrap, service = service, retain = retain, loadClass = loadClass,
                find = findCached,
                every = every, options = story, data = c.storyData, currency = c, chatsReady = chatsReady}
            local ok, err = pcall(Story.install, ctx)
            if not ok then log('ERROR ' .. c.code .. ' story: ' .. tostring(err)) end
            ok, err = pcall(Orders.install, ctx)
            if not ok then log('ERROR ' .. c.code .. ' orders: ' .. tostring(err)) end
            if ok then ctx.prepareOrderClient = err end
        end
    end
end

-- Performance diagnostics: how often the denomination table is rebuilt with our rows.
every(60000, 'stats', function()
    if stats.denominations > 0 then
        log(string.format('STATS GetDenominations calls in the last minute: %d, %.0f ms in our rows', stats.denominations,
            (stats.denomTime or 0) * 1000))
        stats.denominations, stats.denomTime = 0, 0
    end
    if (stats.currencies or 0) > 0 then
        log(string.format('STATS GetCurrencies calls through the Lua hook in the last minute: %d', stats.currencies))
        stats.currencies = 0
    end
end)

loadPacks()
checkLegacy()

-- The only loop of the mod (see every()): installs the mod once there is a game instance, then runs the
-- periodic work. Nothing below registers loops or delayed actions.
local installed = false
LoopInGameThreadWithDelay(TICK, function()
    if installed then runTasks(); return end
    local gi = H.GetGameInstance()
    if not valid(gi) then return end
    installed = true
    local ok, err = xpcall(function()
        activatePacks()
        -- Currency Framework (foreign.lua): its packs are read when it runs with the handshake; codes of ours stay ours
        local ours, tagLib = {}, StaticFindObject('/Script/GameplayTags.Default__BlueprintGameplayTagLibrary')
        for _, c in ipairs(ACTIVE) do ours[c.code] = c.tag end
        Foreign.load(ROOT:match('^(.*)/[^/]+$'), ours, function(name)
            local key = {TagName = FName(name)}
            local okT, res = pcall(function() return tagLib:MatchesTag(key, key, false) end)
            return okT and res == true
        end)
        if #ACTIVE == 0 and #Foreign.notes == 0 then log('no currency pack is active'); Foreign.report({}); return end
        installCore()
        patchHeaps(gi:GetWorld(), #Vanilla.billOrder)
        installPileRemap()
        installHeaps(core.heapRestart ~= false, #Vanilla.billOrder)
        if not assetMaterials then installPrivateMaterials() end
        if core.counterXXL ~= false then
            installXXL(); installSignIcons()
            if core.xxlMenu ~= false then installXXLMenu() end
        end
        if Foreign.finishProjects then
            every(500, 'cf-projects', function()
                if not Foreign.finishProjects then return end
                local template = NIAG.foreignState.BP_MoneyPile_C
                if not (template and template.name and template.name:match('^NS_CF_'))
                        and not findCached('BP_TheMainGameMode_C') then return end
                Foreign.finishProjects()
                if TABLE.byTag then TABLE.menuValues(TABLE.byTag) end
                Foreign.installSameTag()
                if core.counterXXL ~= false and #Foreign.external > 0 then xxl.wantRehook() end
            end)
        else
            Foreign.installSameTag()
        end
        -- what this core does for Currency Framework's currencies too; that mod leaves these to it
        local hosted = {}
        if Foreign.interop then
            hosted[#hosted + 1] = 'Table'
            local pile, packPile = heapSystems.BP_MoneyPile_C, heapSystems.BP_MoneyPackPile_C
            if pile and packPile and #pile.pool > 0 and #packPile.pool > 0 then hosted[#hosted + 1] = 'Heaps' end
            if #((heapSystems.BP_Dryer_C or {}).spare or {}) > 0 then hosted[#hosted + 1] = 'Dryer' end
            if core.counterXXL ~= false and #XXL_LIST > 0 then hosted[#hosted + 1] = 'XXL' end
            log('INTEROP hosted for Currency Framework: ' .. table.concat(hosted, ', '))
        end
        installScanColors()
        installPackModules()
        if core.compendium ~= false and #ACTIVE > 0 then
            Compendium.install({log = log, logOnce = logOnce, valid = valid, unwrap = unwrap, retain = retain,
                loadClass = loadClass, load = loadObject, service = service, find = findCached, every = every,
                texture = texture, tagName = tagName,
                world = function() local gi = H.GetGameInstance(); return valid(gi) and gi:GetWorld() or nil end}, ACTIVE)
        end
        -- Ready only once all of the start went through (a failure above reports Failed instead)
        Foreign.report(hosted)
    end, debug.traceback)
    if not ok then log('ERROR during start: ' .. tostring(err)); Foreign.report(nil, true) end
end)

-- the radial menu's loop: idle unless a menu is wanted or open (registered at load, never from a callback)
LoopInGameThreadWithDelay(33, function()
    if menuTick then
        local ok, err = pcall(menuTick)
        if not ok then logOnce('menu-tick', 'WARNING XXL menu: ' .. tostring(err)) end
    end
end)

local found = {}
for _, c in ipairs(CURRENCIES) do found[#found + 1] = c.code .. ' (' .. #c.cfg.denominations .. ')' end
log('Loaded ' .. MOD .. ' ' .. VERSION .. ': currency packs ' .. (#found > 0 and table.concat(found, ', ') or 'none') .. ' in ' .. PACKS)

