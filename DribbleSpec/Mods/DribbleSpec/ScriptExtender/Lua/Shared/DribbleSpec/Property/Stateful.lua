--- Stateful command-sequence builder for DribbleSpec property testing.

local Source = Ext.Require("Shared/DribbleSpec/Property/Source.lua")
local Gen = Ext.Require("Shared/DribbleSpec/Property/Gen.lua")
local Format = Ext.Require("Shared/DribbleSpec/Expect/Format.lua")
local SkipSignal = Ext.Require("Shared/DribbleSpec/Runtime/SkipSignal.lua")

local Stateful = {}

local DEFAULT_MAX_STEPS = 40
local CONTINUE_CHOICE_BOUND = 7

local CapturedErrorMT = {
    __tostring = function(self)
        return self.traceback
    end,
}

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

---@param cmd any
---@param index integer
---@param seenNames table<string, boolean>
---@return table
local function validateCommand(cmd, index, seenNames)
    if type(cmd) ~= "table" then error(string.format("stateful(spec) commands[%d] must be a table", index), 4) end
    if type(cmd.name) ~= "string" or cmd.name == "" then
        error(string.format("stateful(spec) commands[%d].name must be a non-empty string", index), 4)
    end
    if seenNames[cmd.name] then error(string.format("stateful(spec) duplicate command name '%s'", cmd.name), 4) end
    seenNames[cmd.name] = true

    if cmd.pre ~= nil and type(cmd.pre) ~= "function" then
        error(string.format("stateful(spec) commands[%d].pre must be a function when provided", index), 4)
    end
    if cmd.args ~= nil and not Gen.IsGenerator(cmd.args) then
        error(string.format("stateful(spec) commands[%d].args must be a valid generator when provided", index), 4)
    end
    if type(cmd.run) ~= "function" then
        error(string.format("stateful(spec) commands[%d].run must be a function", index), 4)
    end

    return {
        name = cmd.name,
        pre = cmd.pre,
        args = cmd.args,
        run = cmd.run,
    }
end

---@param spec table
---@return table
local function validateSpec(spec)
    if type(spec) ~= "table" then error("stateful(spec) requires a spec table", 3) end
    if type(spec.setup) ~= "function" then error("stateful(spec) requires a setup(ctx, input) function", 3) end
    if type(spec.invariant) ~= "function" then error("stateful(spec) requires an invariant(ctx, state) function", 3) end
    if spec.input ~= nil and not Gen.IsGenerator(spec.input) then
        error("stateful(spec) input must be a valid generator when provided", 3)
    end

    local maxSteps = DEFAULT_MAX_STEPS
    if spec.maxSteps ~= nil then
        local maxStepsInt = nil
        if
            type(spec.maxSteps) == "number"
            and spec.maxSteps == spec.maxSteps
            and spec.maxSteps ~= math.huge
            and spec.maxSteps ~= -math.huge
        then
            maxStepsInt = math.tointeger(spec.maxSteps)
        end
        if maxStepsInt == nil or maxStepsInt < 1 then error("stateful(spec) maxSteps must be a positive integer", 3) end
        maxSteps = maxStepsInt
    end

    if type(spec.commands) ~= "table" or #spec.commands == 0 then
        error("stateful(spec) requires a non-empty commands list", 3)
    end

    local commands = {}
    local seenNames = {}
    for i = 1, #spec.commands do
        commands[i] = validateCommand(spec.commands[i], i, seenNames)
    end

    return {
        input = spec.input,
        setup = spec.setup,
        invariant = spec.invariant,
        maxSteps = maxSteps,
        commands = commands,
    }
end

---@param phase string
---@param hasInput boolean
---@param inputSnapshot any
---@param history table[]
---@param originalTraceback string
---@return string
local function formatStatefulFailure(phase, hasInput, inputSnapshot, history, originalTraceback)
    local lines = {
        "Stateful failure",
        "Phase: " .. phase,
    }
    if hasInput then table.insert(lines, "Input: " .. Format.Value(inputSnapshot)) end
    if #history == 0 then
        table.insert(lines, "Commands: (none)")
    else
        table.insert(lines, "Commands:")
        for i = 1, #history do
            local entry = history[i]
            if entry.hasArgs then
                table.insert(lines, string.format("  %d. %s(%s)", entry.index, entry.name, Format.Value(entry.args)))
            else
                table.insert(lines, string.format("  %d. %s", entry.index, entry.name))
            end
        end
    end
    table.insert(lines, originalTraceback)
    return table.concat(lines, "\n")
end

---@param err any
---@return any
local function captureErrorHandler(err)
    if Source.IsDiscardSignal(err) or Source.IsReplayRejectSignal(err) or SkipSignal.Is(err) then return err end
    if Source.IsCapturedError(err) then return err.traceback end
    return debug.traceback(tostring(err), 2)
end

--- Builds a stateful property callback compatible with D.property(name, opts, D.stateful(spec)).
---@param spec table
---@return fun(ctx: table)
function Stateful.Build(spec)
    local validated = validateSpec(spec)
    local commands = validated.commands
    local maxSteps = validated.maxSteps
    local inputGen = validated.input
    local setupFn = validated.setup
    local invariantFn = validated.invariant

    return function(ctx)
        if type(ctx) ~= "table" or type(ctx.draw) ~= "function" then
            error("stateful callback must be executed inside D.property()", 2)
        end

        local hasInput = inputGen ~= nil
        local input = nil
        local inputSnapshot = nil
        if hasInput then
            input = ctx.draw(inputGen, "input")
            inputSnapshot = snapshotValue(input)
        end

        local history = {}

        local function runPhase(phaseLabel, fn)
            -- Preserves original failure site and passes through discard/replay/skip signals.
            local ok, res = xpcall(fn, captureErrorHandler)
            if ok then return res end
            if Source.IsDiscardSignal(res) or Source.IsReplayRejectSignal(res) or SkipSignal.Is(res) then
                error(res, 0)
            end
            local formatted = formatStatefulFailure(phaseLabel, hasInput, inputSnapshot, history, tostring(res))
            error(
                setmetatable({
                    _capturedTraceback = true,
                    message = res,
                    traceback = formatted,
                }, CapturedErrorMT),
                0
            )
        end

        local state = runPhase("setup", function()
            return setupFn(ctx, input)
        end)

        runPhase("initial invariant", function()
            invariantFn(ctx, state)
        end)

        for stepIndex = 1, maxSteps do
            local eligible = {}
            for i = 1, #commands do
                local cmd = commands[i]
                if cmd.pre == nil then
                    eligible[#eligible + 1] = cmd
                else
                    local allowed = runPhase(string.format("step %d precondition (%s)", stepIndex, cmd.name), function()
                        return cmd.pre(state)
                    end)
                    if allowed then eligible[#eligible + 1] = cmd end
                end
            end

            if #eligible == 0 then break end

            local chosenCmd = nil
            local chosenArgs = nil
            local chosenHasArgs = false

            local stepGen = {
                _isGenerator = true,
                name = "stateful.step",
                draw = function(_, source)
                    return source:WithSpan("stateful.step", function()
                        if source:Choice(CONTINUE_CHOICE_BOUND) == 0 then return nil end
                        local cmdIndex = source:Choice(#eligible - 1) + 1
                        local cmd = eligible[cmdIndex]
                        local args = nil
                        if cmd.args ~= nil then args = cmd.args:draw(source) end
                        chosenCmd = cmd
                        chosenArgs = args
                        chosenHasArgs = cmd.args ~= nil
                        if cmd.args ~= nil then return { command = cmd.name, args = snapshotValue(args) } end
                        return cmd.name
                    end)
                end,
            }

            ctx.draw(stepGen, "step_" .. tostring(stepIndex))
            if chosenCmd == nil then break end

            history[#history + 1] = {
                index = stepIndex,
                name = chosenCmd.name,
                hasArgs = chosenHasArgs,
                args = snapshotValue(chosenArgs),
            }

            runPhase(string.format("step %d (%s)", stepIndex, chosenCmd.name), function()
                chosenCmd.run(ctx, state, chosenArgs)
            end)

            runPhase(string.format("step %d invariant (%s)", stepIndex, chosenCmd.name), function()
                invariantFn(ctx, state)
            end)
        end
    end
end

return Stateful
