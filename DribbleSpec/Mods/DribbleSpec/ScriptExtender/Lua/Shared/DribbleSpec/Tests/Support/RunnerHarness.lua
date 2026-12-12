local Registry = Ext.Require("Shared/DribbleSpec/Core/Registry.lua")
local ApiBinder = Ext.Require("Shared/DribbleSpec/Core/ApiBinder.lua")
local Runner = Ext.Require("Shared/DribbleSpec/Runner/Runner.lua")

local Harness = {}

---@param registry table
---@return table
local function createDsl(registry)
    local dsl = {}
    ApiBinder.Bind(dsl, registry)
    return dsl
end

---@param registerFn fun(dsl: table)
---@param options table|nil
---@return table
function Harness.Run(registerFn, options)
    local registry = Registry.Create()
    local dsl = createDsl(registry)
    registerFn(dsl)

    return Runner.Run({
        registry = registry,
        options = options or {},
        clock = {
            NowMs = function()
                return 0
            end,
        },
    })
end

return Harness
