local DribbleSpec = _G.DribbleSpec or Ext.Require("Shared/DribbleSpec/init.lua")
local Assertions = Ext.Require("Shared/DribbleSpec/Tests/Support/Assertions.lua")
local Agent = Ext.Require("Shared/DribbleSpec/Coverage/Agent.lua")
local Registry = Ext.Require("Shared/DribbleSpec/Core/Registry.lua")
local Runner = Ext.Require("Shared/DribbleSpec/Runner/Runner.lua")
local Options = Ext.Require("Shared/DribbleSpec/Runner/Options.lua")

local RUN_ID = "selftest-coverage"
local DATA = "DribbleSpecCoverage/" .. RUN_ID .. "/" .. (Ext.IsServer() and "server/" or "client/")

---@param errors string[]|nil
---@return CoverageAgent
local function createAgent(errors)
    local registry = Registry.Create()
    registry:BeginSuite("CovFixture", { ownerModuleUUID = ModuleUUID })
    registry:AddTest("runs probe 7", {}, function() Mods.Dribbles.Coverage.Runtime.L(7) end)
    registry:AddTest("fails after probe 8", {}, function()
        Mods.Dribbles.Coverage.Runtime.L(8)
        error("boom")
    end)
    registry:EndSuite()
    return Agent.Create({
        registry = registry,
        run = function(options)
            return Runner.Run({ registry = registry, options = Options.Normalize(options), clock = { NowMs = function() return 0 end } })
        end,
        state = {
            runId = RUN_ID,
            plan = { modTable = "Dribbles", testFilter = { name = "CovFixture" } },
            loaded = { [2] = true },
            errors = errors or {},
        },
    })
end

---@return table[]
local function readLines()
    local lines = {}
    for line in (Ext.IO.LoadFile(DATA .. "coverage.jsonl") or ""):gmatch("[^\n]+") do
        table.insert(lines, Ext.Json.Parse(line))
    end
    return lines
end

DribbleSpec.describe("DribbleSpec Coverage agent", { tags = { "coverage" } }, function()
    DribbleSpec.beforeEach(function()
        Ext.IO.SaveFile(DATA .. "coverage.jsonl", "")
    end)

    DribbleSpec.test("Load writes the tests and the load-time probes; Run writes each test's probes", function()
        local agent = createAgent()
        agent.Runtime.Take()
        agent.Runtime.L(3)
        Assertions.Equals(agent.Load(RUN_ID), "ok", "Load")
        Assertions.Equals(Ext.IO.LoadFile(DATA .. "tests.json"),
            Ext.Json.Stringify({ "CovFixture runs probe 7", "CovFixture fails after probe 8" }, { Beautify = false }), "tests.json")
        Assertions.Equals(agent.Run(RUN_ID, { "CovFixture runs probe 7", "CovFixture fails after probe 8" }), "ok", "Run")
        local lines = readLines()
        Assertions.Equals(#lines, 3, "lines")
        Assertions.Equals(lines[1].test .. " " .. table.concat(lines[1].files, ",") .. " " .. table.concat(lines[1].lines, ","),
            "load 2 3", "load line")
        Assertions.Equals(lines[2].status .. " " .. table.concat(lines[2].lines, ","), "passed 7", "first test")
        Assertions.Equals(lines[3].status .. " " .. table.concat(lines[3].lines, ","), "failed 8", "failed test still counts")
    end)

    DribbleSpec.test("Load refuses files that loaded unmeasured", function()
        Assertions.Equals(createAgent({ "deployed source differs from repo: A.lua" }).Load(RUN_ID),
            "error: deployed source differs from repo: A.lua", "Load")
    end)

    DribbleSpec.test("calls for another run fail", function()
        Assertions.Contains(createAgent().Run("other", {}), "coverage is not active for run other", "Run")
    end)
end)
