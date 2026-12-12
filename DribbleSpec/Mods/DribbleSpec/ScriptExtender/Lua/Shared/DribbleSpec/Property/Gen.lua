--- Primitive generators for DribbleSpec property testing.

local Gen = {}

local DEFAULT_ALPHABET = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 _-."
local DEFAULT_MIN_LEN = 0
local DEFAULT_MAX_LEN = 32
local FLOAT_PREC_MAX = 0x1fffffffffffff -- 2^53 - 1
local FLOAT_PREC_SCALE = 9007199254740991.0 -- 2^53 - 1

---@param value any
---@return boolean
local function isFiniteNumber(value)
    return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

---@param value any
---@return boolean
local function isInteger(value)
    return isFiniteNumber(value) and value == math.floor(value) and math.tointeger(value) ~= nil
end

---@param name string
---@param drawFn fun(self: table, source: table): any
---@return table
local function makeGenerator(name, drawFn)
    return {
        _isGenerator = true,
        name = name,
        draw = drawFn,
    }
end

---@param value any
---@return boolean
function Gen.IsGenerator(value)
    return type(value) == "table" and value._isGenerator == true and type(value.draw) == "function"
end

---@param loInt integer
---@param hiInt integer
---@param source table
---@return integer
local function drawDirectInt(loInt, hiInt, source)
    local range = hiInt - loInt
    if loInt >= 0 then return loInt + source:Choice(range) end
    if hiInt <= 0 then return hiInt - source:Choice(range) end
    local offset = source:Choice(range)
    if offset == 0 then return 0 end
    if offset <= hiInt then return offset end
    local result = -(offset - hiInt)
    if result < loInt then return loInt end
    return result
end

--- Inclusive integer generator in [lo, hi].
--- Choice 0 yields the simplest legal value (0 if in range, else endpoint closest to 0).
--- Nonnegative ranges preserve monotone ordering in the direct branch.
---@param lo integer
---@param hi integer
---@return table
function Gen.int(lo, hi)
    if not isInteger(lo) or not isInteger(hi) then error("gen.int(lo, hi) requires finite integer bounds", 2) end
    local loInt = math.tointeger(lo)
    local hiInt = math.tointeger(hi)
    if loInt > hiInt then error(string.format("gen.int(lo, hi) requires lo <= hi (got %d > %d)", loInt, hiInt), 2) end

    local boundaries = {}
    local seen = {}
    local function addBoundary(v)
        if v >= loInt and v <= hiInt and not seen[v] then
            seen[v] = true
            table.insert(boundaries, v)
        end
    end

    if loInt <= 0 and hiInt >= 0 then
        addBoundary(0)
    elseif loInt > 0 then
        addBoundary(loInt)
    else
        addBoundary(hiInt)
    end
    addBoundary(loInt)
    addBoundary(hiInt)
    addBoundary(1)
    addBoundary(-1)

    return makeGenerator("int", function(_, source)
        local span = source:BeginSpan("int")
        local result
        if loInt == hiInt then
            result = loInt
        else
            local mode = source:Choice(7)
            if mode == 1 and #boundaries > 1 then
                result = boundaries[source:Choice(#boundaries - 1) + 1]
            else
                result = drawDirectInt(loInt, hiInt, source)
            end
        end
        source:EndSpan(span)
        return result
    end)
end

--- Finite float generator in [lo, hi].
---@param lo number
---@param hi number
---@return table
function Gen.float(lo, hi)
    if not isFiniteNumber(lo) or not isFiniteNumber(hi) then
        error("gen.float(lo, hi) requires finite numeric bounds", 2)
    end
    if lo > hi then
        error(string.format("gen.float(lo, hi) requires lo <= hi (got %s > %s)", tostring(lo), tostring(hi)), 2)
    end

    local simplest
    if lo <= 0.0 and hi >= 0.0 then
        simplest = 0.0
    elseif lo > 0.0 then
        simplest = lo + 0.0
    else
        simplest = hi + 0.0
    end

    local boundaries = {}
    local seen = {}
    local function addBoundary(v)
        if v >= lo and v <= hi and not seen[v] then
            seen[v] = true
            table.insert(boundaries, v + 0.0)
        end
    end
    addBoundary(simplest)
    addBoundary(lo)
    addBoundary(hi)
    addBoundary(0.0)
    addBoundary(1.0)
    addBoundary(-1.0)

    return makeGenerator("float", function(_, source)
        local span = source:BeginSpan("float")
        local result
        if lo == hi then
            result = lo + 0.0
        else
            local mode = source:Choice(7)
            if mode == 1 and #boundaries > 1 then
                result = boundaries[source:Choice(#boundaries - 1) + 1]
            else
                local raw = source:Choice(FLOAT_PREC_MAX)
                if raw == 0 then
                    result = simplest
                else
                    local frac = raw / FLOAT_PREC_SCALE
                    result = lo * (1.0 - frac) + hi * frac
                    if result < lo then
                        result = lo
                    elseif result > hi then
                        result = hi
                    end
                end
            end
        end
        source:EndSpan(span)
        return result
    end)
end

--- Boolean generator. Choice 0 yields false.
---@return table
function Gen.bool()
    return makeGenerator("bool", function(_, source)
        return source:Choice(1) == 1
    end)
end

--- Constant value generator.
---@param value any
---@return table
function Gen.constant(value)
    return makeGenerator("constant", function()
        return value
    end)
end

--- Picks one element from a non-empty sequence table. Choice 0 yields values[1].
---@param values any[]
---@return table
function Gen.elements(values)
    if type(values) ~= "table" or #values == 0 then error("gen.elements(values) requires a non-empty array", 2) end
    local copy = {}
    for i = 1, #values do
        copy[i] = values[i]
    end
    return makeGenerator("elements", function(_, source)
        return copy[source:Choice(#copy - 1) + 1]
    end)
end

--- Picks one generator from a non-empty sequence of generators and draws from it.
---@param generators table[]
---@return table
function Gen.oneOf(generators)
    if type(generators) ~= "table" or #generators == 0 then
        error("gen.oneOf(generators) requires a non-empty array of generators", 2)
    end
    local copy = {}
    for i = 1, #generators do
        if not Gen.IsGenerator(generators[i]) then
            error(string.format("gen.oneOf(generators) element %d is not a generator", i), 2)
        end
        copy[i] = generators[i]
    end
    return makeGenerator("oneOf", function(_, source)
        local span = source:BeginSpan("oneOf")
        local chosen = copy[source:Choice(#copy - 1) + 1]
        local value = chosen:draw(source)
        source:EndSpan(span)
        return value
    end)
end

--- Bounded string generator.
---@param opts { minLen?: integer, maxLen?: integer, alphabet?: string }|nil
---@return table
function Gen.string(opts)
    if opts ~= nil and type(opts) ~= "table" then error("gen.string(opts) expects a table or nil", 2) end
    local resolved = opts or {}
    local minLen = DEFAULT_MIN_LEN
    if resolved.minLen ~= nil then minLen = resolved.minLen end
    local maxLen = math.max(DEFAULT_MAX_LEN, minLen)
    if resolved.maxLen ~= nil then maxLen = resolved.maxLen end
    local alphabet = DEFAULT_ALPHABET
    if resolved.alphabet ~= nil then alphabet = resolved.alphabet end

    if not isInteger(minLen) or minLen < 0 then error("gen.string(opts) minLen must be a nonnegative integer", 2) end
    if not isInteger(maxLen) or maxLen < minLen then
        error("gen.string(opts) maxLen must be an integer >= minLen", 2)
    end
    if type(alphabet) ~= "string" or #alphabet == 0 then
        error("gen.string(opts) alphabet must be a non-empty string", 2)
    end

    local minInt = math.tointeger(minLen)
    local maxInt = math.tointeger(maxLen)
    local alphaLen = #alphabet

    return makeGenerator("string", function(_, source)
        local span = source:BeginSpan("string")
        local len
        if minInt == maxInt then
            len = minInt
        else
            local mode = source:Choice(7)
            if mode == 1 then
                len = minInt
            else
                len = minInt + source:Choice(maxInt - minInt)
            end
        end

        local chars = {}
        for i = 1, len do
            local idx = source:Choice(alphaLen - 1) + 1
            chars[i] = string.sub(alphabet, idx, idx)
        end
        source:EndSpan(span)
        return table.concat(chars)
    end)
end

return Gen
