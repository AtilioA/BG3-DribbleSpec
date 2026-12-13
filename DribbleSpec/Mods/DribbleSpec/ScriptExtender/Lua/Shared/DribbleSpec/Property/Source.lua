--- Choice-recording and replayable entropy source for property generators.

local SkipSignal = Ext.Require("Shared/DribbleSpec/Runtime/SkipSignal.lua")

local Source = {}

local DISCARD_SIGNAL_MARKER = {}
local REPLAY_REJECT_MARKER = {}

local ReplayRejectMT = {
    __tostring = function(self)
        return self.message
    end,
}

local CapturedErrorMT = {
    __tostring = function(self)
        return self.traceback
    end,
}

--- Raises an attempt-discard signal caught by the property runner.
function Source.Discard()
    error({ _marker = DISCARD_SIGNAL_MARKER }, 0)
end

--- Returns true when an error object is a property attempt-discard signal.
---@param err any
---@return boolean
function Source.IsDiscardSignal(err)
    return type(err) == "table" and err._marker == DISCARD_SIGNAL_MARKER
end

--- Returns true when an error object is a replay bound-rejection signal.
---@param err any
---@return boolean
function Source.IsReplayRejectSignal(err)
    return type(err) == "table" and err._marker == REPLAY_REJECT_MARKER
end

--- Returns true when an error object already carries a captured traceback.
---@param err any
---@return boolean
function Source.IsCapturedError(err)
    return type(err) == "table" and err._capturedTraceback == true
end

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
    if
        type(maxInclusive) ~= "number"
        or maxInclusive ~= maxInclusive
        or maxInclusive == math.huge
        or maxInclusive == -math.huge
        or maxInclusive < 0
        or math.tointeger(maxInclusive) == nil
    then
        error("Source:Choice(maxInclusive) requires a nonnegative integer", 2)
    end
    local bound = math.tointeger(maxInclusive)
    local value
    if self._replay ~= nil then
        self._replayIndex = self._replayIndex + 1
        value = self._replay[self._replayIndex]
        if value == nil then value = 0 end
        if
            type(value) ~= "number"
            or value ~= value
            or value == math.huge
            or value == -math.huge
            or value < 0
            or value > bound
            or math.tointeger(value) == nil
        then
            error(
                setmetatable({
                    _marker = REPLAY_REJECT_MARKER,
                    message = string.format("Source replay choice %s out of bounds [0, %d]", tostring(value), bound),
                }, ReplayRejectMT),
                0
            )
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
        closed = false,
    }
    table.insert(self._spans, span)
    return span
end

--- Marks the end of a nested generator span.
---@param span table
function ChoiceSource:EndSpan(span)
    if type(span) == "table" then
        span.endIndex = #self._choices
        span.closed = true
    end
end

--- Executes fn inside a named span and guarantees the span closes on normal or exceptional exit.
---@param tag string|nil
---@param fn fun(): any
---@return any
function ChoiceSource:WithSpan(tag, fn)
    local span = self:BeginSpan(tag)
    -- Captures errors inside the span so EndSpan runs while preserving original callback stack frames.
    local ok, result = xpcall(fn, function(err)
        if
            Source.IsDiscardSignal(err)
            or Source.IsReplayRejectSignal(err)
            or Source.IsCapturedError(err)
            or SkipSignal.Is(err)
        then
            return err
        end
        return setmetatable({
            _capturedTraceback = true,
            message = err,
            traceback = debug.traceback(tostring(err), 2),
        }, CapturedErrorMT)
    end)
    self:EndSpan(span)
    if not ok then error(result, 0) end
    return result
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
