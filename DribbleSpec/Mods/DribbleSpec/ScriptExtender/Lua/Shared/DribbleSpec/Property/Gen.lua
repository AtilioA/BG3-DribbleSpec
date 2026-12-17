--- Primitive, container, and combinator generators for DribbleSpec property testing.

local Source = Ext.Require("Shared/DribbleSpec/Property/Source.lua")

local Gen = {}

local DEFAULT_ALPHABET = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 _-."
local DEFAULT_MIN_LEN = 0
local DEFAULT_MAX_LEN = 32
local DEFAULT_COLLECTION_MAX_LEN = 16
local MAX_FILTER_RETRIES = 10
local MAX_COLLECTION_RETRIES = 10
local FLOAT_PREC_MAX = 0x1fffffffffffff -- 2^53 - 1
local FLOAT_PREC_SCALE = 9007199254740991.0 -- 2^53 - 1

local GeneratorMT = {}
GeneratorMT.__index = GeneratorMT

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
    return setmetatable({
        _isGenerator = true,
        name = name,
        draw = drawFn,
    }, GeneratorMT)
end

---@param opts { minLen?: integer, maxLen?: integer }|nil
---@param fnName string
---@return integer, integer
local function parseCollectionBounds(opts, fnName)
    if opts ~= nil and type(opts) ~= "table" then error(fnName .. " expects an options table or nil", 3) end
    local resolved = opts or {}
    local minLen = DEFAULT_MIN_LEN
    if resolved.minLen ~= nil then minLen = resolved.minLen end
    local maxLen = math.max(DEFAULT_COLLECTION_MAX_LEN, minLen)
    if resolved.maxLen ~= nil then maxLen = resolved.maxLen end

    if not isInteger(minLen) or minLen < 0 then error(fnName .. " minLen must be a nonnegative integer", 3) end
    if not isInteger(maxLen) or maxLen < minLen then error(fnName .. " maxLen must be an integer >= minLen", 3) end
    return math.tointeger(minLen), math.tointeger(maxLen)
end

---@param itemGen table
---@param source table
---@param spanTag string
---@return any
local function drawNonNilItem(itemGen, source, spanTag)
    for _ = 1, MAX_COLLECTION_RETRIES do
        local value = source:WithSpan(spanTag, function()
            return itemGen:draw(source)
        end)
        if value ~= nil then return value end
    end
    Source.Discard()
end

---@param keyGen table
---@param valueGen table
---@param existing table
---@param source table
---@return any, any
local function drawUniqueDictEntry(keyGen, valueGen, existing, source)
    for _ = 1, MAX_COLLECTION_RETRIES do
        local key, value
        source:WithSpan("dict.entry", function()
            key = keyGen:draw(source)
            value = valueGen:draw(source)
        end)
        if key ~= nil and key == key and value ~= nil and existing[key] == nil then return key, value end
    end
    Source.Discard()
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
    if loInt >= 0 then return loInt + source:Choice(hiInt - loInt) end
    if hiInt <= 0 then
        if loInt == math.mininteger and hiInt == 0 then
            if source:Choice(1) == 0 then return 0 end
            return -1 - source:Choice(math.maxinteger)
        end
        return hiInt - source:Choice(hiInt - loInt)
    end
    local result
    if hiInt > math.maxinteger + loInt then
        if source:Choice(1) == 0 then
            result = source:Choice(hiInt)
        else
            result = -1 - source:Choice(-1 - loInt)
        end
    else
        local offset = source:Choice(hiInt - loInt)
        if offset == 0 then
            result = 0
        elseif offset <= hiInt then
            result = offset
        else
            result = -(offset - hiInt)
            if result < loInt then result = loInt end
        end
    end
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
        return source:WithSpan("int", function()
            if loInt == hiInt then return loInt end
            local mode = source:Choice(7)
            if mode == 1 and #boundaries > 1 then return boundaries[source:Choice(#boundaries - 1) + 1] end
            return drawDirectInt(loInt, hiInt, source)
        end)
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
        return source:WithSpan("float", function()
            if lo == hi then return lo + 0.0 end
            local mode = source:Choice(7)
            if mode == 1 and #boundaries > 1 then return boundaries[source:Choice(#boundaries - 1) + 1] end
            local raw = source:Choice(FLOAT_PREC_MAX)
            if raw == 0 then return simplest end
            local frac = raw / FLOAT_PREC_SCALE
            local result = lo * (1.0 - frac) + hi * frac
            if result < lo then
                return lo
            elseif result > hi then
                return hi
            end
            return result
        end)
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
        return source:WithSpan("oneOf", function()
            local chosen = copy[source:Choice(#copy - 1) + 1]
            return chosen:draw(source)
        end)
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
        return source:WithSpan("string", function()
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
            return table.concat(chars)
        end)
    end)
end

--- Dense list generator with bounded length and non-nil items.
---@param itemGen table
---@param opts { minLen?: integer, maxLen?: integer }|nil
---@return table
function Gen.array(itemGen, opts)
    if not Gen.IsGenerator(itemGen) then error("gen.array(gen, opts) requires a valid generator", 2) end
    local minInt, maxInt = parseCollectionBounds(opts, "gen.array(gen, opts)")

    return makeGenerator("array", function(_, source)
        return source:WithSpan("array", function()
            local result = {}
            for i = 1, minInt do
                result[i] = drawNonNilItem(itemGen, source, "array.item")
            end
            for i = minInt + 1, maxInt do
                local keepGoing = true
                source:WithSpan("array.optional", function()
                    if source:Choice(1) == 0 then
                        keepGoing = false
                        return
                    end
                    result[i] = drawNonNilItem(itemGen, source, "array.item")
                end)
                if not keepGoing then break end
            end
            return result
        end)
    end)
end

--- Dictionary generator counting unique non-nil keys and non-nil values.
---@param keyGen table
---@param valueGen table
---@param opts { minLen?: integer, maxLen?: integer }|nil
---@return table
function Gen.dict(keyGen, valueGen, opts)
    if not Gen.IsGenerator(keyGen) or not Gen.IsGenerator(valueGen) then
        error("gen.dict(keyGen, valueGen, opts) requires valid key and value generators", 2)
    end
    local minInt, maxInt = parseCollectionBounds(opts, "gen.dict(keyGen, valueGen, opts)")

    return makeGenerator("dict", function(_, source)
        return source:WithSpan("dict", function()
            local result = {}
            for _ = 1, minInt do
                local k, v = drawUniqueDictEntry(keyGen, valueGen, result, source)
                result[k] = v
            end
            for _ = minInt + 1, maxInt do
                local keepGoing = true
                source:WithSpan("dict.optional", function()
                    if source:Choice(1) == 0 then
                        keepGoing = false
                        return
                    end
                    local k, v = drawUniqueDictEntry(keyGen, valueGen, result, source)
                    result[k] = v
                end)
                if not keepGoing then break end
            end
            return result
        end)
    end)
end

--- Record generator drawing string keys in sorted order; nil field values are omitted.
---@param fields table<string, table>
---@return table
function Gen.record(fields)
    if type(fields) ~= "table" then error("gen.record(fields) requires a table of field generators", 2) end
    local keys = {}
    local fieldGens = {}
    for k, g in pairs(fields) do
        if type(k) ~= "string" then error("gen.record(fields) keys must be strings", 2) end
        if not Gen.IsGenerator(g) then
            error(string.format("gen.record(fields) field '%s' is not a generator", k), 2)
        end
        table.insert(keys, k)
        fieldGens[k] = g
    end
    table.sort(keys)

    return makeGenerator("record", function(_, source)
        return source:WithSpan("record", function()
            local result = {}
            for i = 1, #keys do
                local key = keys[i]
                local value = source:WithSpan("record.field", function()
                    return fieldGens[key]:draw(source)
                end)
                if value ~= nil then result[key] = value end
            end
            return result
        end)
    end)
end

--- Positional tuple generator returning a table with field n for arity.
---@param ... table
---@return table
function Gen.tuple(...)
    local packed = table.pack(...)
    local count = packed.n
    local gens = {}
    for i = 1, count do
        if not Gen.IsGenerator(packed[i]) then
            error(string.format("gen.tuple(...) argument %d is not a generator", i), 2)
        end
        gens[i] = packed[i]
    end

    return makeGenerator("tuple", function(_, source)
        return source:WithSpan("tuple", function()
            local result = { n = count }
            for i = 1, count do
                result[i] = source:WithSpan("tuple.item", function()
                    return gens[i]:draw(source)
                end)
            end
            return result
        end)
    end)
end

--- Optional generator yielding nil on choice 0 or drawing from gen on choice 1.
---@param gen table
---@return table
function Gen.optional(gen)
    if not Gen.IsGenerator(gen) then error("gen.optional(gen) requires a valid generator", 2) end
    return makeGenerator("optional", function(_, source)
        return source:WithSpan("optional", function()
            if source:Choice(1) == 0 then return nil end
            return gen:draw(source)
        end)
    end)
end

--- Transforms values produced by gen using fn.
---@param gen table
---@param fn fun(value: any): any
---@return table
function Gen.map(gen, fn)
    if not Gen.IsGenerator(gen) then error("gen.map(gen, fn) requires a valid generator", 2) end
    if type(fn) ~= "function" then error("gen.map(gen, fn) requires a function", 2) end
    return makeGenerator("map", function(_, source)
        return source:WithSpan("map", function()
            local value = gen:draw(source)
            return fn(value)
        end)
    end)
end

--- Retries up to 10 draws until predicate returns truthy, then discards the attempt.
---@param gen table
---@param predicate fun(value: any): boolean
---@return table
function Gen.filter(gen, predicate)
    if not Gen.IsGenerator(gen) then error("gen.filter(gen, predicate) requires a valid generator", 2) end
    if type(predicate) ~= "function" then error("gen.filter(gen, predicate) requires a predicate function", 2) end
    return makeGenerator("filter", function(_, source)
        return source:WithSpan("filter", function()
            for _ = 1, MAX_FILTER_RETRIES do
                local value = source:WithSpan("filter.attempt", function()
                    return gen:draw(source)
                end)
                if predicate(value) then return value end
            end
            Source.Discard()
        end)
    end)
end

--- Draws from gen, passes the result to fn to obtain a dependent generator, and draws from it.
---@param gen table
---@param fn fun(value: any): table
---@return table
function Gen.flatMap(gen, fn)
    if not Gen.IsGenerator(gen) then error("gen.flatMap(gen, fn) requires a valid generator", 2) end
    if type(fn) ~= "function" then error("gen.flatMap(gen, fn) requires a function", 2) end
    return makeGenerator("flatMap", function(_, source)
        return source:WithSpan("flatMap", function()
            local value = gen:draw(source)
            local nextGen = fn(value)
            if not Gen.IsGenerator(nextGen) then error("gen.flatMap(gen, fn) callback must return a generator", 2) end
            return nextGen:draw(source)
        end)
    end)
end

---@param fn fun(value: any): any
---@return table
function GeneratorMT:map(fn)
    return Gen.map(self, fn)
end

---@param predicate fun(value: any): boolean
---@return table
function GeneratorMT:filter(predicate)
    return Gen.filter(self, predicate)
end

---@param fn fun(value: any): table
---@return table
function GeneratorMT:flatMap(fn)
    return Gen.flatMap(self, fn)
end

return Gen
