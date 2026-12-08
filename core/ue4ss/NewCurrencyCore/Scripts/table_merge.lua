-- The packs' rows in the game's tables of bills, currency symbols and materials when the copies of the function
-- libraries in use are not the core's (another mod's won: New Banknotes). TableMerge/table_merge.dll appends them to
-- the map literals in the bytecode of the loaded functions, once, at start (tools/TableMerge/table_merge.c), so the
-- game builds the full tables itself and no Lua hook runs on every call. Input and output are text files next to the
-- dll (merge_in.txt, merge_out.txt).
local M = {}

-- funcs: {{object = UFunction, kind = 'bills' | 'symbols' | 'materials', anchor = name index, rows = {lines}}}
-- returns {[function object's address] = {added = n, before = bytes, after = bytes} or {skip = reason}}, or nil and why
function M.run(root, funcs, dry)
    local dir = root .. '/TableMerge/'
    local dll = dir .. 'table_merge.dll'
    local probe = io.open(dll, 'rb')
    if not probe then return nil, 'TableMerge/table_merge.dll is not there' end
    probe:close()
    local merge, err = package.loadlib(dll, 'merge_tables')
    if not merge then return nil, 'table_merge.dll not loaded: ' .. tostring(err) end
    local lines = {dry and 'dry 1' or 'dry 0'}
    for _, f in ipairs(funcs) do
        lines[#lines + 1] = string.format('func %x %s %d', f.object:GetAddress(), f.kind, f.anchor)
        for _, row in ipairs(f.rows) do lines[#lines + 1] = row end
    end
    local input = io.open(dir .. 'merge_in.txt', 'w')
    if not input then return nil, 'merge_in.txt not written' end
    input:write(table.concat(lines, '\n'), '\n')
    input:close()
    merge()
    local output = io.open(dir .. 'merge_out.txt', 'r')
    if not output then return nil, 'no merge_out.txt' end
    local results = {}
    for line in output:lines() do
        local word, address, rest = line:match('^(%a+) (%x+) ?(.*)$')
        if word == 'ok' or word == 'dry' then
            local added, before, after = rest:match('^(%d+) (%d+) (%d+)')
            results[tonumber(address, 16)] = {added = tonumber(added), before = tonumber(before), after = tonumber(after),
                dry = word == 'dry', text = rest}
        elseif word == 'skip' then
            results[tonumber(address, 16)] = {skip = rest}
        else
            results.error = line
        end
    end
    output:close()
    return results
end

return M
