local SkipSignal = Ext.Require("Shared/DribbleSpec/Runtime/SkipSignal.lua")

local Helpers = {}

---@class DribbleSpecRuntimeHelpersParams
---@field context string|nil
---@field options table|nil
---@field tickDriver function|nil Waits one tick; the runner passes one that yields the test coroutine

---@param runContext string
---@param options table|nil
---@return string
local function resolveContext(runContext, options)
    if type(options) == "table" then
        local optionContext = string.lower(tostring(options.context or ""))
        if optionContext == "client" or optionContext == "server" then
            return optionContext
        end
    end

    if runContext == "client" or runContext == "server" then
        return runContext
    end

    return "unknown"
end

---@param params DribbleSpecRuntimeHelpersParams|nil
---@return table
function Helpers.Create(params)
    local resolvedParams = params or {}
    local context = resolveContext(resolvedParams.context, resolvedParams.options)
    local tickDriver = resolvedParams.tickDriver

    --- Returns after one real game tick; the runner's tick driver yields the test coroutine.
    local function nextTick()
        if type(tickDriver) ~= "function" then
            error("ctx.nextTick is only available in a test body or hook of a DribbleSpec run", 2)
        end
        tickDriver()
    end

    ---@param predicate function
    ---@param opts table
    local function waitUntil(predicate, opts)
        if type(predicate) ~= "function" then
            error("ctx.waitUntil(predicate, opts) expects predicate to be a function", 2)
        end

        if type(opts) ~= "table" then
            error("ctx.waitUntil(predicate, opts) requires opts.timeoutTicks", 2)
        end

        local timeoutTicks = opts.timeoutTicks
        if type(timeoutTicks) ~= "number" or timeoutTicks < 1 or timeoutTicks ~= math.floor(timeoutTicks) then
            error("ctx.waitUntil(predicate, opts) requires opts.timeoutTicks as positive integer", 2)
        end

        for tick = 0, timeoutTicks do
            if predicate() then
                return true, tick
            end

            if tick < timeoutTicks then
                nextTick()
            end
        end

        error(string.format("ctx.waitUntil timed out after %d ticks", timeoutTicks), 2)
    end

    return {
        requireClient = function()
            if context ~= "client" then
                SkipSignal.Throw("Requires client context")
            end
        end,
        requireServer = function()
            if context ~= "server" then
                SkipSignal.Throw("Requires server context")
            end
        end,
        nextTick = nextTick,
        waitUntil = waitUntil,
    }
end

return Helpers
