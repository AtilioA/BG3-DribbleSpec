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

    ---@param value any
    ---@return boolean
    local function isPositiveInteger(value)
        return type(value) == "number" and value >= 1 and value == math.floor(value)
    end

    --- Waits for the first Osiris event `name` after the call that `opts.match` accepts and returns its arguments.
    --- The listener only records; the test resumes on the next tick, after every other listener of the event ran.
    ---@param name string
    ---@param opts { arity: integer, timeoutTicks: integer, match: (fun(...): boolean)|nil }
    ---@return any ...
    local function waitForEvent(name, opts)
        if type(name) ~= "string" or name == "" then
            error("ctx.waitForEvent(name, opts) expects name to be an Osiris event name", 2)
        end
        if type(opts) ~= "table" or type(opts.arity) ~= "number" or opts.arity < 0 or opts.arity ~= math.floor(opts.arity) then
            error("ctx.waitForEvent(name, opts) requires opts.arity, the event's argument count", 2)
        end
        if not isPositiveInteger(opts.timeoutTicks) then
            error("ctx.waitForEvent(name, opts) requires opts.timeoutTicks as positive integer", 2)
        end
        if opts.match ~= nil and type(opts.match) ~= "function" then
            error("ctx.waitForEvent(name, opts) expects opts.match to be a function", 2)
        end
        if Ext.IsServer() ~= true then
            error("ctx.waitForEvent is server only: Ext.Osiris does not exist on the client", 2)
        end

        local received, matchError
        -- match sees every event while the listener is registered; only the first accepted one is kept.
        local listenerId = Ext.Osiris.RegisterListener(name, opts.arity, "after", function(...)
            local accepted = true
            if opts.match ~= nil then
                -- A consumer match error; the wait fails with it on the next tick.
                local ok, result = pcall(opts.match, ...)
                if not ok then
                    -- Only a match error before the first accepted event fails the wait.
                    if received == nil then
                        matchError = matchError or result
                    end
                    return
                end
                accepted = result
            end
            if accepted and received == nil then
                received = table.pack(...)
            end
        end)

        -- Timeout, match, or wait errors; the listener is removed before the error is raised again.
        local ok, err = pcall(function()
            for _ = 1, opts.timeoutTicks do
                nextTick()
                if matchError ~= nil then
                    error(string.format("ctx.waitForEvent(%s) match failed: %s", name, tostring(matchError)), 0)
                end
                if received ~= nil then
                    return
                end
            end
            error(string.format("ctx.waitForEvent timed out after %d ticks waiting for Osiris event %s",
                opts.timeoutTicks, name), 0)
        end)
        Ext.Osiris.UnregisterListener(listenerId)
        if not ok then
            error(err, 0)
        end

        return table.unpack(received, 1, received.n)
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
        waitForEvent = waitForEvent,
    }
end

return Helpers
