--- Choice-recording and replayable entropy source for property generators.

local Source = {}

---@class DribbleSpecChoiceSource
---@field private _rng table|nil
---@field private _replay integer[]|nil
---@field private _replayIndex integer
---@field private _choices integer[]
---@field private _bounds integer[]
---@field private _spans table[]
local ChoiceSource = {}
ChoiceSource.__index = ChoiceSource

---@param rng table
---@return DribbleSpecChoiceSource
function Source.FromRng(rng)
    if type(rng) ~= "table" or type(rng.NextInt) ~= "function" then
        error("Source.FromRng(rng) requires an RNG with NextInt()", 2)
    end
    return setmetatable({
        _rng = rng,
        _replay = nil,
        _replayIndex = 0,
        _choices = {},
        _bounds = {},
        _spans = {},
    }, ChoiceSource)
end

---@param choices integer[]
---@return DribbleSpecChoiceSource
function Source.FromChoices(choices)
    if type(choices) ~= "table" then error("Source.FromChoices(choices) requires an array of integers", 2) end
    local copy = {}
    for i = 1, #choices do
        copy[i] = choices[i]
    end
    return setmetatable({
        _rng = nil,
        _replay = copy,
        _replayIndex = 0,
        _choices = {},
        _bounds = {},
        _spans = {},
    }, ChoiceSource)
end

--- Draws or replays an integer in [0, maxInclusive].
---@param maxInclusive integer
---@return integer
function ChoiceSource:Choice(maxInclusive)
    if type(maxInclusive) ~= "number" or maxInclusive < 0 or maxInclusive ~= math.floor(maxInclusive) then
        error("Source:Choice(maxInclusive) requires a nonnegative integer", 2)
    end
    local bound = math.tointeger(maxInclusive)
    local value
    if self._replay ~= nil then
        self._replayIndex = self._replayIndex + 1
        value = self._replay[self._replayIndex]
        if value == nil then error("Source replay exhausted before generator completed", 2) end
        if type(value) ~= "number" or value < 0 or value > bound or value ~= math.floor(value) then
            error(string.format("Source replay choice %s out of bounds [0, %d]", tostring(value), bound), 2)
        end
        value = math.tointeger(value)
    else
        value = self._rng:NextInt(bound)
    end

    local idx = #self._choices + 1
    self._choices[idx] = value
    self._bounds[idx] = bound
    return value
end

--- Marks the start of a nested generator span.
---@param tag string|nil
---@return table
function ChoiceSource:BeginSpan(tag)
    local span = {
        tag = tag,
        startIndex = #self._choices + 1,
        endIndex = #self._choices,
    }
    table.insert(self._spans, span)
    return span
end

--- Marks the end of a nested generator span.
---@param span table
function ChoiceSource:EndSpan(span)
    if type(span) == "table" then span.endIndex = #self._choices end
end

--- Returns a copy of recorded choices.
---@return integer[]
function ChoiceSource:Choices()
    local copy = {}
    for i = 1, #self._choices do
        copy[i] = self._choices[i]
    end
    return copy
end

--- Returns recorded span metadata.
---@return table[]
function ChoiceSource:Spans()
    return self._spans
end

return Source
