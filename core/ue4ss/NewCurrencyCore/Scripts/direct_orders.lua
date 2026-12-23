local AsyncOrders = require('async_orders')
local M = {}

local native = '/Script/CashCleanerSim.QuestGenerator:'
local blueprint = '/Game/Core/Quests/Generation/BP_QuestGenerator.BP_QuestGenerator_C:'
local typeTag = 'Quest.Type.ProvidePounds'
local sortActivity = '/Game/Core/Quests/Generation/Activities/BP_QuestActivity_SortPounds.'
local sortClass = sortActivity .. 'BP_QuestActivity_SortPounds_C'
local stockDenominations = {['5'] = true, ['10'] = true, ['20'] = true, ['50'] = true}
local kinds = {bills = true, packs = true, blocks = true}

local byMarker, byRule = {}, {}
local hooksReady, activity, pending, active, captureAsyncOrder

-- An order's money is an int32 in the game (FComplexValue.Value, DesiredMoneyValue): the generator picks the amount in
-- USD, PickMoneyCurrency picks the currency, and the amount converted by its rate is cut at 2 147 483 647. With a rate
-- of hundreds (AMD 385, KZT 450) and quest_ops multiplying the generator's ranges and its extra percent, late orders of
-- millions of dollars went over it and asked for 2 147 483 647 (2026-12-03, Discord; reproduced 2026-12-07: 1 180 000 USD
-- became 531 000 000 KZT, so 4 770 000 USD is the end for KZT). Such an order of ours is given a lower rate of its
-- currency for as long as it is made (the asked amount and the client's money are converted with it), so it asks for at
-- most ORDER_LIMIT; the rate is put back right after (restore). The rewards come from the order's USD difficulty.
-- The same way a pack's orders ask for a share of what the generator picks (currency.lua story.orderAmount, 1 = as the
-- game): LSD's notes are 1 to 5 dollars, and an order of 290 000 LSD was some 50 000 bills to sort (2026-12-07,
-- Discord), so its orders ask for half.
local ORDER_LIMIT = 2000000000

-- The generator's amounts are whole steps of 5000 USD (QuestGenerator.MoneyValueStep): at the game's rates (1 and 100)
-- an order of one note always asks for whole notes, and whole packs of 100 of them. At ours it may not: an AMD order of
-- 290 000 USD at 385 asked for 111 650 000 in 20 000 notes, 5582.5 of them (2026-12-15, Discord). Such an order gets
-- the rate nearest to its own at which the amount comes out whole (wholeRate below), for as long as it is made.
local function f32(x) return (string.unpack('<f', string.pack('<f', x))) end -- the game keeps rates and money as float

local function gcd(a, b)
    while b ~= 0 do a, b = b, a % b end
    return a
end

-- what the amount of an order must be a multiple of: the note of an order of one note, or the smallest note for one of
-- any of the pack's notes; times 100 for packs and blocks (whole packs, as the game's own orders)
local function orderUnit(pack, rules)
    local unit = 1
    pcall(function()
        local names = rules:get()
        for i = 1, names:GetArrayNum() do
            local r = byRule[names[i]:ToString()]
            if r and r.pack == pack then
                local u = math.tointeger((r.value or pack.smallest) * (r.kind == 'bills' and 1 or 100))
                if u and u > 0 then unit = unit // gcd(unit, u) * u end
            end
        end
    end)
    return unit
end

-- usd at a float rate comes out as total and no cents: the game multiplies in float and keeps the float nearest the
-- product (2026-12-15, hidden test: 295 000 USD at 382.237274 gave 112 759 992, not 112 759 995.88 or 112 760 000),
-- whole units below it and cents of what is over
local function exactAt(usd, rate, total)
    local x = f32(usd * rate)
    return x >= total and x - total < 0.005
end

-- At large amounts the game can only represent every 64th or 128th integer. Skip unreachable totals instead of
-- exhausting the search on them. At the small end, allow the nearest whole pack even outside the usual 20% band.
local function wholeRate(usd, rate, unit, limit)
    local exact = usd * rate
    local base = math.floor(exact / unit + 0.5)
    if base >= 1 and base * unit <= limit and exactAt(usd, f32(rate), base * unit) then return nil end
    local spacing = 1
    while exact * 0.8 >= 16777216 * spacing do spacing = spacing * 2 end
    local step = unit // gcd(unit, spacing) * spacing
    local below = math.floor(exact / step)
    local above = below + 1
    local radius = math.max(exact / 5, step)
    for _ = 1, 4002 do
        local total
        if below > 0 and exact - below * step <= above * step - exact then
            total, below = below * step, below - 1
        else
            total, above = above * step, above + 1
        end
        if math.abs(total - exact) > radius then break end
        if total <= limit then
            local r = f32(total / usd)
            if exactAt(usd, r, total) then return r, total end
        end
    end
end

local settingsCDO
local function setRate(pack, rate)
    settingsCDO = settingsCDO or StaticFindObject('/Script/CashCleanerSim.Default__ProjectSettings')
    settingsCDO.MoneyCurrencyConversionRate:Add({TagName = pack.currency}, rate)
end

local function restore()
    if not active then return end
    local state = active
    active = nil
    if state.lowered then pcall(setRate, state.pack, state.pack.rate) end
    for _, item in ipairs(state.rules) do item.object[item.field] = FName(item.value) end
    local gen = state.generator
    if state.picked and gen:IsValid() then
        gen.RareMoneyChance = state.rare
        gen.CoinsFillerRange.Min, gen.CoinsFillerRange.Max = state.minCoins, state.maxCoins
    end
end

local function prepare(gen, pack, started)
    local replacements = {}
    local function add(object, field)
        local original = object[field]:ToString()
        local kind, suffix = original:match('^(%a+)%-gbp(%d*)$')
        if not kinds[kind] then return end
        if suffix ~= '' and not stockDenominations[suffix] then return end
        -- The route's amount is scaled into the new currency. Use the pack's
        -- value-equivalent bills for specific objectives so the amount and
        -- required note count scale together.
        local value = pack.ruleDenominations[suffix] or ''
        replacements[#replacements + 1] = {object = object, field = field, value = original,
            replacement = pack.ruleNames[kind .. '-' .. pack.code .. value]}
    end
    for i = 1, activity.DefaultRulePool:GetArrayNum() do
        add(activity.DefaultRulePool[i], 'Rule')
    end
    for i = 1, activity.Routes:GetArrayNum() do
        local rules = activity.Routes[i].rules
        for j = 1, rules:GetArrayNum() do add(rules, j) end
    end
    assert(#replacements > 0, 'the money sorting activity has no currency rules')
    for _, item in ipairs(replacements) do assert(item.replacement, 'missing currency rule') end
    -- A candidate can be rejected without ever generating money. Leave shared generator settings alone until
    -- PickMoneyCurrency commits to our order. CF story shipments use the same generator between candidates.
    active = {generator = gen, pack = pack, rules = replacements, started = started}
    for _, item in ipairs(replacements) do item.object[item.field] = item.replacement end
end

local function installHooks(ctx)
    if hooksReady ~= nil then return hooksReady end
    hooksReady = false
    local override = ctx.loadClass(blueprint:sub(1, -2))
    local class = ctx.loadClass(sortClass)
    activity = StaticFindObject(sortActivity .. 'Default__BP_QuestActivity_SortPounds_C')
    assert(ctx.valid(override) and ctx.valid(class) and ctx.valid(activity), 'quest generation assets unavailable')
    ctx.retain(activity)

    -- The native filter receives the selected client's desired types before it
    -- builds any rules, objectives or money. The second tag identifies our
    -- client. The native filter sees only its normal activity category.
    RegisterHook(native .. 'FilterQuestType', function(_, types)
        restore()
        local tags = types:get().GameplayTags
        pending = nil
        if tags:GetArrayNum() ~= 2 or tags[1].TagName:ToString() ~= typeTag then return end
        local marker = tags[2].TagName:ToString()
        local pack = byMarker[marker]
        if not pack then return end
        pending = {marker = marker, pack = pack, started = os.clock()}
        tags:Empty()
        tags[1] = {TagName = FName(typeTag)}
    end, function(gen, types)
        local client = pending
        pending = nil
        if not client then return end
        local tags = types:get().GameplayTags
        tags[tags:GetArrayNum() + 1] = {TagName = FName(client.marker)}
        prepare(gen:get(), client.pack, client.started)
    end)

    RegisterHook(blueprint .. 'ValidationRulesToDenomination', function(_, rules, currency, denomination)
        local names = rules:get()
        local selected, specific
        for i = 1, names:GetArrayNum() do
            local rule = byRule[names[i]:ToString()]
            if rule then
                selected = rule.pack
                if rule.denomination then specific = rule.denomination end
            end
        end
        if selected then
            currency:set({TagName = selected.currency})
            denomination:set({TagName = specific or FName('None')})
        end
    end)

    -- The order's currency stays the client's. Currency Framework builds without the handshake (foreign.lua) took
    -- every order whose rules name a currency other than the game's four for one of theirs at random (2026-12-01: a
    -- RUB client's order came in that mod's currency). Hooks of one function run in the order they were registered
    -- and the last return value counts, so this one is registered again once the other mods have installed.
    -- An order of one note of ours (a route of the pound activity, "only 5 pounds", with our note in its place,
    -- exchange.bills) asks for as many notes as the game's route would, when our note is worth much less than the
    -- pound one: LSD puts 1, 2, 3 and 5 dollars in place of 5, 10, 20 and 50 pounds, so an order of ones was five
    -- times the notes of the game's (2026-12-07, Nexus: 230 000 LSD "all in 1s"). The share is our note's worth over
    -- the pound note's; at 0.75 and over (the other packs, whose notes match the pound ones) the amount stays.
    local function noteShare(pack, rules)
        local share = 1
        pcall(function()
            local names = rules:get()
            for i = 1, names:GetArrayNum() do
                local r = byRule[names[i]:ToString()]
                local pound = r and r.pack == pack and r.value and pack.templateValue[r.value]
                if pound and pack.rate then share = math.min(share, (r.value / pack.rate) / pound) end
            end
        end)
        if share >= 0.75 then return 1 end
        return share
    end
    local function guard(gen, moneyValue, rules)
        local state = active
        if not (state and gen:get():GetAddress() == state.generator:GetAddress()) then return end
        local pack = state.pack
        if not state.picked then
            local g = state.generator
            state.rare, state.minCoins, state.maxCoins = g.RareMoneyChance, g.CoinsFillerRange.Min, g.CoinsFillerRange.Max
            state.picked = true
            g.RareMoneyChance = 0
            g.CoinsFillerRange.Min, g.CoinsFillerRange.Max = 0, 0
        end
        local okV, usd = pcall(function() return moneyValue:get() end)
        local share = noteShare(pack, rules)
        if share ~= 1 and not pack.noteLogged then
            pack.noteLogged = true
            pack.log(('ORDER %s orders of one small note ask for the notes of the game\'s route (here %.0f%% of the amount)'):format(
                pack.code:upper(), share * 100))
        end
        local rate = pack.rate and pack.rate * pack.amount * share
        local known = okV and type(usd) == 'number' and usd > 0
        local over = known and rate and usd * rate > ORDER_LIMIT
        local wanted = over and ORDER_LIMIT / usd or rate
        local whole, total, unit
        if known and wanted and not state.lowered then
            unit = orderUnit(pack, rules)
            whole, total = wholeRate(usd, wanted, unit, ORDER_LIMIT)
        end
        if wanted and (over or whole or rate ~= pack.rate) and not state.lowered then
            local ok, err = pcall(setRate, pack, whole or wanted)
            if ok then
                state.lowered = true
                if over then
                    pack.log(('ORDER %s of %d USD would ask for %.0f %s, over the game\'s int32 money: it asks for %d'):format(
                        pack.code:upper(), usd, usd * rate, pack.code:upper(), ORDER_LIMIT))
                end
                if whole then
                    pack.log(('ORDER %s of %d USD asks for %d instead of %.0f: whole multiples of %d'):format(
                        pack.code:upper(), usd, total, usd * wanted, unit))
                end
            else
                pack.log('WARNING ORDER rate not changed for an order: ' .. tostring(err))
            end
        end
        return {TagName = pack.currency}
    end
    local guardPre, guardPost = RegisterHook(blueprint .. 'PickMoneyCurrency', guard)
    local reRegistered, since = false, os.clock()
    ctx.every(5000, 'order-currency-guard', function()
        if reRegistered or os.clock() - since < 20 then return end
        reRegistered = true
        pcall(UnregisterHook, blueprint .. 'PickMoneyCurrency', guardPre, guardPost)
        guardPre, guardPost = RegisterHook(blueprint .. 'PickMoneyCurrency', guard)
    end)

    RegisterHook(blueprint .. 'DetermineOuter', function(gen)
        local state = active
        if state and state.picked and gen:get():GetAddress() == state.generator:GetAddress() then state.layoutStarted = os.clock() end
    end)

    RegisterHook(blueprint .. 'DetermineDenominationCounts', function(gen, currency, amount, rules, output)
        local state = active
        if not state or not state.picked or gen:get():GetAddress() ~= state.generator:GetAddress() then return end
        local pack = state.pack
        if currency:get().TagName:ToString() ~= pack.tag then return end
        local counts = output:get()
        -- bills of another currency (the generator's currency mix) stay in the order, as extra money
        local foreignBills = 0
        counts:ForEach(function(key, value)
            local name = key:get().TagName:ToString()
            if name:sub(1, #pack.tag + 1) ~= pack.tag .. '.' then
                local v = value:get()
                foreignBills = foreignBills + (type(v) == 'number' and v or 0)
            end
        end)
        local bills = 0
        for _, tag in ipairs(pack.denominationTags) do
            local key = {TagName = tag}
            local old = counts:Find(key)
            if type(old) == 'userdata' then old = old:get() end
            if (old or 0) < pack.minimum then counts:Add(key, pack.minimum) end
            bills = bills + math.max(old or 0, pack.minimum)
        end
        state.plannedBills = bills
        state.layoutCounted = os.clock()
        if captureAsyncOrder then
            captureAsyncOrder(gen:get(), pack, amount:get(), rules:get(), counts, bills + foreignBills)
        end
    end)

    RegisterHook(blueprint .. 'GenerateStartingMoney', function(gen, currency, moneyValue)
        local state = active
        if not state or not state.picked or gen:get():GetAddress() ~= state.generator:GetAddress() then return end
        -- A direct story call bypasses PickMoneyCurrency. Never restore our settings inside another mod's
        -- generator snapshot: it would put our temporary values back after returning.
        local pack = state.pack
        if currency:get().TagName:ToString() ~= pack.tag then return end
        restore()
        local done = os.clock()
        local ok, value = pcall(function() return moneyValue:get().Value end)
        pack.log(('ORDER timing %s value=%s plannedBills=%s total=%.1fms layout=%s afterCounts=%s'):format(
            pack.code:upper(), tostring(ok and value or '?'), tostring(state.plannedBills or '?'),
            (done - state.started) * 1000,
            state.layoutStarted and ('%.1fms'):format((done - state.layoutStarted) * 1000) or '?',
            state.layoutCounted and ('%.1fms'):format((done - state.layoutCounted) * 1000) or '?'))
    end)
    -- A rejected candidate may return before the money function runs.
    ctx.every(50, 'direct-order-cleanup', restore)
    local ok, async = pcall(AsyncOrders.install, ctx, blueprint)
    if ok then captureAsyncOrder = async
    else ctx.log('ORDER async initialization failed ' .. tostring(async)) end
    hooksReady = true
    return true
end

function M.install(ctx)
    local data = ctx.data
    if not data.orderClients or #data.orderClients == 0 then return function() return true end end
    local K = StaticFindObject('/Script/Engine.Default__KismetSystemLibrary')
    local function load(path) -- through the engine, never StaticFindObject first (see loadPath in main.lua)
        local result = K:LoadAsset_Blocking(K:Conv_SoftObjPathToSoftObjRef(K:MakeSoftObjectPath(path)))
        assert(ctx.valid(result), 'missing order rule asset ' .. path)
        ctx.retain(result)
        return result
    end
    local rules = load('/Game/Core/Objects/System/DA_ValidationData.DA_ValidationData').rules
    local source = load(data.rulesAsset).rules
    local tag = ctx.currency.tag
    local code = ctx.currency.code:lower()
    local pack = {code = code, tag = tag, currency = FName(tag), denominations = ctx.currency.cfg.denominations,
        rate = tonumber(ctx.currency.cfg.ratePerUSD),
        denominationTags = {}, ruleNames = {}, minimum = data.orderSupply and data.orderSupply.minimumBillsPerDenomination or 0,
        ruleDenominations = data.exchange and data.exchange.bills or {}, log = ctx.log}
    -- the share of the generator's amount the pack's orders ask for (currency.lua story.orderAmount, 0.01 to 10)
    local amount = tonumber((ctx.options or {}).orderAmount) or 1
    if amount ~= amount or amount < 0.01 or amount > 10 then
        ctx.log('WARNING story.orderAmount ' .. tostring((ctx.options or {}).orderAmount) .. ' is outside 0.01-10: 1 is used')
        amount = 1
    end
    pack.amount = amount
    pack.smallest = math.huge
    for _, n in ipairs(pack.denominations) do pack.smallest = math.min(pack.smallest, tonumber(n)) end
    -- the pound note each note of ours stands in for on the routes of one note (noteShare)
    pack.templateValue = {}
    for pound, ours in pairs(pack.ruleDenominations) do pack.templateValue[tonumber(ours)] = tonumber(pound) end
    local registrations = {}
    for _, n in ipairs(pack.denominations) do
        pack.denominationTags[#pack.denominationTags + 1] = FName(tag .. '.' .. n)
    end
    for _, name in ipairs(data.rules) do
        local key = FName(name)
        if not rules:Contains(key) then
            local rule = assert(source:Find(key), 'missing order rule ' .. name)
            rules:Add(key, rule.get and rule:get() or rule)
        end
        local kind, n = name:match('^(%a+)%-' .. code .. '(%d*)$')
        if kinds[kind] then
            pack.ruleNames[name] = key
            registrations[name] = {pack = pack, denomination = n ~= '' and FName(tag .. '.' .. n) or nil, value = tonumber(n),
                kind = kind}
        end
    end
    for kind in pairs(kinds) do
        local root = kind .. '-' .. code
        assert(pack.ruleNames[root], 'missing order rule ' .. root)
        for _, n in ipairs(pack.denominations) do assert(pack.ruleNames[root .. n], 'missing order rule ' .. root .. n) end
    end
    assert(installHooks(ctx), 'direct order hooks unavailable')
    for name, rule in pairs(registrations) do byRule[name] = rule end
    local clients = {}
    for _, path in ipairs(data.orderClients) do clients[path] = true end
    for _, info in ipairs(data.randomClients or {}) do
        if clients[info.path] then byMarker[info.tag] = pack end
    end
    ctx.log('ORDER generator ready for ' .. ctx.currency.code
        .. (pack.amount ~= 1 and (', its orders ask for ' .. math.floor(pack.amount * 100 + 0.5) .. '% of the amount') or ''))
    return function(client, info)
        if not clients[info.path] then return true end
        local tags = client.DesiredQuestTypes.GameplayTags
        if tags:GetArrayNum() < 1 or tags[1].TagName:ToString() ~= typeTag then return false end
        if tags:GetArrayNum() == 1 then
            tags[2] = {TagName = FName(info.tag)}
        elseif tags:GetArrayNum() ~= 2 or tags[2].TagName:ToString() ~= info.tag then
            return false
        end
        return true
    end
end

return M
