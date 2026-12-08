-- Opt-in sampling of Lua heap growth in selected UE4SS callbacks.
-- Samples keep automatic collection suspended only for one callback. Nested callback
-- work is included in its outer sample; the original GC running state is restored.
local Profile = {}
Profile.__index = Profile

function Profile.new()
    return setmetatable({rows = {}, sampling = false}, Profile)
end

function Profile:wrap(name, fn)
    local row = {calls = 0, samples = 0, bytes = 0, maxBytes = 0, seconds = 0}
    self.rows[name] = row
    return function(...)
        row.calls = row.calls + 1
        if self.sampling or row.calls % 64 ~= 1 then return fn(...) end
        self.sampling = true
        local running = collectgarbage('isrunning')
        if running then collectgarbage('stop') end
        local before = collectgarbage('count')
        local start = os.clock()
        local ok, result = pcall(fn, ...)
        local growth = (collectgarbage('count') - before) * 1024
        if running then collectgarbage('restart') end
        self.sampling = false
        row.samples = row.samples + 1
        row.bytes = row.bytes + growth
        row.maxBytes = math.max(row.maxBytes, growth)
        row.seconds = row.seconds + os.clock() - start
        if not ok then error(result, 0) end
        return result
    end
end

function Profile:report(log)
    for name, row in pairs(self.rows) do
        if row.samples > 0 then
            log(('LUA HEAP %s calls=%d samples=%d bytes_per_sample=%.1f max_sample_bytes=%.0f ms_per_sample=%.3f')
                :format(name, row.calls, row.samples, row.bytes / row.samples,
                    row.maxBytes, 1000 * row.seconds / row.samples))
        end
    end
end

return Profile

