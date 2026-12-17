local ConsoleIO = {}

local HELP_TOPICS = {
    "name",
    "tag",
    "context",
    "fail-fast",
    "verbose",
    "quiet",
    "mod-uuid",
    "seed",
    "runs",
}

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
    ["verbose"] = "verbose",
    ["--verbose"] = "verbose",
    ["-v"] = "verbose",
    ["quiet"] = "quiet",
    ["--quiet"] = "quiet",
    ["-q"] = "quiet",
    ["no-quiet"] = "no-quiet",
    ["--no-quiet"] = "no-quiet",
    ["mod-uuid"] = "mod-uuid",
    ["--mod-uuid"] = "mod-uuid",
    ["moduuid"] = "mod-uuid",
    ["seed"] = "seed",
    ["--seed"] = "seed",
    ["runs"] = "runs",
    ["--runs"] = "runs",
}

---@param topic string|nil
---@return string|nil
function ConsoleIO.NormalizeHelpTopic(topic)
    if type(topic) ~= "string" then
        return nil
    end

    local normalized = string.lower(topic)
    normalized = string.match(normalized, "^%s*(.-)%s*$")
    if normalized == nil or normalized == "" then
        return nil
    end

    local alias = HELP_TOPIC_ALIASES[normalized]
    if alias then
        return alias
    end

    if string.sub(normalized, 1, 1) == "-" then
        local trimmed = string.gsub(normalized, "^-+", "")
        if trimmed ~= "" then
            return HELP_TOPIC_ALIASES[trimmed] or trimmed
        end
    end

    return normalized
end

---@param printLine fun(message: string)
local function printOverview(printLine)
    printLine("DribbleSpec CLI")
    printLine("")
    printLine("Usage:")
    printLine("  dribbles [options]")
    printLine("  d [options]")
    printLine("  dribbles --help [topic]")
    printLine("")
    printLine("Options:")
    printLine("  -h, --help [topic]             Show overview help or detailed topic help")
    printLine("  --name <pattern>               Match test fullName by plain case-insensitive substring")
    printLine("  --tag <tag>                    Require tagged tests; repeat to require all tags (AND)")
    printLine("  --context <client|server|any>  Filter by context tag semantics (default: any)")
    printLine("  --fail-fast                    Stop run after first failure")
    printLine("  -v, --verbose                  Print assertion and hook details")
    printLine("  -q, --quiet                    Collapse passing tests; show only failures")
    printLine("  --no-quiet                     Force full output even with many tests")
    printLine("  --mod-uuid <uuid>              Filter run to the owner module UUID")
    printLine("  --seed <N|random>              Set property base seed (0..2147483647 or random; default: 0)")
    printLine("  --runs <N>                     Override property run count (positive integer; default: 100)")
    printLine("")
    printLine("Defaults:")
    printLine("  --context any")
    printLine("")
    printLine("Topic help:")
    printLine("  dribbles --help tag")
    printLine("  dribbles --help context")
    printLine("  dribbles --help --name")
    printLine("  dribbles --help seed")
    printLine("  dribbles --help runs")
    printLine("")
    printLine("Examples:")
    printLine("  dribbles")
    printLine("  d --name phase2")
    printLine("  dribbles --name phase2")
    printLine("  dribbles --tag runtime --tag server")
    printLine("  dribbles --context server")
    printLine("  dribbles --tag property --seed random --runs 50")
end

---@param printLine fun(message: string)
---@param topic string
local function printTopicHelp(printLine, topic)
    if topic == "name" then
        printLine("Topic: name")
        printLine("  Syntax: --name <pattern>")
        printLine("  Matches test fullName by case-insensitive plain substring.")
        printLine("  Quote a pattern with spaces. A run that selects no tests fails.")
        printLine("  Example: dribbles --name \"vendor stock\"")
        return true
    end

    if topic == "tag" then
        printLine("Topic: tag")
        printLine("  Syntax: --tag <tag>")
        printLine("  repeatable: each --tag adds another required tag (AND semantics).")
        printLine("  Matching is case-insensitive across suite and test tags.")
        printLine("  Example: dribbles --tag runtime --tag server")
        return true
    end

    if topic == "context" then
        printLine("Topic: context")
        printLine("  Syntax: --context <client|server|any>")
        printLine("  any: include all tests regardless of context tags.")
        printLine("  client: include untagged + client-tagged; exclude server-only tagged tests.")
        printLine("  server: include untagged + server-tagged; exclude client-only tagged tests.")
        printLine("  Client sessions requesting --context server route execution to server context.")
        printLine("  Example: dribbles --context server")
        return true
    end

    if topic == "fail-fast" then
        printLine("Topic: fail-fast")
        printLine("  Syntax: --fail-fast")
        printLine("  Stops execution after the first failure in the current run.")
        printLine("  Example: dribbles --fail-fast")
        return true
    end

    if topic == "verbose" then
        printLine("Topic: verbose")
        printLine("  Syntax: -v | --verbose")
        printLine("  Prints assertion and hook details for each executed test.")
        printLine("  Example: dribbles --verbose")
        return true
    end

    if topic == "quiet" then
        printLine("Topic: quiet")
        printLine("  Syntax: -q | --quiet")
        printLine("  Collapses passing tests; only shows suite summaries and failures.")
        printLine("  Automatically enabled when >100 tests are selected (opt-out with --no-quiet).")
        printLine("  Useful for LLM context budgets and large test suites.")
        printLine("  Example: dribbles --quiet")
        return true
    end

    if topic == "no-quiet" then
        printLine("Topic: no-quiet")
        printLine("  Syntax: --no-quiet")
        printLine("  Forces full output even when >100 tests would trigger quiet mode.")
        printLine("  Use when you need to see all passing test names.")
        printLine("  Example: dribbles --no-quiet")
        return true
    end

    if topic == "mod-uuid" then
        printLine("Topic: mod-uuid")
        printLine("  Syntax: --mod-uuid <uuid>")
        printLine("  Filters the run to tests registered with that owner module UUID.")
        printLine("  Example: dribbles --mod-uuid 00000000-0000-0000-0000-000000000000")
        return true
    end

    if topic == "seed" then
        printLine("Topic: seed")
        printLine("  Syntax: --seed <N|random>")
        printLine("  Sets the base seed for D.property tests (0..2147483647, or 'random').")
        printLine("  Properties with an explicit seed ignore the run base seed.")
        printLine("  Example: dribbles --tag property --seed random")
        printLine("  Replay:  dribbles --tag property --seed 42")
        return true
    end

    if topic == "runs" then
        printLine("Topic: runs")
        printLine("  Syntax: --runs <N>")
        printLine("  Overrides the case count for D.property tests (positive integer; default 100).")
        printLine("  Does not change ordinary D.test execution counts.")
        printLine("  Example: dribbles --tag property --runs 50")
        return true
    end

    return false
end

---@param message string
function ConsoleIO.PrintLine(message)
    Ext.Utils.Print(message)
end

---@param message string
function ConsoleIO.PrintWarning(message)
    Ext.Utils.PrintWarning(message)
end

---@param printLine fun(message: string)
---@param topic string|nil
function ConsoleIO.PrintHelp(printLine, topic)
    local resolvedTopic = ConsoleIO.NormalizeHelpTopic(topic)
    if resolvedTopic ~= nil and resolvedTopic ~= "help" then
        local found = printTopicHelp(printLine, resolvedTopic)
        if not found then
            printLine(string.format("Unknown help topic '%s'.", tostring(topic)))
            printLine("Available topics: " .. table.concat(HELP_TOPICS, ", "))
        end
        return
    end

    printOverview(printLine)
end

return ConsoleIO
