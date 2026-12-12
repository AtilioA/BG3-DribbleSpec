--- Core property-testing execution engine, independent of game services.

local Random = Ext.Require("Shared/DribbleSpec/Property/Random.lua")
local Source = Ext.Require("Shared/DribbleSpec/Property/Source.lua")
local Gen = Ext.Require("Shared/DribbleSpec/Property/Gen.lua")

local Property = {}

local DEFAULT_RUNS = 100
local DISCARD_SIGNAL_MARKER = {}

---@param err any
---@return boolean
local function isDiscardSignal(err)
    return type(err) == "table" and err._marker == DISCARD_SIGNAL_MARKER
end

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
---@param label string
---@return integer
local function validateRuns(value, label)
    if type(value) ~= "number" or value < 1 or value ~= math.floor(value) then
        error(string.format("%s must be a positive integer", label), 2)
    end
    return math.tointeger(value)
end

---@param test table
---@param runOptions table
---@return { runs: integer, effectiveSeed: integer, baseSeed: integer|nil, pinnedSeed: boolean }
local function resolveConfig(test, runOptions)
    local meta = (test and test.metadata) or {}
    local opts = runOptions or {}

    local runs
    if opts.runs ~= nil then
        runs = validateRuns(opts.runs, "run option runs")
    elseif meta.runs ~= nil then
        runs = validateRuns(meta.runs, "property option runs")
    else
        runs = DEFAULT_RUNS
    end

    if meta.seed ~= nil then
        local effectiveSeed = Random.ValidateSeed(meta.seed, "property option seed")
        return {
            runs = runs,
            effectiveSeed = effectiveSeed,
            baseSeed = nil,
            pinnedSeed = true,
        }
    end

    local baseSeed = 0
    if opts.seed ~= nil then baseSeed = Random.ValidateSeed(opts.seed, "run option seed") end
    local fullName = ""
    if test and test.fullName ~= nil then fullName = test.fullName end
    local effectiveSeed = Random.DeriveSeed(baseSeed, fullName)
    return {
        runs = runs,
        effectiveSeed = effectiveSeed,
        baseSeed = baseSeed,
        pinnedSeed = false,
    }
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

    if #report.draws > 0 then
        table.insert(lines, "Draws:")
        for _, entry in ipairs(report.draws) do
            table.insert(lines, string.format("  %s=%s", entry.label, formatValue(entry.value)))
        end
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

--- Executes a property test entry synchronously.
---@param params table
function Property.Execute(params)
    local test = params.test
    local options = params.options or {}
    local createAttemptContext = params.createAttemptContext
    local formatValue = params.formatValue or tostring
    local isSkipSignal = params.isSkipSignal or function()
        return false
    end

    local config = resolveConfig(test, options)
    local rng = Random.Create(config.effectiveSeed)
    local maxDiscards = 5 * config.runs

    local accepted = 0
    local discarded = 0
    local attempt = 0

    local function errorHandler(err)
        if isDiscardSignal(err) or isSkipSignal(err) then return err end
        return debug.traceback(tostring(err), 2)
    end

    while accepted < config.runs do
        attempt = attempt + 1
        local source = Source.FromRng(rng)
        local draws = {}
        local attemptCtx = createAttemptContext()

        attemptCtx.draw = function(generator, label)
            if not Gen.IsGenerator(generator) then error("ctx.draw(gen, label?) expects a valid generator", 2) end
            local value = generator:draw(source)
            local drawIndex = #draws + 1
            local drawLabel = "#" .. tostring(drawIndex)
            if type(label) == "string" and label ~= "" then drawLabel = label end
            draws[drawIndex] = {
                label = drawLabel,
                value = snapshotValue(value),
            }
            return value
        end

        attemptCtx.assume = function(condition)
            if not condition then error({ _marker = DISCARD_SIGNAL_MARKER }, 0) end
        end

        -- Catches property assertion failures, discard signals, skip signals, and user errors so sandbox restores run.
        local ok, err = xpcall(function()
            test.callback(attemptCtx)
        end, errorHandler)

        local restoreErrors = attemptCtx.sandbox:RestoreAll()

        if ok then
            if #restoreErrors > 0 then
                error(
                    formatFailureReport({
                        config = config,
                        attempt = attempt,
                        accepted = accepted,
                        discarded = discarded,
                        draws = draws,
                        formatValue = formatValue,
                        restoreErrors = restoreErrors,
                    }),
                    0
                )
            end
            accepted = accepted + 1
        elseif isDiscardSignal(err) then
            discarded = discarded + 1
            if #restoreErrors > 0 then
                error(
                    formatFailureReport({
                        config = config,
                        attempt = attempt,
                        accepted = accepted,
                        discarded = discarded,
                        draws = draws,
                        formatValue = formatValue,
                        underlyingError = "attempt discarded",
                        restoreErrors = restoreErrors,
                    }),
                    0
                )
            end
            if discarded > maxDiscards then
                error(
                    formatFailureReport({
                        config = config,
                        attempt = attempt,
                        accepted = accepted,
                        discarded = discarded,
                        draws = draws,
                        formatValue = formatValue,
                        underlyingError = string.format(
                            "exceeded maximum discards (%d) before reaching %d accepted runs",
                            maxDiscards,
                            config.runs
                        ),
                    }),
                    0
                )
            end
        elseif isSkipSignal(err) then
            if #restoreErrors > 0 then
                error(
                    formatFailureReport({
                        config = config,
                        attempt = attempt,
                        accepted = accepted,
                        discarded = discarded,
                        draws = draws,
                        formatValue = formatValue,
                        underlyingError = "attempt skipped",
                        restoreErrors = restoreErrors,
                    }),
                    0
                )
            end
            error(err, 0)
        else
            error(
                formatFailureReport({
                    config = config,
                    attempt = attempt,
                    accepted = accepted,
                    discarded = discarded,
                    draws = draws,
                    formatValue = formatValue,
                    underlyingError = err,
                    restoreErrors = restoreErrors,
                }),
                0
            )
        end
    end
end

return Property
