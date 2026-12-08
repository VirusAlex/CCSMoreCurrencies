-- Story chain of a currency pack (one install per pack; data from the pack's story_data.lua, assets in
-- its NewCurrency<CODE>_Story_P; the ruble's chain is "Ivan and Nikolai").
--
-- The game keeps the progress itself: finished quests are stored by their Quest.Specific.* tag
-- (QuestSubsystem.FinishedQuests) and one-off events in WorldStateSubsystem.WorldEvents, both in the
-- save. Every few seconds this module looks at that state and does the next step, as the game mode
-- does for the pound chain: register the next quest preset, 200-300 s after the previous one was
-- delivered; after the last quest, the reveal message and the next ones; from then on the pack's order
-- clients (Ivan and Nikolai for the ruble) are regular clients of the quest generator.
local M = {}

-- Collect unique paths across both dialogue maps once per world. Stop each batch after
-- its budget, so a slow synchronous asset probe never runs back-to-back with another one.
function M.installChatCleanup(ctx, packs)
    local codes = {}
    for _, c in ipairs(packs) do
        local story = c.cfg.story or {}
        if c.storyData and c.storyData.quests and #c.storyData.quests > 0 and story.enabled ~= false then
            codes[c.code] = true
        end
    end
    if not next(codes) then return function() return true end end

    local K, state
    local function pathOf(ref)
        local ok, path = pcall(function() return K:Conv_SoftObjectReferenceToString(ref):ToString() end)
        if not ok or type(path) ~= 'string' then return nil end
        local code = path:match('^/Game/Mods/NewCurrency([^/]+)/')
        return code and codes[code] and path or nil
    end

    local function collect(ds)
        local paths, seen = {}, {}
        local function add(ref)
            local path = pathOf(ref)
            if path and not seen[path] then
                paths[#paths + 1] = path
                seen[path] = true
            end
        end
        ds.ChartStates:ForEach(function(_, v)
            local chart = v:get()
            add(chart.Chart)
            add(chart.ClientOverride)
        end)
        ds.DialoguesByClient:ForEach(function(k) add(k:get()) end)
        return paths
    end

    local function dropRemovedChats(ds, missing)
        local drop, dropN, charts = {}, 0, {}
        local function id(g) return string.format('%d:%d:%d:%d', g.A, g.B, g.C, g.D) end
        local function mark(g)
            local k = id(g)
            if not drop[k] then drop[k] = {A = g.A, B = g.B, C = g.C, D = g.D}; dropN = dropN + 1 end
        end
        ds.ChartStates:ForEach(function(k, v)
            local st = v:get()
            local path = pathOf(st.Chart)
            if not missing[path] then path = pathOf(st.ClientOverride) end
            if missing[path] then
                mark(k:get())
                charts[#charts + 1] = path:match('[^.]+$') or path
            end
        end)
        local clients, names = {}, {}
        ds.DialoguesByClient:ForEach(function(k, v)
            local client = k:get()
            local path = pathOf(client)
            if missing[path] then
                clients[#clients + 1] = client
                names[#names + 1] = path:match('[^.]+$') or path
                local ids = v:get().Ids
                for i = 1, ids:GetArrayNum() do mark(ids[i]) end
            end
        end)
        if dropN == 0 and #clients == 0 then return end
        for _, g in pairs(drop) do
            ds.ChartStates:Remove(g)
            pcall(function() ds.TypingTimerIds:Remove(g) end)
        end
        for _, c in ipairs(clients) do ds.DialoguesByClient:Remove(c) end
        local function filter(arr)
            local keep = {}
            local size = arr:GetArrayNum()
            for i = 1, size do
                local g = arr[i]
                if not drop[id(g)] then keep[#keep + 1] = {A = g.A, B = g.B, C = g.C, D = g.D} end
            end
            if #keep == size then return end
            arr:Empty()
            for i, g in ipairs(keep) do arr[i] = g end
        end
        ds.DialoguesByClient:ForEach(function(_, v) filter(v:get().Ids) end)
        filter(ds.PendingDialogues)
        filter(ds.ActiveDialogues)
        filter(ds.UnreadDialogues)
        ctx.log(string.format('STORY removed from the save %d chats the mod no longer has (%s)%s',
            dropN, table.concat(charts, ' '), #names > 0 and ('; missing clients: ' .. table.concat(names, ' ')) or ''))
    end

    ctx.every(500, 'story-dialogues', function()
        local gm = ctx.find('BP_TheMainGameMode_C')
        if not ctx.valid(gm) then state = nil; return end
        local world = gm:GetWorld()
        if not ctx.valid(world) or not ctx.valid(ctx.find('BP_GameplayPlayerState_C')) then return end
        local key = world:GetAddress()
        if state and state.key == key and state.done then return end
        local ds = ctx.service('DialogueSubsystem', world)
        if not ctx.valid(ds) then return end
        local subsystem = ds:GetAddress()
        if not state or state.key ~= key or state.subsystem ~= subsystem then
            K = K or StaticFindObject('/Script/Engine.Default__KismetSystemLibrary')
            if not ctx.valid(K) then K = nil; return end
            state = {key = key, subsystem = subsystem, paths = collect(ds), index = 1, missing = {}, probes = 0, ms = 0}
        end
        local deadline = os.clock() + 0.002
        for _ = 1, 8 do
            local path = state.paths[state.index]
            if not path then
                if next(state.missing) then
                    local ok, err = pcall(dropRemovedChats, ds, state.missing)
                    if not ok then ctx.log('ERROR STORY removing obsolete chats: ' .. tostring(err)) end
                end
                ctx.log(string.format('STORY checked %d unique chat assets (%d blocking probes, %.0f ms total)',
                    #state.paths, state.probes, state.ms))
                state = {key = key, done = true}
                return
            end
            state.index = state.index + 1
            -- The engine resolves this full soft path and reuses a loaded asset. StaticFindObject
            -- first would also scan the large UObject table for every unresolved path.
            local begin = os.clock()
            local ok, asset = pcall(function()
                return K:LoadAsset_Blocking(K:Conv_SoftObjPathToSoftObjRef(K:MakeSoftObjectPath(path)))
            end)
            state.probes = state.probes + 1
            state.ms = state.ms + (os.clock() - begin) * 1000
            if ok and not ctx.valid(asset) then state.missing[path] = true end
            if os.clock() >= deadline then return end
        end
    end)
    return function(key) return state and state.key == key and state.done end
end

function M.install(ctx)
    local D = ctx.data
    if not D or not D.quests or #D.quests == 0 then return end
    local log, valid, unwrap, service, retain = ctx.log, ctx.valid, ctx.unwrap, ctx.service, ctx.retain
    local opts = ctx.options or {}
    local startReputation = opts.startReputation or D.startReputation

    local K -- KismetSystemLibrary
    local function soft(path)
        K = K or StaticFindObject('/Script/Engine.Default__KismetSystemLibrary')
        return K:Conv_SoftObjPathToSoftObjRef(K:MakeSoftObjectPath(path))
    end
    local loaded = {} -- assets found once stay (retained)
    local function load(path)
        local o = loaded[path]
        if o ~= nil and valid(o) then return o end
        -- through the engine, never StaticFindObject first: for an asset not loaded yet UE4SS walks every UObject, and
        -- in a big save that walk crashed the game (2026-12-02; see loadPath in main.lua)
        local okL, got = pcall(function()
            local ref = soft(path) -- sets K
            return K:LoadAsset_Blocking(ref)
        end)
        o = okL and got or nil
        if valid(o) then retain(o); loaded[path] = o end
        return valid(o) and o or nil
    end
    local function tag(name) return {TagName = FName(name)} end
    local function now() return os.clock() end
    local function pick(range) return range[1] + math.random() * (range[2] - range[1]) end

    -- per world (a loaded save is a new world): last seen quest states and pending timers
    local st = {}

    local function reputation()
        local ps = ctx.find('BP_GameplayPlayerState_C')
        if not valid(ps) then return nil end
        return ps.ReputationLevel
    end

    -- 'finished' | 'active' | 'none'
    local function questState(qs, q)
        local ok, finished = pcall(function() return qs:FindFinishedQuestByTag({}, tag(q.tag)) end)
        if ok and finished then return 'finished' end
        local okA, quest = pcall(function() return qs:FindQuestByTag(tag(q.tag)) end)
        if okA and valid(quest) then
            local okS, s = pcall(function() return quest:GetState() end)
            if okS and s == 2 then return 'finished' end
            return 'active'
        end
        return 'none'
    end

    local function event(ws, name)
        local ok, res = pcall(function() return ws:WasWorldEventRegistered(tag(name)) end)
        return ok and res == true
    end

    local function updateRules(qs, q)
        if not q.rules then return end
        local quest = qs:FindQuestByTag(tag(q.tag))
        if not valid(quest) then return end
        for i = 1, quest.Objectives:GetArrayNum() do
            local o = quest.Objectives[i]
            if valid(o) then
                local have = {}
                for j = 1, o.ValidationRules:GetArrayNum() do have[#have + 1] = o.ValidationRules[j]:ToString() end
                if table.concat(have, ',') ~= table.concat(q.rules, ',') then
                    local list = {}
                    for _, r in ipairs(q.rules) do list[#list + 1] = FName(r) end
                    o:SetValidationRules(list)
                    log('STORY quest ' .. q.id .. ': rules ' .. table.concat(have, ', ') .. ' -> ' .. table.concat(q.rules, ', '))
                end
            end
        end
    end

    local function registerQuest(qs, q)
        if not load(q.preset) then log('ERROR STORY quest preset not loaded: ' .. q.preset); return false end
        local ok, err = pcall(function() qs:RegisterQuestPreset(soft(q.preset)) end)
        log(ok and ('STORY quest ' .. q.id .. ' registered') or ('ERROR STORY registering ' .. q.id .. ': ' .. tostring(err)))
        return ok
    end

    local function startMessage(world, ws, m)
        if not load(m.chart) or not load(m.client) then log('ERROR STORY message assets not loaded: ' .. m.id); return false end
        local ds = service('DialogueSubsystem', world)
        if not valid(ds) then return false end
        local ok, err = pcall(function() ds:StartDialogue(soft(m.chart), soft(m.client)) end)
        if not ok then log('ERROR STORY message ' .. m.id .. ': ' .. tostring(err)); return false end
        ws:RegisterWorldEvent(tag(m.event))
        log('STORY message ' .. m.id .. ' sent')
        return true
    end

    -- After the reveal the pack's order clients join the clients the quest generator picks from.
    local function addClients(world)
        local cs = service('ClientSubsystem', world)
        if not valid(cs) then return end
        for _, c in ipairs(D.randomClients) do
            local obj = load(c.path)
            if obj and ctx.prepareOrderClient and ctx.prepareOrderClient(obj, c) then
                local present = false
                for i = 1, cs.Clients:GetArrayNum() do
                    if unwrap(cs.Clients[i]) == obj or (valid(cs.Clients[i]) and cs.Clients[i]:GetFullName() == obj:GetFullName()) then present = true end
                end
                if not present then
                    obj.MinDarkNetLevel = c.minLevel
                    obj.GeneratorPickWeight = c.weight
                    cs.Clients[cs.Clients:GetArrayNum() + 1] = obj
                    pcall(function() cs.ClientsMap:Add(tag(c.tag), obj) end)
                    log('STORY client ' .. c.tag .. ' joined the quest generator')
                end
            end
        end
    end

    local function tick()
        local gm = ctx.find('BP_TheMainGameMode_C')
        if not valid(gm) then return end
        local world = gm:GetWorld()
        local key = world:GetAddress()
        if not ctx.chatsReady(key) then return end
        local qs, ws = service('QuestSubsystem', world), service('WorldStateSubsystem', world)
        if not valid(qs) or not valid(ws) then return end
        if st.world ~= key then st = {world = key, states = {}, due = {}}; log('STORY watching the chain in this world') end
        local rep = reputation()
        if not rep then return end

        -- a chain marked done (its last world event, also set by an earlier edition of the story) gets no more
        -- quests or messages; its order clients still join
        if D.doneEvent and D.doneEvent ~= '' and event(ws, D.doneEvent) then
            if not st.doneLogged then st.doneLogged = true; log('STORY chain done in this world') end
            if event(ws, D.unlockEvent) or D.unlockEvent == D.doneEvent then addClients(world) end
            return
        end

        -- quests: at most one of the chain at a time, in order
        local states, active, nextIdx = {}, nil, nil
        for i, q in ipairs(D.quests) do
            states[i] = questState(qs, q)
            if states[i] == 'active' then active = i end
            if states[i] == 'none' and not nextIdx then nextIdx = i end
            if st.states[i] == 'active' and states[i] == 'finished' then
                st.justFinished = true
                log('STORY quest ' .. q.id .. ' delivered')
            end
        end
        st.states = states
        -- a quest taken before a mod update keeps the rules it was given: bring them up to date
        if active and not (st.rulesChecked or {})[active] then
            st.rulesChecked = st.rulesChecked or {}
            st.rulesChecked[active] = true
            pcall(updateRules, qs, D.quests[active])
        end
        if not active and nextIdx and rep >= startReputation then
            local due = st.due['quest']
            if not due or due.idx ~= nextIdx then
                local delay = nextIdx == 1 and D.firstDelay or (st.justFinished and D.delayBetween or D.resumeDelay)
                local s = pick(delay)
                st.due['quest'] = {idx = nextIdx, at = now() + s}
                log(string.format('STORY next quest %s in %d s (reputation %d)', D.quests[nextIdx].id, math.floor(s), rep))
            elseif now() >= due.at then
                st.due['quest'] = nil
                st.justFinished = false
                if registerQuest(qs, D.quests[nextIdx]) then
                    st.states[nextIdx] = 'active'
                    if nextIdx == 1 then ws:RegisterWorldEvent(tag('World.Event.' .. ctx.currency.code .. '.Started')) end
                end
            end
        end

        -- messages after the chain
        for _, m in ipairs(D.messages) do
            if not event(ws, m.event) then
                local ready = (m.afterQuest ~= '' and (function()
                    for i, q in ipairs(D.quests) do if q.tag == m.afterQuest then return states[i] == 'finished' end end
                end)()) or (m.afterEvent ~= '' and event(ws, m.afterEvent))
                if ready then
                    local due = st.due[m.id]
                    if not due then
                        local s = pick(m.delay)
                        st.due[m.id] = {at = now() + s}
                        log(string.format('STORY message %s in %d s', m.id, math.floor(s)))
                    elseif now() >= due.at then
                        st.due[m.id] = nil
                        startMessage(world, ws, m)
                    end
                end
            end
        end

        if event(ws, D.unlockEvent) then addClients(world) end
    end

    ctx.every(5000, 'story-' .. ctx.currency.code, function() -- never LoopInGameThreadWithDelay from here: see every() in main.lua
        local ok, err = pcall(tick)
        if not ok then ctx.logOnce('story-tick', 'ERROR STORY tick: ' .. tostring(err)) end
    end)

    log(string.format('STORY chain of %d quests from reputation %d', #D.quests, startReputation))
end

return M
