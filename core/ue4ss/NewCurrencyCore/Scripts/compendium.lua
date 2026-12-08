-- Banknote compendium of a currency pack: the pack's copy of the game's World Banknote Compendium
-- (BP_AllMoneyCompendium, a wall board with two frames per denomination, the first bill put in shown face up, the
-- second back up), built by tools/build_story.sh into the pack's story container (BP_<CODE>_Compendium with its own
-- name, description and collection tag; DA_<CODE>_Market with its market product). The class keeps the game's logic
-- and 28 frame components; this module
--   * adds the product to the game's market (as the game's market data has it, with its own id and price);
--   * gives each of the pack's denominations two of the frame components, moved to where the pack's board texture
--     (Textures/<CODE>_Compendium.png, tools/make_compendium.py) draws its frames, and the board that texture and
--     the title its text: the class finds a frame with its 'Find Component By Denomination', answered here;
--   * lets only the pack's bills into the pack's board, and keeps the packs' bills out of the game's board (it
--     takes any bill with a denomination: one of ours went in, found no frame and stayed invisible inside).
-- Data: story_data.lua "compendium" (tools/gen_story_spec.py from story/quests.json).
local M = {}

local GAME_CLASS = '/Game/Core/Objects/BP_AllMoneyCompendium.BP_AllMoneyCompendium_C'
-- the class's frame components (member names, kept here for the life of the mod: UE4SS keeps member names it has
-- looked up as views into the Lua strings), face side and back side, 14 each
local FRONT = {'USD10', 'USD20', 'USD50', 'USD100', 'EUR20', 'EUR50', 'EUR100', 'YEN 1000', 'YEN 5000', 'YEN10000',
    'GBP5', 'GBP10', 'GBP20', 'GBP50'}
local BACK = {'USD10b', 'USD20b', 'USD50b', 'USD100b', 'EUR20b', 'EUR 50b', 'EUR100b', 'YEN 1000b', 'YEN 5000 b',
    'YEN10000b', 'GBP5b', 'GBP10b', 'GBP20b', 'GBP_50b'}
local BOARD, TITLE_WIDGET, TITLE_TEXT = 'StaticMesh', 'Widget_Title', 'TextBlock_62'
local BOARD_MATERIAL = '/Game/Art/AllMoneyCompendium/MI_AllMoneyCompendium.MI_AllMoneyCompendium'
local GAME_KIND = {TagName = FName('Object.Specific.AllMoneyCompendium')}

local packs = {}        -- installed packs: {code, data, key, cls, frameOf = {[tag] = {[side] = name}}, ...}
local ourTags = {}      -- the packs' currency tags ({TagName = FName}), for the game's board
local deps

local function log(m) deps.log('COMPENDIUM ' .. m) end

-- does an object (a bill held over the board) carry a tag, or a tag under it; nil when its tags cannot be read
local function hasTag(subject, key)
    local ok, has = pcall(function() return deps.unwrap(subject).GameplayTags:HasTag(key, false) end)
    if not ok then
        deps.logOnce('compendium-tags', 'WARNING compendium: tags of a bill not read: ' .. tostring(has))
        return nil
    end
    return has == true
end

-- ---------------------------------------------------------------- the board of a pack
-- the rotation of the class's face frames to their parents (identity up to the actor), written in several equal forms
-- in the class ((0, -270, 270), (180, 270, 90), (0, 90, -90)); a standing face (frame 'turn', degrees
-- counterclockwise as seen from the front, the board's +X) is turned from it about the board's X axis
local FACE_ROTATION = {Pitch = 0, Yaw = 90, Roll = -90}

local function layout(p, board)
    local K = StaticFindObject('/Script/Engine.Default__KismetMathLibrary')
    local t = board:GetTransform()
    for _, f in ipairs(p.data.frames) do
        local name = p.frameOf[f.tag] and p.frameOf[f.tag][f.side]
        local comp = name and board[name]
        if deps.valid(comp) then
            -- the frame's place in the board's space; its depth (face and back lie at different depths) is kept
            local here = K:InverseTransformLocation(t, comp:K2_GetComponentLocation())
            local there = K:TransformLocation(t, {X = here.X, Y = f.y, Z = f.z})
            comp:K2_SetWorldLocation(there, false, {}, false)
            if f.turn then
                local turned = K:ComposeRotators(FACE_ROTATION, K:RotatorFromAxisAndAngle({X = 1, Y = 0, Z = 0}, -f.turn))
                comp:K2_SetRelativeRotation(turned, false, {}, false)
            end
        end
    end
end

-- the title's text block: in the board's title widget component (found by class: the member is not readable by
-- its name), in its widget (not a variable of the widget: found by its name in the widget tree)
local function titleText(board)
    local comp
    local list = board:K2_GetComponentsByClass(StaticFindObject('/Script/UMG.WidgetComponent'))
    for i = 1, (type(list) == 'table' and #list or list:GetArrayNum()) do
        local c = deps.unwrap(list[i])
        if deps.valid(c) and c:GetFName():ToString():find(TITLE_WIDGET, 1, true) then comp = c end
    end
    if not deps.valid(comp) then return nil end
    local w = comp:GetUserWidgetObject()
    if not deps.valid(w) then return nil end
    -- (UUserWidget::GetWidgetFromName fails from UE4SS on this widget: the tree is walked instead)
    local textClass = StaticFindObject('/Script/UMG.TextBlock')
    local function find(widget, depth)
        if not deps.valid(widget) or depth > 6 then return nil end
        if widget:IsA(textClass) then return widget end
        local ok, n = pcall(function() return widget:GetChildrenCount() end)
        for i = 0, (ok and n or 0) - 1 do
            local t = find(widget:GetChildAt(i), depth + 1)
            if t then return t end
        end
    end
    return find(w.WidgetTree.RootWidget, 0)
end

local function setTitle(p, board)
    local ok, done = pcall(function()
        local text = titleText(board)
        if not text then return false end
        text:SetText(FText(p.data.title))
        return true
    end)
    if not ok then deps.logOnce('compendium-title', 'WARNING compendium title: ' .. tostring(done)) end
    return ok and done
end

local function setBoard(p, board)
    local ok, err = pcall(function()
        local world = board:GetWorld()
        if not deps.valid(p.material) then
            local tex = deps.texture(p.c, p.data.poster, world)
            local parent = deps.load(BOARD_MATERIAL) -- through the engine, not StaticFindObject (loadPath in main.lua)
            if not deps.valid(parent) then parent = board[BOARD]:GetMaterial(0) end
            if not tex or not deps.valid(parent) then error('board texture or material missing') end
            local KML = StaticFindObject('/Script/Engine.Default__KismetMaterialLibrary')
            p.material = deps.retain(KML:CreateDynamicMaterialInstance(world, parent, FName('None'), 1))
            p.material:SetTextureParameterValue(FName('Tex'), tex)
        end
        -- the board mesh (SM_AllCompendium) has the board material in two slots, the face in the second
        local mesh = board[BOARD]
        for i = 0, mesh:GetNumMaterials() - 1 do
            local m = mesh:GetMaterial(i)
            if deps.valid(m) and m:GetFName():ToString() == 'MI_AllMoneyCompendium' then mesh:SetMaterial(i, p.material) end
        end
    end)
    if not ok then deps.logOnce('compendium-board-' .. p.code, 'WARNING ' .. p.code .. ' compendium board: ' .. tostring(err)) end
end

-- once per board object (an address with the object's name: another object may take the address of a freed one)
local function setup(p, board)
    -- the game's board kind on the board too: a bill shows "put in" only for boards its context manipulation
    -- (BP_MoneyBill TargetFilter: MoneyCollection, MarkedCompendium, PoundsMoneyCollection, AllMoneyCompendium)
    -- matches; which bills the board takes is still decided by its CanHandleCombination (below)
    pcall(function() board.GameplayTags:AddTag(GAME_KIND, false) end)
    local key = board:GetAddress() .. board:GetFName():ToString()
    if p.ready[key] then return end
    p.ready[key] = true
    local ok, err = pcall(layout, p, board)
    if not ok then deps.logOnce('compendium-layout-' .. p.code, 'WARNING ' .. p.code .. ' compendium frames: ' .. tostring(err)) end
    setBoard(p, board)
    if not setTitle(p, board) then p.untitled[key] = board end
    deps.logOnce('compendium-setup-' .. p.code, p.code .. ' compendium board set up: ' .. #p.data.frames .. ' frames')
end

-- ---------------------------------------------------------------- the market
local function addProduct(p, world)
    local market = deps.service('MarketSubsystem', world)
    if not deps.valid(market) then market = deps.find('MarketSubsystem') end
    if not deps.valid(market) then return end
    local key = market:GetAddress()
    if p.marketDone == key then return end
    local data = market.MarketData
    if not deps.valid(data) then return end
    local products, id = data.Products, p.data.productId
    local present = false
    for i = 1, products:GetArrayNum() do
        local g = products[i].ProductId
        if g.A == id.A and g.B == id.B and g.C == id.C and g.D == id.D then present = true; break end
    end
    if not present then
        -- (UE4SS's LoadAsset hands back an object whose properties cannot be read: the engine's blocking load)
        local K = StaticFindObject('/Script/Engine.Default__KismetSystemLibrary')
        local own = K:LoadAsset_Blocking(K:Conv_SoftObjPathToSoftObjRef(K:MakeSoftObjectPath(p.data.market)))
        if not deps.valid(own) or own.Products:GetArrayNum() ~= 1 then
            deps.logOnce('compendium-market-' .. p.code, 'WARNING ' .. p.code .. ' compendium market data not found: ' .. p.data.market)
            p.marketDone = key
            return
        end
        products[products:GetArrayNum() + 1] = own.Products[1]
        log(p.code .. ' compendium added to the market (' .. own.Products[1].Price .. ')')
    end
    pcall(function() market:Restock(id, true, true) end)
    pcall(function() market:OnStockChanged() end)
    p.marketDone = key
end

-- ---------------------------------------------------------------- install
function M.install(ctx, list)
    deps = ctx
    for _, c in ipairs(list) do
        local data = c.storyData and c.storyData.compendium
        if data then
            local p = {c = c, code = c.code, data = data, key = c.key, frameOf = {}, ready = {}, untitled = {}}
            -- each denomination of the pack (in the order of its frames) gets the next face and back component
            local n = 0
            for _, f in ipairs(data.frames) do
                if not p.frameOf[f.tag] then n = n + 1; p.frameOf[f.tag] = {FRONT[n], BACK[n]} end
            end
            if n > #FRONT then
                log('WARNING ' .. c.code .. ': ' .. n .. ' denominations, the board has frames for ' .. #FRONT)
            elseif deps.valid(deps.loadClass(data.class)) then
                local path = data.class
                RegisterHook(path .. ':Find Component By Denomination', function(hctx, tag, side, component)
                    local board = deps.unwrap(hctx)
                    local names = p.frameOf[deps.tagName(tag) or '']
                    local name = names and names[deps.unwrap(side)]
                    if not name then return end
                    setup(p, board)
                    local comp = board[name]
                    if deps.valid(comp) then component:set(comp) end
                end)
                RegisterHook(path .. ':Initialize', function(hctx) setup(p, deps.unwrap(hctx)) end)
                -- only the pack's own bills
                RegisterHook(path .. ':CanHandleCombination', function(hctx, subject)
                    if hasTag(subject, p.key) == false then return false end
                end)
                packs[#packs + 1] = p
                ourTags[#ourTags + 1] = c.key
                log(c.code .. ' compendium: ' .. path .. ', ' .. n .. ' denominations')
            else
                log('WARNING ' .. c.code .. ' compendium class not found: ' .. data.class .. ' (is NewCurrency' .. c.code .. '_Story_P installed?)')
            end
        end
    end
    if #ourTags > 0 and deps.valid(deps.loadClass(GAME_CLASS)) then
        RegisterHook(GAME_CLASS .. ':CanHandleCombination', function(hctx, subject)
            for _, key in ipairs(ourTags) do
                if hasTag(subject, key) == true then return false end
            end
        end)
    end
    if #packs == 0 then return end
    -- the market (per world: a loaded save has a new market) and titles whose widget did not exist yet
    deps.every(2000, 'compendium', function()
        local world = deps.world()
        for _, p in ipairs(packs) do
            if world then addProduct(p, world) end
            for key, board in pairs(p.untitled) do
                if not deps.valid(board) or setTitle(p, board) then p.untitled[key] = nil end
            end
        end
    end)
end

return M
