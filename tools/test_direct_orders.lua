-- From the NewCurrency root: lua5.4 tools/test_direct_orders.lua
-- Exercise the installed callbacks with real story rules and a small stand-in for the shared UE generator.
local hooks, timers, rates = {}, {}, {}
local function array(t)
    t.GetArrayNum = function(self) return #self end
    t.Empty = function(self) for i = #self, 1, -1 do self[i] = nil end end
    return t
end
local function arg(v) return {get = function() return v end} end
local function name(v) return {ToString = function() return v end} end
local function tag(v) return {TagName = name(v)} end
local function f32(x) return (string.unpack('<f', string.pack('<f', x))) end
local function yes() return true end
local function noop() end
local function identity(_, v) return v end

-- UE4SS 3.0.1 pops a boolean from NotifyOnNewObject. Nil stays on the same stack
-- that handles CanHandleCombination and FilterQuestType. True removes the listener.
do
    local notify, inside
    local env = setmetatable({
        EngineTickAvailable = true,
        require = function(module) assert(module == 'UEHelpers'); return {} end,
        package = {loadlib = function(_, symbol)
            if symbol == 'order_gate_inside' then return function() return inside end end
            return yes
        end},
        StaticFindObject = function() return {GetOuter = noop} end,
        StaticConstructObject = function() return {} end,
        FName = name,
        RegisterHook = noop,
        NotifyOnNewObject = function(path, fn)
            assert(path == '/Script/CashCleanerSim.Quest')
            notify = fn
        end,
    }, {__index = _G})
    local async = assert(loadfile('core/ue4ss/NewCurrencyCore/Scripts/async_orders.lua', 't', env))()
    assert(async.install({valid = yes, log = noop}, 'QuestGenerator:'))
    for i = 1, 72 do
        inside = i % 2 == 0
        assert(notify({}) == false, 'quest notification must explicitly return false')
    end
end

local activity = {DefaultRulePool = array({{Rule = name('bills-gbp')}}), Routes = array({})}
local gen = {RareMoneyChance = 5, CurrencyMixProbability = 0.3, CoinsFillerRange = {Min = 1, Max = 4},
    IsValid = yes, GetAddress = function() return 7 end}
local settings = {MoneyCurrencyConversionRate = {Add = function(_, key, rate) rates[key.TagName:ToString()] = f32(rate) end}}
local system = {MakeSoftObjectPath = identity, Conv_SoftObjPathToSoftObjRef = identity,
    LoadAsset_Blocking = function() return {rules = {Contains = yes}} end}
local env = setmetatable({
    FName = name, require = function(module) assert(module == 'async_orders'); return {install = noop} end,
    StaticFindObject = function(path)
        if path:match('ProjectSettings$') then return settings end
        if path:match('KismetSystemLibrary$') then return system end
        assert(path:match('SortPounds_C$'))
        return activity
    end,
    RegisterHook = function(path, fn, post) hooks[path:match(':(%w+)$')] = fn; if post then hooks.post = post end end
}, {__index = _G})
local orders = assert(loadfile('core/ue4ss/NewCurrencyCore/Scripts/direct_orders.lua', 't', env))()
local count = 0
for _, code in ipairs({'RUB', 'PLN', 'AMD', 'KZT', 'UAH', 'BYN', 'LSD'}) do
    local dir = 'currencies/' .. code .. '/'
    local cfg, data = dofile(dir .. 'currency.lua'), dofile(dir .. 'story_data.lua')
    local currency = 'Object.Property.Denomination.' .. code
    orders.install({data = data, currency = {code = code, cfg = cfg, tag = currency}, options = cfg.story,
        loadClass = yes, valid = yes, retain = noop, log = noop,
        every = function(_, key, fn) timers[key] = fn end})
    rates[currency] = f32(cfg.ratePerUSD)
    local function prepare()
        local tags = array({tag('Quest.Type.ProvidePounds'), tag(data.randomClients[1].tag)})
        local types = arg({GameplayTags = tags})
        assert(hooks.FilterQuestType(arg(gen), types) == nil)
        assert(#tags == 1)
        assert(hooks.post(arg(gen), types) == nil)
        assert(#tags == 2 and activity.DefaultRulePool[1].Rule:ToString() == 'bills-' .. code:lower())
        assert(gen.RareMoneyChance == 5 and gen.CoinsFillerRange.Max == 4)
    end
    -- Rejected candidate, then another mod's direct shipment on the same generator.
    prepare()
    gen.RareMoneyChance = 0
    hooks.GenerateStartingMoney(arg(gen), arg(tag(currency .. '_1992')), arg({Value = 1200}))
    assert(gen.RareMoneyChance == 0)
    gen.RareMoneyChance = 5
    timers['direct-order-cleanup']()
    assert(activity.DefaultRulePool[1].Rule:ToString() == 'bills-gbp')
    for _, kind in ipairs({'bills', 'packs'}) do
        for _, suffix in ipairs({'', '5', '10', '20', '50'}) do
            local denom = data.exchange.bills[suffix]
            local unit = (denom or math.min(table.unpack(cfg.denominations))) * (kind == 'packs' and 100 or 1)
            local original = kind .. '-gbp' .. suffix
            local rules = array({name(original)})
            activity.Routes[1] = {rules = rules}
            for usd = 5000, 10000000, 5000 do
                prepare()
                assert(rules[1]:ToString() == kind .. '-' .. code:lower() .. (denom or ''))
                local picked = hooks.PickMoneyCurrency(arg(gen), arg(usd), arg(rules))
                assert(picked.TagName:ToString() == currency)
                assert(gen.RareMoneyChance == 0 and gen.CoinsFillerRange.Max == 0)
                local total = f32(usd * rates[currency])
                assert(total > 0 and total <= 2000000000 and total % unit < 0.005,
                    ('%s %s USD=%d total=%f unit=%d'):format(code, original, usd, total, unit))
                hooks.GenerateStartingMoney(arg(gen), arg(picked), arg({Value = total}))
                assert(rules[1]:ToString() == original and rates[currency] == f32(cfg.ratePerUSD))
                assert(gen.RareMoneyChance == 5 and gen.CoinsFillerRange.Min == 1 and gen.CoinsFillerRange.Max == 4)
                count = count + 1
            end
        end
    end
end
print(('PASS: %d orders, currency rules, rounding and generator restoration'):format(count))
