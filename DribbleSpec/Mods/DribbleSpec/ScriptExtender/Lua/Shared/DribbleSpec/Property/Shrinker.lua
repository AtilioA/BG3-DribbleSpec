--- Choice-stream shrinker for property-based tests.

local Shrinker = {}

local FRAMEWORK_PATH_MARKERS = {
    "DribbleSpec/Expect/",
    "DribbleSpec/Property/",
    "DribbleSpec/Runner/",
    "DribbleSpec/Runtime/",
    "DribbleSpec/Internal/",
}

local CHUNK_SIZES = { 8, 4, 2, 1 }

---@param path string
---@return boolean
local function isFrameworkFrame(path)
    local normalized = path:gsub("\\", "/")
    if normalized:sub(1, 2) == "[C" then return true end
    for i = 1, #FRAMEWORK_PATH_MARKERS do
        if normalized:find(FRAMEWORK_PATH_MARKERS[i], 1, true) ~= nil then return true end
    end
    return false
end

--- Extracts the first non-framework source file and line from a Lua traceback string.
---@param traceback any
---@return string|nil
function Shrinker.ExtractFailureSite(traceback)
    if type(traceback) ~= "string" then return nil end
    local tbStart = traceback:find("stack traceback:", 1, true)
    if not tbStart then return nil end

    local body = traceback:sub(tbStart)
    for line in body:gmatch("[^\r\n]+") do
        local source, lineNum = line:match("^%s*(.-):(%d+):")
        if source ~= nil and lineNum ~= nil and not isFrameworkFrame(source) then
            local normalized = source:gsub("\\", "/")
            return normalized .. ":" .. lineNum
        end
    end
    return nil
end

--- Returns true when choice stream a is strictly smaller than b (shorter first, then lexicographical).
---@param a integer[]
---@param b integer[]
---@return boolean
function Shrinker.IsStrictlySmaller(a, b)
    if #a ~= #b then return #a < #b end
    for i = 1, #a do
        if a[i] ~= b[i] then return a[i] < b[i] end
    end
    return false
end

---@param choices integer[]
---@param startIndex integer
---@param endIndex integer
---@return integer[]
local function deleteRange(choices, startIndex, endIndex)
    local out = {}
    for i = 1, startIndex - 1 do
        out[#out + 1] = choices[i]
    end
    for i = endIndex + 1, #choices do
        out[#out + 1] = choices[i]
    end
    return out
end

---@param choices integer[]
---@param startIndex integer
---@param endIndex integer
---@return integer[]|nil
local function zeroRange(choices, startIndex, endIndex)
    local changed = false
    local out = {}
    for i = 1, #choices do
        local v = choices[i]
        if i >= startIndex and i <= endIndex and v ~= 0 then
            out[i] = 0
            changed = true
        else
            out[i] = v
        end
    end
    if not changed then return nil end
    return out
end

---@param choices integer[]
---@param index integer
---@param newValue integer
---@return integer[]
local function replaceAt(choices, index, newValue)
    local out = {}
    for i = 1, #choices do
        out[i] = choices[i]
    end
    out[index] = newValue
    return out
end

---@param spans table[]
---@param maxLen integer
---@return { startIndex: integer, endIndex: integer }[]
local function collectOrderedSpans(spans, maxLen)
    local seen = {}
    local list = {}
    for i = 1, #spans do
        local span = spans[i]
        if
            span.closed == true
            and span.startIndex >= 1
            and span.endIndex >= span.startIndex
            and span.endIndex <= maxLen
        then
            local key = tostring(span.startIndex) .. ":" .. tostring(span.endIndex)
            if not seen[key] then
                seen[key] = true
                list[#list + 1] = { startIndex = span.startIndex, endIndex = span.endIndex }
            end
        end
    end
    table.sort(list, function(a, b)
        local lenA = a.endIndex - a.startIndex
        local lenB = b.endIndex - b.startIndex
        if lenA ~= lenB then return lenA > lenB end
        return a.startIndex < b.startIndex
    end)
    return list
end

---@param state table
---@param candidate integer[]
---@return boolean
local function tryCandidate(state, candidate)
    if state.stopped or state.attempts >= state.maxShrinks then
        state.stopped = true
        return false
    end
    if not Shrinker.IsStrictlySmaller(candidate, state.bestChoices) then return false end

    state.attempts = state.attempts + 1
    local res = state.runReplay(candidate)
    if res.restoreErrors and #res.restoreErrors > 0 then
        state.restoreErrors = res.restoreErrors
        state.stopped = true
        return false
    end
    if
        res.status ~= "failed"
        or Shrinker.ExtractFailureSite(res.error) ~= state.targetSite
        or not Shrinker.IsStrictlySmaller(res.choices, state.bestChoices)
    then
        return false
    end

    state.accepted = state.accepted + 1
    state.bestChoices = res.choices
    state.bestSpans = res.spans
    state.bestDraws = res.draws
    state.bestError = res.error
    return true
end

---@param state table
---@return boolean
local function passSpanDeletions(state)
    local spans = collectOrderedSpans(state.bestSpans, #state.bestChoices)
    for i = 1, #spans do
        if state.stopped then return false end
        local span = spans[i]
        if tryCandidate(state, deleteRange(state.bestChoices, span.startIndex, span.endIndex)) then return true end
    end
    return false
end

---@param state table
---@return boolean
local function passChunkDeletions(state)
    local len = #state.bestChoices
    for c = 1, #CHUNK_SIZES do
        local size = CHUNK_SIZES[c]
        if size <= len then
            for i = 1, len - size + 1, size do
                if state.stopped then return false end
                if tryCandidate(state, deleteRange(state.bestChoices, i, i + size - 1)) then return true end
            end
        end
    end
    return false
end

---@param state table
---@return boolean
local function passSpanZeroing(state)
    local spans = collectOrderedSpans(state.bestSpans, #state.bestChoices)
    for i = 1, #spans do
        if state.stopped then return false end
        local span = spans[i]
        local candidate = zeroRange(state.bestChoices, span.startIndex, span.endIndex)
        if candidate ~= nil and tryCandidate(state, candidate) then return true end
    end
    return false
end

---@param state table
---@param index integer
---@return boolean, boolean
local function binaryReduceIndex(state, index)
    local val = state.bestChoices[index]
    if val == nil or val <= 0 then return false, false end

    if tryCandidate(state, replaceAt(state.bestChoices, index, 0)) then return true, true end
    if state.stopped then return false, false end

    local reduced = false
    local lo = 0
    local hi = val
    while lo + 1 < hi and not state.stopped do
        local mid = lo + ((hi - lo) // 2)
        local prevLen = #state.bestChoices
        if tryCandidate(state, replaceAt(state.bestChoices, index, mid)) then
            reduced = true
            if #state.bestChoices ~= prevLen or state.bestChoices[index] ~= mid then return true, true end
            hi = mid
        else
            lo = mid
        end
    end
    return reduced, false
end

---@param state table
---@return boolean
local function passBinaryReduce(state)
    local anyReduced = false
    local i = 1
    while i <= #state.bestChoices and not state.stopped do
        local reduced, restartNow = binaryReduceIndex(state, i)
        if restartNow then return true end
        if reduced then anyReduced = true end
        i = i + 1
    end
    return anyReduced
end

--- Shrinks a failing choice stream toward a smaller stream that fails at the same user site.
---@param params table
---@return table
function Shrinker.Shrink(params)
    local state = {
        bestChoices = params.initialChoices,
        bestSpans = params.initialSpans or {},
        bestDraws = params.initialDraws or {},
        bestError = params.initialError,
        targetSite = params.targetSite,
        maxShrinks = params.maxShrinks or 0,
        runReplay = params.runReplay,
        attempts = 0,
        accepted = 0,
        stopped = false,
        restoreErrors = nil,
    }

    while not state.stopped and state.attempts < state.maxShrinks do
        local progressed = passSpanDeletions(state)
            or passChunkDeletions(state)
            or passSpanZeroing(state)
            or passBinaryReduce(state)
        if not progressed then break end
    end

    return {
        choices = state.bestChoices,
        spans = state.bestSpans,
        draws = state.bestDraws,
        error = state.bestError,
        attempts = state.attempts,
        accepted = state.accepted,
        restoreErrors = state.restoreErrors,
    }
end

return Shrinker
