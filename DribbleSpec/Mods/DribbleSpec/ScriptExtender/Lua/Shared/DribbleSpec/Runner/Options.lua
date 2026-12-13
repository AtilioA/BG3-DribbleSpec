local Options = {}

---@param value string
---@return string
local function stripQuotes(value)
    if type(value) ~= "string" then return "" end
    local len = #value
    if len >= 2 then
        local first = string.sub(value, 1, 1)
        local last = string.sub(value, len, len)
        if (first == '"' and last == '"') or (first == "'" and last == "'") then
            return string.sub(value, 2, len - 1)
        end
    end
    return value
end

--- BG3SE splits console commands on whitespace, so a quoted value can arrive as several tokens.
---@param args any[]
---@param index integer
---@return string value
---@return integer lastIndex
local function readValue(args, index)
    local value = tostring(args[index] or "")
    local quote = string.match(value, "^[\"']")
    if not quote or (#value >= 2 and string.sub(value, -1) == quote) then return stripQuotes(value), index end
    local joined = value
    for last = index + 1, #args do
        joined = joined .. " " .. tostring(args[last])
        if string.sub(joined, -1) == quote then return stripQuotes(joined), last end
    end
    -- An unterminated quote keeps its single token, so later options still apply.
    return value, index
end

local VALID_CONTEXTS = {
    any = true,
    client = true,
    server = true,
}

local QUIET_THRESHOLD = 100
local MAX_SEED = 0x7fffffff
local FNV_OFFSET_BASIS = 0x811c9dc5
local FNV_PRIME = 0x01000193
local randomSeedCounter = 0

---@param text string
---@return integer
local function fnv1a32(text)
    local hash = FNV_OFFSET_BASIS
    for i = 1, #text do
        hash = (hash ~ string.byte(text, i)) * FNV_PRIME
        hash = hash & 0xffffffff
    end
    return hash
end

---@param value any
---@param label string
---@return integer|"random"
local function validateSeedOption(value, label)
    if type(value) == "string" then
        if string.lower(value) == "random" then return "random" end
        error(
            string.format("DribbleSpec: %s must be 'random' or a nonnegative 31-bit integer (0..%d)", label, MAX_SEED),
            2
        )
    end
    if type(value) ~= "number" or value ~= math.floor(value) or value < 0 or value > MAX_SEED then
        error(
            string.format("DribbleSpec: %s must be 'random' or a nonnegative 31-bit integer (0..%d)", label, MAX_SEED),
            2
        )
    end
    return math.tointeger(value)
end

---@param value any
---@param label string
---@return integer
local function validateRunsOption(value, label)
    if type(value) ~= "number" or value ~= math.floor(value) or value < 1 or value == math.huge then
        error(string.format("DribbleSpec: %s must be a positive integer", label), 2)
    end
    local intVal = math.tointeger(value)
    if intVal == nil or intVal < 1 then error(string.format("DribbleSpec: %s must be a positive integer", label), 2) end
    return intVal
end

---@param value any
---@param label string
---@return integer
local function validateMaxShrinksOption(value, label)
    if type(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge or value < 0 then
        error(string.format("DribbleSpec: %s must be a nonnegative integer", label), 2)
    end
    local intVal = math.tointeger(value)
    if intVal == nil or intVal < 0 then
        error(string.format("DribbleSpec: %s must be a nonnegative integer", label), 2)
    end
    return intVal
end

---@param token string
---@return integer|"random"
local function parseSeedArg(token)
    if type(token) ~= "string" or token == "" then
        error("DribbleSpec: --seed requires 'random' or a nonnegative 31-bit integer", 2)
    end
    if string.lower(token) == "random" then return "random" end
    if string.match(token, "^%d+$") == nil then
        error(string.format("DribbleSpec: invalid --seed value '%s'; expected 'random' or 0..%d", token, MAX_SEED), 2)
    end
    local numeric = tonumber(token)
    if numeric == nil or numeric < 0 or numeric > MAX_SEED or numeric ~= math.floor(numeric) then
        error(string.format("DribbleSpec: invalid --seed value '%s'; expected 'random' or 0..%d", token, MAX_SEED), 2)
    end
    return math.tointeger(numeric)
end

---@param token string
---@return integer
local function parseRunsArg(token)
    if type(token) ~= "string" or token == "" or string.match(token, "^%d+$") == nil then
        error(
            string.format("DribbleSpec: invalid --runs value '%s'; expected a positive integer", tostring(token or "")),
            2
        )
    end
    local numeric = tonumber(token)
    return validateRunsOption(numeric, "--runs")
end

local HELP_TOPIC_ALIASES = {
    ["help"] = "help",
    ["-h"] = "help",
    ["--help"] = "help",
    ["name"] = "name",
    ["--name"] = "name",
    ["tag"] = "tag",
    ["--tag"] = "tag",
    ["context"] = "context",
    ["--context"] = "context",
    ["fail-fast"] = "fail-fast",
    ["--fail-fast"] = "fail-fast",
    ["failfast"] = "fail-fast",
    ["mod-uuid"] = "mod-uuid",
    ["--mod-uuid"] = "mod-uuid",
    ["moduuid"] = "mod-uuid",
    ["verbose"] = "verbose",
    ["--verbose"] = "verbose",
    ["-v"] = "verbose",
    ["quiet"] = "quiet",
    ["--quiet"] = "quiet",
    ["-q"] = "quiet",
    ["no-quiet"] = "no-quiet",
    ["--no-quiet"] = "no-quiet",
    ["seed"] = "seed",
    ["--seed"] = "seed",
    ["runs"] = "runs",
    ["--runs"] = "runs",
}

---@param topic string|nil
---@return string|nil
local function normalizeHelpTopic(topic)
    if type(topic) ~= "string" then return nil end

    local normalized = string.lower(topic)
    normalized = string.match(normalized, "^%s*(.-)%s*$")
    if normalized == nil or normalized == "" then return nil end

    local alias = HELP_TOPIC_ALIASES[normalized]
    if alias then return alias end

    if string.sub(normalized, 1, 1) == "-" then
        local trimmed = string.gsub(normalized, "^-+", "")
        if trimmed ~= "" then return HELP_TOPIC_ALIASES[trimmed] or trimmed end
    end

    return normalized
end

---@param options table|nil
---@return table
function Options.Normalize(options)
    local normalized = {}
    if type(options) == "table" then
        for k, v in pairs(options) do
            normalized[k] = v
        end
    end

    if type(normalized.tags) ~= "table" then normalized.tags = {} end

    if type(normalized.context) ~= "string" or normalized.context == "" then
        normalized.context = "any"
    else
        normalized.context = string.lower(normalized.context)
    end

    if VALID_CONTEXTS[normalized.context] ~= true then normalized.context = "any" end

    normalized.failFast = normalized.failFast == true
    normalized.verbose = normalized.verbose == true
    normalized.quiet = normalized.quiet == true
    normalized.noQuiet = normalized.noQuiet == true
    normalized.help = normalized.help == true
    normalized.helpTopic = normalizeHelpTopic(normalized.helpTopic)
    if type(normalized.ownerModuleUUID) ~= "string" or normalized.ownerModuleUUID == "" then
        normalized.ownerModuleUUID = nil
    end
    normalized.unknownArgs = normalized.unknownArgs or {}

    local testIds = normalized.testIds
    if testIds ~= nil then
        local valid = type(testIds) == "table"
        if valid then
            local count = 0
            for _ in pairs(testIds) do
                count = count + 1
            end
            for i = 1, count do
                if type(testIds[i]) ~= "string" then
                    valid = false
                    break
                end
            end
        end
        if not valid then error("DribbleSpec: options.testIds must be an array of test full names") end
    end

    if normalized.seed ~= nil then normalized.seed = validateSeedOption(normalized.seed, "options.seed") end

    if normalized.runs ~= nil then normalized.runs = validateRunsOption(normalized.runs, "options.runs") end

    if normalized.maxShrinks ~= nil then
        normalized.maxShrinks = validateMaxShrinksOption(normalized.maxShrinks, "options.maxShrinks")
    end

    if normalized.propertyShrink == nil then
        normalized.propertyShrink = true
    elseif type(normalized.propertyShrink) ~= "boolean" then
        error("DribbleSpec: options.propertyShrink must be a boolean")
    end

    return normalized
end

---@param args any[]
---@return table
function Options.ParseArgs(args)
    local options = Options.Normalize({
        tags = {},
        unknownArgs = {},
    })

    local i = 1
    if type(args[1]) == "string" then
        local commandName = string.lower(args[1])
        if commandName == "dribbles" or commandName == "d" then i = 2 end
    end

    while i <= #args do
        local token = tostring(args[i])

        if token == "--help" or token == "-h" then
            options.help = true
            local topic = normalizeHelpTopic(args[i + 1])
            if topic ~= nil and topic ~= "help" then
                options.helpTopic = topic
                i = i + 1
            end
        elseif token == "--fail-fast" then
            options.failFast = true
        elseif token == "--verbose" or token == "-v" then
            options.verbose = true
        elseif token == "--quiet" or token == "-q" then
            options.quiet = true
        elseif token == "--no-quiet" then
            options.noQuiet = true
        elseif token == "--name" then
            options.namePattern, i = readValue(args, i + 1)
        elseif token == "--tag" then
            local tag
            tag, i = readValue(args, i + 1)
            if tag ~= "" then table.insert(options.tags, tag) end
        elseif token == "--context" then
            options.context, i = readValue(args, i + 1)
        elseif token == "--mod-uuid" then
            options.ownerModuleUUID, i = readValue(args, i + 1)
        elseif token == "--seed" then
            if i + 1 > #args then error("DribbleSpec: --seed requires 'random' or a nonnegative 31-bit integer") end
            local rawSeed
            rawSeed, i = readValue(args, i + 1)
            options.seed = parseSeedArg(rawSeed)
        elseif token == "--runs" then
            if i + 1 > #args then error("DribbleSpec: --runs requires a positive integer") end
            local rawRuns
            rawRuns, i = readValue(args, i + 1)
            options.runs = parseRunsArg(rawRuns)
        else
            table.insert(options.unknownArgs, token)
        end

        i = i + 1
    end

    return Options.Normalize(options)
end

---@param options table
---@param testCount integer
---@return boolean
function Options.ShouldUseQuietMode(options, testCount)
    if options.noQuiet == true then return false end
    if options.quiet == true then return true end
    return testCount > QUIET_THRESHOLD
end

--- Resolves `options.seed == "random"` once into a nonnegative 31-bit integer using an external clock source.
---@param options table
---@param clock table|nil
---@return table
function Options.ResolveSeed(options, clock)
    if type(options) == "table" and options.seed == "random" then
        local resolved = {}
        for k, v in pairs(options) do
            resolved[k] = v
        end
        local nowMs = 0
        if type(clock) == "table" and type(clock.NowMs) == "function" then nowMs = clock.NowMs() or 0 end
        randomSeedCounter = randomSeedCounter + 1
        resolved.seed = fnv1a32(tostring(nowMs) .. ":" .. tostring(randomSeedCounter)) & MAX_SEED
        return resolved
    end
    return options
end

return Options
