--- Core property-testing execution engine, independent of game services.

local Random = Ext.Require("Shared/DribbleSpec/Property/Random.lua")
local Source = Ext.Require("Shared/DribbleSpec/Property/Source.lua")
local Gen = Ext.Require("Shared/DribbleSpec/Property/Gen.lua")
local Shrinker = Ext.Require("Shared/DribbleSpec/Property/Shrinker.lua")

local Property = {}

local DEFAULT_RUNS = 100
local DEFAULT_MAX_SHRINKS = 500

---@param value any
---@param seen table|nil
---@return any
local function snapshotValue(value, seen)
    if type(value) ~= "table" then return value end
    local visited = seen or {}
    if visited[value] ~= nil then return visited[value] end
    local copy = {}
    visited[value] = copy
    for k, v in pairs(value) do
        copy[snapshotValue(k, visited)] = snapshotValue(v, visited)
    end
    return copy
end

---@param value any
---@return boolean
local function isFiniteInteger(value)
    return type(value) == "number"
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
        and math.tointeger(value) ~= nil
end

---@param value any
---@param label string
---@return integer
local function validateRuns(value, label)
    if not isFiniteInteger(value) or value < 1 then error(string.format("%s must be a positive integer", label), 2) end
    return math.tointeger(value)
end

---@param value any
---@param label string
---@return integer
local function validateMaxShrinks(value, label)
    if not isFiniteInteger(value) or value < 0 then
        error(string.format("%s must be a nonnegative integer", label), 2)
    end
    return math.tointeger(value)
end

---@param test table
---@param runOptions table
---@return table
local function resolveConfig(test, runOptions)
    local meta = (test and test.metadata) or {}
    local opts = runOptions or {}

    local runs = DEFAULT_RUNS
    if opts.runs ~= nil then
        runs = validateRuns(opts.runs, "run option runs")
    elseif meta.runs ~= nil then
        runs = validateRuns(meta.runs, "property option runs")
    end

    local maxShrinks = DEFAULT_MAX_SHRINKS
    if opts.maxShrinks ~= nil then
        maxShrinks = validateMaxShrinks(opts.maxShrinks, "run option maxShrinks")
    elseif meta.maxShrinks ~= nil then
        maxShrinks = validateMaxShrinks(meta.maxShrinks, "property option maxShrinks")
    end

    local propertyShrink = opts.propertyShrink ~= false and meta.propertyShrink ~= false

    if meta.seed ~= nil then
        return {
            runs = runs,
            maxShrinks = maxShrinks,
            propertyShrink = propertyShrink,
            effectiveSeed = Random.ValidateSeed(meta.seed, "property option seed"),
            baseSeed = nil,
            pinnedSeed = true,
        }
    end

    local baseSeed = 0
    if opts.seed ~= nil then baseSeed = Random.ValidateSeed(opts.seed, "run option seed") end
    local fullName = (test and test.fullName) or ""
    return {
        runs = runs,
        maxShrinks = maxShrinks,
        propertyShrink = propertyShrink,
        effectiveSeed = Random.DeriveSeed(baseSeed, fullName),
        baseSeed = baseSeed,
        pinnedSeed = false,
    }
end

---@param lines string[]
---@param heading string
---@param draws table[]
---@param formatValue fun(value: any): string
local function appendDraws(lines, heading, draws, formatValue)
    if not draws or #draws == 0 then return end
    table.insert(lines, heading)
    for _, entry in ipairs(draws) do
        table.insert(lines, string.format("  %s=%s", entry.label, formatValue(entry.value)))
    end
end

---@param report table
---@return string
local function formatFailureReport(report)
    local config = report.config
    local formatValue = report.formatValue
    local lines = {}
    local headerParts = {}
    if not config.pinnedSeed and config.baseSeed ~= nil then
        table.insert(headerParts, string.format("baseSeed=%d", config.baseSeed))
    end
    table.insert(headerParts, string.format("seed=%d", config.effectiveSeed))
    table.insert(headerParts, string.format("attempt=%d", report.attempt))
    table.insert(headerParts, string.format("accepted=%d", report.accepted))
    table.insert(headerParts, string.format("discarded=%d", report.discarded))
    table.insert(lines, "Property failed (" .. table.concat(headerParts, ", ") .. ")")

    if report.shrinkAttempts ~= nil then
        table.insert(
            lines,
            string.format("Shrink: shrinkAttempts=%d, shrinkAccepted=%d", report.shrinkAttempts, report.shrinkAccepted)
        )
    end
    if report.nondeterministic == true then
        table.insert(
            lines,
            "Warning: nondeterministic failure detected during replay verification; retaining original failure"
        )
    end

    appendDraws(lines, "Draws:", report.draws, formatValue)
    if report.reducedDraws ~= nil and report.nondeterministic ~= true then
        appendDraws(lines, "Reduced draws:", report.reducedDraws, formatValue)
    end

    if config.pinnedSeed then
        table.insert(lines, string.format("Replay: property seed=%d, runs=%d", config.effectiveSeed, config.runs))
    else
        table.insert(lines, string.format("Replay: --seed %d --runs %d", config.baseSeed or 0, config.runs))
    end

    if report.underlyingError ~= nil then table.insert(lines, "Error: " .. tostring(report.underlyingError)) end
    if report.restoreErrors and #report.restoreErrors > 0 then
        for _, restoreErr in ipairs(report.restoreErrors) do
            table.insert(lines, "Restore error: " .. tostring(restoreErr))
        end
    end

    return table.concat(lines, "\n")
end

---@param params table
---@param source table
---@return table
local function executeAttempt(params, source)
    local isSkipSignal = params.isSkipSignal
    local draws = {}
    local attemptCtx = params.createAttemptContext()

    attemptCtx.draw = function(generator, label)
        if not Gen.IsGenerator(generator) then error("ctx.draw(gen, label?) expects a valid generator", 2) end
        local value = generator:draw(source)
        local drawIndex = #draws + 1
        local drawLabel = "#" .. tostring(drawIndex)
        if type(label) == "string" and label ~= "" then drawLabel = label end
        draws[drawIndex] = { label = drawLabel, value = snapshotValue(value) }
        return value
    end

    attemptCtx.assume = function(condition)
        if not condition then Source.Discard() end
    end

    local function errorHandler(err)
        if Source.IsDiscardSignal(err) or Source.IsReplayRejectSignal(err) or isSkipSignal(err) then return err end
        if Source.IsCapturedError(err) then return err.traceback end
        return debug.traceback(tostring(err), 2)
    end

    -- Catches property assertion failures, discard signals, skip signals, and user errors so sandbox restores run.
    local ok, err = xpcall(function()
        params.test.callback(attemptCtx)
    end, errorHandler)

    local restoreErrors = attemptCtx.sandbox:RestoreAll()
    local status = "passed"
    if not ok then
        if Source.IsDiscardSignal(err) then
            status = "discarded"
        elseif Source.IsReplayRejectSignal(err) then
            status = "rejected"
        elseif isSkipSignal(err) then
            status = "skipped"
        else
            status = "failed"
        end
    end

    return {
        status = status,
        draws = draws,
        choices = source:Choices(),
        spans = source:Spans(),
        error = err,
        restoreErrors = restoreErrors,
    }
end

---@param params table
---@param choices integer[]
---@return table
local function runReplayAttempt(params, choices)
    local result
    local function run()
        result = executeAttempt(params, Source.FromChoices(choices))
    end
    if type(params.withSuppressedAssertions) == "function" then
        params.withSuppressedAssertions(run)
    else
        run()
    end
    return result
end

---@param err any
---@return string
local function stripTraceback(err)
    local text = tostring(err)
    local idx = text:find("\nstack traceback:", 1, true)
    if idx ~= nil then return text:sub(1, idx - 1) end
    return text
end

---@param params table
---@param config table
---@param stats table
---@param initial table
local function raiseShrunkFailure(params, config, stats, initial)
    local report = {
        config = config,
        attempt = stats.attempt,
        accepted = stats.accepted,
        discarded = stats.discarded,
        draws = initial.draws,
        formatValue = params.formatValue,
        underlyingError = initial.error,
        restoreErrors = initial.restoreErrors,
    }

    local canShrink = #initial.restoreErrors == 0 and config.propertyShrink and config.maxShrinks > 0
    local targetSite = nil
    if canShrink then targetSite = Shrinker.ExtractFailureSite(initial.error) end

    if targetSite ~= nil then
        local shrunk = Shrinker.Shrink({
            initialChoices = initial.choices,
            initialSpans = initial.spans,
            initialDraws = initial.draws,
            initialError = initial.error,
            targetSite = targetSite,
            maxShrinks = config.maxShrinks,
            runReplay = function(candidate)
                return runReplayAttempt(params, candidate)
            end,
        })
        report.shrinkAttempts = shrunk.attempts
        report.shrinkAccepted = shrunk.accepted

        if shrunk.restoreErrors and #shrunk.restoreErrors > 0 then
            report.restoreErrors = shrunk.restoreErrors
        else
            local verified = runReplayAttempt(params, shrunk.choices)
            local expectedError = initial.error
            if shrunk.accepted > 0 then expectedError = shrunk.error end
            if verified.restoreErrors and #verified.restoreErrors > 0 then
                report.restoreErrors = verified.restoreErrors
            elseif
                verified.status ~= "failed"
                or Shrinker.ExtractFailureSite(verified.error) ~= targetSite
                or stripTraceback(verified.error) ~= stripTraceback(expectedError)
            then
                report.nondeterministic = true
            elseif shrunk.accepted > 0 then
                report.reducedDraws = shrunk.draws
                report.underlyingError = shrunk.error
            end
        end
    end

    error(formatFailureReport(report), 0)
end

--- Executes a property test entry synchronously.
---@param params table
function Property.Execute(params)
    local execParams = {
        test = params.test,
        createAttemptContext = params.createAttemptContext,
        formatValue = params.formatValue or tostring,
        isSkipSignal = params.isSkipSignal or function()
            return false
        end,
        withSuppressedAssertions = params.withSuppressedAssertions,
    }

    local config = resolveConfig(params.test, params.options or {})
    local rng = Random.Create(config.effectiveSeed)
    local maxDiscards = 5 * config.runs
    local stats = { attempt = 0, accepted = 0, discarded = 0 }

    while stats.accepted < config.runs do
        stats.attempt = stats.attempt + 1
        local res = executeAttempt(execParams, Source.FromRng(rng))

        if res.status == "passed" then
            if #res.restoreErrors > 0 then
                error(
                    formatFailureReport({
                        config = config,
                        attempt = stats.attempt,
                        accepted = stats.accepted,
                        discarded = stats.discarded,
                        draws = res.draws,
                        formatValue = execParams.formatValue,
                        restoreErrors = res.restoreErrors,
                    }),
                    0
                )
            end
            stats.accepted = stats.accepted + 1
        elseif res.status == "discarded" then
            stats.discarded = stats.discarded + 1
            if #res.restoreErrors > 0 or stats.discarded > maxDiscards then
                local msg = string.format(
                    "exceeded maximum discards (%d) before reaching %d accepted runs",
                    maxDiscards,
                    config.runs
                )
                if #res.restoreErrors > 0 then msg = "attempt discarded" end
                error(
                    formatFailureReport({
                        config = config,
                        attempt = stats.attempt,
                        accepted = stats.accepted,
                        discarded = stats.discarded,
                        draws = res.draws,
                        formatValue = execParams.formatValue,
                        underlyingError = msg,
                        restoreErrors = res.restoreErrors,
                    }),
                    0
                )
            end
        elseif res.status == "skipped" then
            if #res.restoreErrors > 0 then
                error(
                    formatFailureReport({
                        config = config,
                        attempt = stats.attempt,
                        accepted = stats.accepted,
                        discarded = stats.discarded,
                        draws = res.draws,
                        formatValue = execParams.formatValue,
                        underlyingError = "attempt skipped",
                        restoreErrors = res.restoreErrors,
                    }),
                    0
                )
            end
            error(res.error, 0)
        else
            raiseShrunkFailure(execParams, config, stats, res)
        end
    end
end

return Property
