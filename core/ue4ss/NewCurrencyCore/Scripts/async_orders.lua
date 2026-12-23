local H = require('UEHelpers')
local M = {}

local root = debug.getinfo(1, 'S').source:gsub('^@', ''):gsub('\\', '/'):match('^(.*)/Scripts/')
local billsField = 'Bills_4_3CE013D04AC208D09637099B3198F613'
local packsField = 'Packs_8_8772E5384CE77723BE839DB386DDA13C'
local packCountsField = 'DenominationSplit_7_0A67103E485B12B98917088A25241994'

local function names(array)
    local values = {}
    for i = 1, array:GetArrayNum() do values[i] = array[i] end
    return values
end

function M.install(ctx, blueprint)
    if not EngineTickAvailable or not root then return end
    local gate = root .. '/OrderAsync/gate.dll'
    local worker = root .. '/OrderAsync/worker.dll'
    local install = package.loadlib(gate, 'install_order_gate')
    local inside = package.loadlib(gate, 'order_gate_inside')
    local hold = package.loadlib(gate, 'order_gate_hold')
    local release = package.loadlib(gate, 'order_gate_release')
    local takeQuest = package.loadlib(gate, 'order_gate_take')
    local submit = package.loadlib(worker, 'start_order_plan')
    local takePlan = package.loadlib(worker, 'take_order_plan')
    if not (install and inside and hold and takeQuest and release and submit and takePlan) then return end

    local valid = ctx.valid
    local K = StaticFindObject('/Script/Engine.Default__KismetSystemLibrary')
    local library = StaticFindObject('/Script/Engine.Default__SubsystemBlueprintLibrary')
    local saveSubsystem = StaticFindObject('/Script/LucidCore.LucidSaveSubsystem')
    local questSubsystem = StaticFindObject('/Script/CashCleanerSim.QuestSubsystem')
    local Utils = StaticFindObject('/Script/CashCleanerSim.Default__InteractiveObjectUtils')
    local holderClass = StaticFindObject('/Script/Engine.ObjectLibrary')
    if not (valid(K) and valid(library) and valid(questSubsystem) and valid(saveSubsystem) and valid(holderClass)) then return end

    local holder = StaticConstructObject(holderClass, holderClass:GetOuter(), FName('NewCurrencyOrderReferences'), 0, 0x40000000)
    if not valid(holder) then return end
    holder.bUseWeakReferences = false
    local candidate, outer, job, replay
    local loop
    local function clear()
        if loop then CancelDelayedAction(loop); loop = nil end
        holder.Objects:Empty()
        release()
        candidate, outer, job, replay = nil, nil, nil, nil
    end

    if not install() then return end

    NotifyOnNewObject('/Script/CashCleanerSim.Quest', function(q)
        if not job and inside() then
            candidate, outer = q, nil
        end
        -- UE4SS 3.0.1 only pops boolean notification results. A leftover nil shifts later
        -- hook results, so FilterQuestType can receive a compendium's false instead of a tag.
        return false -- keep listening for the next quest
    end)

    RegisterHook(blueprint .. 'DetermineOuter', function(_, _, softClass, tags)
        if replay then
            softClass:set(replay.outer)
            local output = tags:get().GameplayTags
            output:Empty()
            for i, tag in ipairs(replay.outerTags) do output[i] = {TagName=tag} end
        elseif not job and valid(candidate) and inside() then
            local path = K:Conv_SoftClassReferenceToString(softClass:get()):ToString()
            if path == '' or path == 'None' then return end
            local output = tags:get().GameplayTags
            local recorded = {}
            for i = 1, output:GetArrayNum() do recorded[i] = output[i].TagName end
            outer = {path=path, tags=recorded}
        end
    end)

    RegisterHook(blueprint .. 'GetMaxVolume', function(_, _, exists, volume)
        if job and job.capturing and exists:get() then job.volume = math.floor(volume:get()+0.5) end
    end)
    RegisterHook(blueprint .. 'GetMaxInnerStates', function(_, _, exists, capacity, scale)
        if job and job.capturing and exists:get() then job.packCapacity,job.scale = capacity:get(),scale:get() end
    end)
    RegisterHook(blueprint .. 'SplitDenominationCounts', function(_, _, _, _, output)
        local state = replay or job
        if not state then return end
        if not state.capturing and not (replay and replay.row) then return end
        local splits = output:get()
        splits:Empty()
        if not replay then return end
        splits[1] = {}
        local row = splits[1]
        for i, count in ipairs(replay.row.bills) do
            if count > 0 then row[billsField]:Add({TagName=replay.tags[i]}, count) end
        end
        for index, pack in ipairs(replay.row.packs) do
            row[packsField][index] = {}
            local counts = row[packsField][index][packCountsField]
            for i, count in ipairs(pack) do
                if count > 0 then counts:Add({TagName=replay.tags[i]}, count) end
            end
        end
    end)
    RegisterHook(blueprint .. 'DetermineDenominationCounts', function(_, _, _, _, output)
        if not replay then return end
        local counts, remove = output:get(), {}
        counts:ForEach(function(key) remove[#remove+1] = key:get().TagName end)
        for _, tag in ipairs(remove) do counts:Remove({TagName=tag}) end
        if not replay.row then
            for i, count in ipairs(replay.counts) do
                counts:Add({TagName=replay.tags[i]}, count)
            end
        end
    end)

    local function appendSpawn(output, source)
        local index = output:GetArrayNum()+1
        output[index] = {}
        local target = output[index]
        target.objectClass = source.objectClass
        target.ObjectsCount.Min, target.ObjectsCount.Max = source.ObjectsCount.Min, source.ObjectsCount.Max
        target.ModifierRule = source.ModifierRule
        target.bShuffleComposition = source.bShuffleComposition
        source.Modifiers:ForEach(function(key, value)
            local range = value:get()
            target.Modifiers:Add({TagName=key:get().TagName}, {Min=range.Min, Max=range.Max})
        end)
        for i=1,source.Tags:GetArrayNum() do
            local observed = source.Tags[i]
            target.Tags[i] = {Selector=observed.Selector, Count=observed.Count}
            local gameplay = observed.Tags.GameplayTags
            local outTags = target.Tags[i].Tags.GameplayTags
            for j=1,gameplay:GetArrayNum() do outTags[j] = {TagName=gameplay[j].TagName} end
        end
        for i=1,source.CompositionGenerators:GetArrayNum() do
            target.CompositionGenerators[i] = source.CompositionGenerators[i]
        end
    end

    local function collect(req, list)
        for i=1,list:GetArrayNum() do
            local object = list[i]
            assert(valid(object), 'invalid starting object generator')
            local id = object:GetAddress()
            if not req.seen[id] then
                req.seen[id] = true
                req.generators[#req.generators+1] = object
                collect(req,object.CompositionGenerators)
            end
        end
    end

    local function materialize(req, row)
        req.row = row
        replay = req
        local gen = req.generator
        local mix,rare = gen.CurrencyMixProbability,gen.RareMoneyChance
        local coinMin,coinMax = gen.CoinsFillerRange.Min,gen.CoinsFillerRange.Max
        gen.CurrencyMixProbability,gen.RareMoneyChance = 0,0
        gen.CoinsFillerRange.Min,gen.CoinsFillerRange.Max = 0,0
        local ok, result = pcall(function()
            return gen:GenerateStartingMoney({TagName=req.currency}, req.amount, req.rules)
        end)
        replay,req.row = nil,nil
        gen.CurrencyMixProbability,gen.RareMoneyChance = mix,rare
        gen.CoinsFillerRange.Min,gen.CoinsFillerRange.Max = coinMin,coinMax
        assert(ok,result)
        local n = type(result)=='table' and #result or result:GetArrayNum()
        assert(n > 0 and (not row or n == 1), 'the engine did not materialize the planned containers')
        local output = req.quest.Info.StartingObjects
        for i=1,n do
            local entry = result[i]
            local source = entry.get and entry:get() or entry
            appendSpawn(output,source)
            collect(req,source.CompositionGenerators)
        end
    end

    local function publish(req)
        local qs = library:GetWorldSubsystem(req.world, questSubsystem)
        if not valid(qs) or not req.generator:ShouldGenerate() then return true end
        local instance = H.GetGameInstance()
        local save = library:GetGameInstanceSubsystem(instance,saveSubsystem)
        if not valid(save) or save.Phase ~= 0 then return end
        assert(req.quest.Info.StartingObjects:GetArrayNum() > 0, 'empty order delivery')
        local started = os.clock()
        local added = 0
        local commit, problem = pcall(function()
            for i, object in ipairs(req.generators) do
                save:RegisterSavable(object)
                added = i
            end
            qs:RegisterQuest(req.quest)
        end)
        local published = qs:FindQuestByIdPure(req.quest.QuestId)
        if not valid(published) or published:GetAddress() ~= req.quest:GetAddress() then
            -- These generators belong to this unpublished request.
            for i=added,1,-1 do save:UnregisterSavable(req.generators[i]) end
            error(commit and 'order registration failed' or problem)
        end
        req.log(('ORDER async %s value=%d notes=%d containers=%d via=%s longest build %.1fms register %.1fms over %.0fms'):format(
            req.code, req.amount.Value, req.total, req.quest.Info.StartingObjects:GetArrayNum(),
            req.plan and 'worker' or 'stock', req.longest, (os.clock()-started)*1000,
            (os.clock()-req.started)*1000))
        return true
    end

    local function unpackCounts(req)
        local counts = {}
        for i=1,#req.counts do
            local n
            n, req.cursor = string.unpack('<I4', req.plan, req.cursor)
            assert(n <= req.left[i], 'worker exceeded a denomination count')
            counts[i],req.left[i] = n,req.left[i]-n
        end
        return counts
    end

    local function poll(req)
        if not req.confirmed then
            if not takeQuest(req.address) then return true end
            req.confirmed,req.capturing = true,false
        end
        local instance = H.GetGameInstance()
        local current = valid(instance) and instance:GetWorld()
        if not valid(current) or not valid(req.world) or current:GetAddress() ~= req.world:GetAddress()
            or not valid(req.generator) or not valid(req.quest) then return true end
        if not req.startedBuild then
            req.startedBuild = true
            req.quest.Info.StartingObjects:Empty()
            if req.volume and req.packCapacity and req.scale then
                local gen = req.generator
                local minPacks,maxPacks = gen.MoneyPacksPercent.Min/100,gen.MoneyPacksPercent.Max/100
                local chance = gen.CreatePacksProbPercent/100
                local mix = 1
                if valid(Utils) and (Utils:HasValidationRule(req.rules, FName('packs')) or
                    Utils:HasValidationRule(req.rules, FName('no-chemical-stained'))) then
                    minPacks,maxPacks,chance = 0,0,0
                end
                for _, name in ipairs(req.rules) do
                    if name:ToString():match('^packs') then mix=0; break end
                end
                local bytes = string.pack('<I4I4I4I4I4dddddd' .. ('I4'):rep(#req.counts),
                    #req.counts,req.volume,req.packCapacity,mix,math.random(0,0xffffffff),req.scale,
                    gen.OuterFillPercent.Min/100,gen.OuterFillPercent.Max/100,minPacks,maxPacks,chance,table.unpack(req.counts))
                req.waiting = submit(bytes)
            end
        end

        if req.ready then return publish(req) end

        if req.waiting and not req.plan then
            req.plan = takePlan()
            if not req.plan and os.clock()-req.started < 2 then return end
            if req.plan then
                req.remaining,req.cursor = string.unpack('<I4',req.plan)
                req.left = {table.unpack(req.counts)}
                assert(req.remaining > 0 and req.remaining <= req.total, 'invalid worker row count')
            end
        end

        local started = os.clock()
        if req.plan then
            local packCount
            packCount,req.cursor = string.unpack('<I4',req.plan,req.cursor)
            assert(packCount <= req.total, 'invalid worker pack count')
            local row = {bills=unpackCounts(req), packs={}}
            for i=1,packCount do row.packs[i] = unpackCounts(req) end
            materialize(req,row)
            req.remaining = req.remaining-1
        else
            materialize(req,nil)
        end
        req.longest = math.max(req.longest,(os.clock()-started)*1000)
        if req.remaining and req.remaining > 0 then return end
        if req.plan then
            assert(req.cursor == #req.plan+1, 'trailing worker data')
            for _, left in ipairs(req.left) do assert(left == 0, 'worker omitted banknotes') end
        end
        req.ready = true
        return publish(req)
    end

    local function tick()
        if not job then clear(); return end
        local ok, done = pcall(poll,job)
        if not ok then
            job.log('ORDER async failed ' .. tostring(done))
            clear()
        elseif done then
            clear()
        end
    end

    ctx.log('ORDER async timed generator ready')
    return function(gen, pack, amount, rules, counts, total)
        if job or not outer or not inside() or not valid(candidate) or total > 1000000 then return end
        local world = gen:GetWorld()
        if not valid(world) then return end
        local owner = candidate:GetOuter()
        if not valid(owner) or owner:GetAddress() ~= gen:GetAddress() then return end
        local tags, snapshot, ours = {}, {}, {}
        for i, tag in ipairs(pack.denominationTags) do
            local n = counts:Find({TagName=tag})
            snapshot[i] = math.tointeger(type(n)=='userdata' and n:get() or n)
            if not snapshot[i] or snapshot[i] <= 0 then return end
            tags[i], ours[tag:ToString()] = tag, true
        end
        -- bills of another currency (the generator's currency mix, extra money): laid out with the pack's own, the way
        -- the game lays out both currencies of its own orders
        counts:ForEach(function(key, value)
            local name = key:get().TagName:ToString()
            if not ours[name] then
                local n = math.tointeger(value:get())
                if n and n > 0 then tags[#tags+1], snapshot[#snapshot+1] = FName(name), n end
            end
        end)
        local match = K:Conv_SoftClassPathToSoftClassRef(K:MakeSoftClassPath(outer.path))
        local req = {quest=candidate, address=candidate:GetAddress(), outer=match, outerTags=outer.tags, generator=gen,
            world=world, currency=pack.currency, code=pack.code:upper(), tags=tags,
            log=pack.log, rules=names(rules), amount={Value=amount.Value,SubValue=amount.SubValue},
            counts=snapshot,total=total,capturing=true,started=os.clock(),longest=0,generators={},seen={}}
        if not hold(req.address) then return end
        holder.Objects[1],job = candidate,req
        for _, tag in ipairs(req.tags) do counts:Remove({TagName=tag}) end
        loop = LoopInGameThreadAfterFrames(1,tick)
    end
end

return M
