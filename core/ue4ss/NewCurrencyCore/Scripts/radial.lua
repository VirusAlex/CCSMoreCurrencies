-- A radial menu that is the game's own inventory wheel (W_InventoryManipulationScreen): it is pushed to the menu
-- layer the way the game opens it (LucidUISubsystem.PushWidgetToStackCast), so CommonUI gives it mouse, keyboard and
-- gamepad input as to the inventory: the stick points at an item (the wheel's own HandleStickInput), a click or the
-- gamepad's confirm button presses it, B / Esc / the inventory button close the wheel. When the wheel is activated it
-- builds its items from what the player holds; for our menu they are replaced at once (after BP_OnActivated) by
-- items made with its own CreateItem and CreateArrow, laid out on a full circle and given to it as its Items and
-- Arrows, so its hover, stick and arrow logic works on them. A press is seen in its OnItemClicked, the end in
-- BP_OnDeactivated.
-- The hooks only note what happened, the work is done by R.open and R.tick (the mod's loop). UE4SS 4.0 holds its Lua
-- lock during a hook and takes the same lock for every object the loading thread makes: an item that needed an asset
-- loaded inside a hook froze the game for good (2026-12-23).
-- Use: local R = require('radial'); R.setup{log = fn, retain = fn, loadClass = fn} (once, at install)
--      R.open{world = w, pc = pc, title = 'Currency', titleIcon = tex, items = {{label = 'USD', icon = tex, uv = nil}, ...},
--             current = 1, speed = 1.5 (of the appearance animation, 1 as the game), onPick = fn(i), onCancel = fn()}
--      R.tick() from a short loop; R.input('cancel'); R.hover(i) / R.pick(i) for tests.
local R = {}
local deps = {}
local SCREEN = '/Game/Core/UI/Inventory/W_InventoryManipulationScreen.W_InventoryManipulationScreen_C'
local LAYER = 'UI.Layer.Menu'
local TIMEOUT = 120 -- seconds: closed without a choice if it is somehow left open
local RADIUS, ARROW_RADIUS = 280, 160 -- as the wheel

local function valid(o) return o ~= nil and o:IsValid() end
local function log(msg) if deps.log then deps.log(msg) end end
local function unwrap(v) if type(v) == 'userdata' and v.get then local ok, r = pcall(v.get, v); if ok then return r end end; return v end
local function count(arr) local ok, n = pcall(function() return arr:GetArrayNum() end); return ok and n or 0 end
local function same(a, b) return valid(a) and valid(b) and a:GetAddress() == b:GetAddress() end

local menu -- {o, screen, items = {{item, arrow}}, active, built, picked, opened, cancel, closed}

function R.isOpen() return menu ~= nil end

-- the widget the screen's CreateItem / CreateArrow just added: the last child of its ring
local function created(screen, fn)
    local ring = screen.RingRoot
    local before = ring:GetChildrenCount()
    pcall(function() screen[fn](screen, {}) end)
    if ring:GetChildrenCount() <= before then pcall(function() screen[fn](screen) end) end
    local n = ring:GetChildrenCount()
    assert(n > before, fn .. ' added nothing')
    return ring:GetChildAt(n - 1)
end

-- a part of the texture only (uv = {x0, y0, x1, y1}, 0..1), drawn with the aspect of that part: the tile's image
-- is square, so it is stretched by its render scale (about the same area)
local function setRegion(img, uv)
    local r = img.Brush.UVRegion
    r.Min.X, r.Min.Y, r.Max.X, r.Max.Y = uv[1], uv[2], uv[3], uv[4]
    pcall(function() r.bIsValid = true end)
    pcall(function() r.IsValid = true end)
    local a = math.sqrt((uv[3] - uv[1]) / (uv[4] - uv[2]))
    img:SetRenderScale({X = 0.8 * a, Y = 0.8 / a})
end

-- possession: the index of the item's corner icon (1: the hand the wheel shows on what is in hand), nil for none
local function setLook(item, label, icon, possession, uv)
    pcall(function() item.Description:SetText(FText(label)) end)
    pcall(function()
        if possession then
            item.PossessionSwitcher:SetActiveWidgetIndex(possession)
            item.PossessionSwitcher:SetVisibility(3)
        else
            item.PossessionSwitcher:SetVisibility(1)
        end
    end)
    if icon then
        for _, img in ipairs({'Icon', 'Shadow'}) do
            pcall(function() item[img]:SetBrushFromTexture(icon, false) end)
            if uv then
                local ok, err = pcall(setRegion, item[img], uv)
                if not ok then log('WARNING radial icon region: ' .. tostring(err)) end
            end
        end
    end
    pcall(function() item.CounterBorder:SetVisibility(2) end) -- Hidden
    pcall(function() item.StickerIconRoot:SetVisibility(1) end) -- Collapsed
    pcall(function() item:SetInventoryCount(false, 0, false) end)
end

-- the activated wheel: its inventory items out, ours in
local function build(screen)
    local o = menu.o
    menu.screen, menu.built = screen, true
    for _, list in ipairs({'Items', 'Arrows'}) do
        local arr = screen[list]
        for i = 1, count(arr) do pcall(function() unwrap(arr[i]):RemoveFromParent() end) end
        pcall(function() arr:Empty() end)
    end
    pcall(function() screen.ManipulationDictionary:Empty() end)
    for _, part in ipairs({'InventoryPath', 'InventoryPathArrow'}) do
        pcall(function() screen[part]:SetVisibility(1) end)
    end
    pcall(function()
        local t = screen.ManipulationTarget
        setLook(t, o.title or '', o.titleIcon, nil, o.titleUV)
        t:SetVisibility(3) -- HitTestInvisible
    end)

    local n = #o.items
    local step = 360 / n
    -- the stick picks the item nearest to its direction (the wheel allows half a step around each)
    pcall(function() screen.AvailableArcSpace = 360 end)
    pcall(function() screen.DesiredArcStep = step end)
    local scale = 1 - 0.25 * math.max(0, math.min(1, n / 10 - 1))
    local items = {}
    for i, it in ipairs(o.items) do
        local angle = (i - 1) * step
        local rad = math.rad(angle)
        local dx, dy = math.sin(rad), -math.cos(rad) -- (0, -1) turned clockwise by angle, as the wheel
        local item = created(screen, 'CreateItem')
        local arrow = created(screen, 'CreateArrow')
        screen.Items[count(screen.Items) + 1] = item
        screen.Arrows[count(screen.Arrows) + 1] = arrow
        setLook(item, it.label, it.icon, i == o.current and 1 or nil, it.uv)
        pcall(function() item:SetRenderScale({X = scale, Y = scale}) end)
        pcall(function() item.Slot:SetPosition({X = dx * RADIUS, Y = dy * RADIUS - 20}) end)
        pcall(function() arrow:SetVisibility(3) end)
        pcall(function() arrow.Slot:SetPosition({X = dx * ARROW_RADIUS, Y = dy * ARROW_RADIUS}) end)
        pcall(function() arrow:SetRenderTransformAngle(angle) end)
        pcall(function() arrow:Update(i == o.current) end)
        pcall(function() arrow:SetHighlighted(false) end)
        items[i] = {item = item, arrow = arrow}
    end
    menu.items = items
    local cur = items[o.current or 1]
    if cur then pcall(function() cur.item:SetFocus() end) end -- a gamepad starts on the current choice
    -- the wheel's appearance (its Show animation, 0.35 s, started in BP_OnActivated) played faster
    if o.speed and o.speed ~= 1 then
        local ok, err = pcall(function() screen:SetPlaybackSpeed(screen.Show, o.speed) end)
        if not R.speedLogged then
            R.speedLogged = true
            log(ok and ('radial menu: appears at x' .. o.speed .. ' speed') or ('WARNING radial menu animation speed: ' .. tostring(err)))
        end
    end
end

local function finish()
    local m = menu
    menu = nil
    if not m then return end
    local fn = m.picked and m.o.onPick or m.o.onCancel
    if fn then
        local ok, err = pcall(fn, m.picked)
        if not ok then log('WARNING radial menu choice: ' .. tostring(err)) end
    end
end

local function close()
    if menu and valid(menu.screen) then
        local ok = pcall(function() menu.screen:DeactivateWidget() end)
        if ok and not (menu and menu.closed) then return end -- its end comes later (R.tick)
    end
    finish()
end

local function buildOnce()
    if menu.built or not menu.active then return end
    local ok, err = pcall(build, menu.screen)
    if not ok then log('WARNING radial menu not built: ' .. tostring(err)); menu.cancel = true end
end

R.close = close

function R.setup(t)
    for k, v in pairs(t) do deps[k] = v end
    local cls = deps.loadClass and deps.loadClass(SCREEN) or StaticFindObject(SCREEN)
    if not valid(cls) then log('WARNING radial menu: the inventory wheel class was not found'); return false end
    RegisterHook(SCREEN .. ':BP_OnActivated', function(ctx)
        local screen = unwrap(ctx)
        if not menu or (menu.screen and not same(menu.screen, screen)) then return end -- the player's own wheel
        menu.screen, menu.active = screen, true
    end)
    RegisterHook(SCREEN .. ':BP_OnDeactivated', function(ctx)
        if menu and same(menu.screen, unwrap(ctx)) then menu.closed = true end
    end)
    RegisterHook(SCREEN .. ':OnItemClicked', function(ctx, button)
        if not menu or not same(menu.screen, unwrap(ctx)) then return end
        local b = unwrap(button)
        for i, e in ipairs(menu.items or {}) do
            if same(e.item, b) then menu.picked = i end
        end
        if menu.picked then menu.cancel = true end -- closed on the next tick, outside the button's own call
    end)
    return true
end

function R.open(o)
    if menu then return false end
    local cls = deps.loadClass and deps.loadClass(SCREEN) or StaticFindObject(SCREEN)
    assert(valid(cls), 'wheel widget class not found')
    local SBL = StaticFindObject('/Script/Engine.Default__SubsystemBlueprintLibrary')
    local ui = SBL:GetLocalPlayerSubSystemFromPlayerController(o.pc, StaticFindObject('/Script/LucidUI.LucidUISubsystem'))
    assert(valid(ui), 'LucidUISubsystem not found')
    menu = {o = o, opened = os.clock()}
    local ok, screen = pcall(function() return ui:PushWidgetToStackCast(cls, {TagName = FName(LAYER)}) end)
    if not ok or not valid(screen) then
        menu = nil
        error('the wheel was not pushed: ' .. tostring(screen))
    end
    if deps.retain then deps.retain(screen) end
    menu.screen = menu.screen or screen
    buildOnce()
    return true
end

function R.tick()
    local m = menu
    if not m then return end
    if m.closed or not valid(m.screen) then finish(); return end
    buildOnce()
    if m.cancel or os.clock() - m.opened > TIMEOUT then m.cancel = false; close() end
end

-- from key binds (any thread): handled on the next tick
function R.input(what)
    if menu and what == 'cancel' then menu.cancel = true end
end

-- for tests: point at an item (focus, as the stick does) or press it
function R.hover(i)
    local e = menu and menu.items and menu.items[i]
    if e then pcall(function() e.item:SetFocus() end) end
end
function R.pick(i)
    local e = menu and menu.items and menu.items[i]
    if e then pcall(function() menu.screen:OnItemClicked(e.item) end) end
end

return R
