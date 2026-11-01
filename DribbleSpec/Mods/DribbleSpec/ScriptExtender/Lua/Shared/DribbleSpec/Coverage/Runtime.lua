-- Coverage runtime (`__C` in coverage chunks): records the statement probes that ran.
-- Pure Lua: no Ext, io, os, or package, so the host tests load this same file.

---@class CoverageRuntime
---@field hits table<integer, true> probe ids hit since the last Take
local R = { hits = {} }

---@param id integer
function R.L(id)
    R.hits[id] = true
end

--- Returns the sorted probe ids hit since the last call and starts a new set.
---@return integer[]
function R.Take()
    local ids = {}
    for id in pairs(R.hits) do
        table.insert(ids, id)
    end
    table.sort(ids)
    R.hits = {}
    return ids
end

return R
