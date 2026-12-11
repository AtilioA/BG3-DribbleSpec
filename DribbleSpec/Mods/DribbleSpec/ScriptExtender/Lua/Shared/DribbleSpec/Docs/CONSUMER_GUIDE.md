# DribbleSpec Guide



## What DribbleSpec provides

[DribbleSpec](https://www.nexusmods.com/baldursgate3/mods/21808) is a reusable BG3SE Lua test framework that provides:

- Jest-like test DSL (`describe`, `test`, hooks)
- Assertions (`expect`, core + entity matchers)
- Doubles (`mockFn`, `spyOn`, `stub`, via test `ctx`)
- Runtime helpers (`requireClient`, `requireServer`, `nextTick`, `waitUntil`, `waitForEvent`)
- Fixture pipeline (preplaced first, spawn fallback)
- Entity helpers (`entityRef`)
- (Some advanced features in development)
- IDE helpers ([`DribblesIdeHelpers.lua`](https://raw.githubusercontent.com/AtilioA/DribbleSpec/refs/heads/main/DribbleSpec/Mods/DribbleSpec/ScriptExtender/Lua/Shared/DribbleSpec/Docs/DribblesIdeHelpers.lua))

## Quick start

1. Ensure DribbleSpec is loaded in your mod load order.
2. Call `RegisterTestGlobals(options?)` and assign the returned table wherever you want to use it:

```lua
local D = RegisterTestGlobals()
```

You can configure one-time defaults for your mod:

```lua
local D = RegisterTestGlobals({
    globalTags = { "mymod" },
    commandAlias = "mytests",
    ownerModuleUUID = ModuleUUID
})

```

This will:
1. Register a console command `!mytests` that runs only your mod's tests;
2. Tag all your tests with `mymod` so they can be filtered by `dribbles --tag mymod`;

This returns a fresh symbol table with all relevant exports:

## Exported symbols

`RegisterTestGlobals()` will return a table with:

- `describe`
- `test`
- `it`
- `beforeAll`
- `beforeEach`
- `afterEach`
- `afterAll`
- `expect`
- `entityRef`
- `skip`
- `RunMine`

`RegisterTestGlobals(options?)` accepts an optional table and returns a fresh export table each time. Your mod decides where to assign it (`D`, `Dribbles`, local variable, etc.).

## Minimal test file example

```lua
local D = RegisterTestGlobals()

D.describe("MyMod smoke", { tags = { "unit" } }, function()
    D.test("basic truthiness", function()
        D.expect(true).toBeTruthy()
    end)
end)
```

## Test loading setup

DribbleSpec does not auto-discover consumer tests. Create a small init file for your test suite and load it explicitly when you want tests registered:

```lua
-- Shared/MyMod/Tests/_Init.lua
Ext.Require("Shared/MyMod/Tests/Smoke.test.lua")
Ext.Require("Shared/MyMod/Tests/Runtime.test.lua")
```

Then require that test init file from your mod's own debug bootstrap, dev-only init path, or other explicit entrypoint before running `dribbles`.

## Running tests

Use DribbleSpec console command:

- run all loaded tests: `!dribbles` (or shorthand `!d`)
- help: `!dribbles --help`
- name filter: `!dribbles --name "migration"`
- tag filter: `!dribbles --tag runtime --tag inventory`
- context: `!dribbles --context server`
- fail fast: `!dribbles --fail-fast`

A run that selects no tests in its context fails with a warning. Each run covers one context, so run client-only tests from the client.

If you set `commandAlias` in `RegisterTestGlobals`, use that alias to run only your mod-owned tests:

- run only this mod: `!mytests`

## Skipping tests

### Static (registration time)

```lua
D.test.skip("not ready", function() ... end)
D.describe.skip("whole suite", function() ... end)
```

### Dynamic (runtime)

Use `D.skip(reason)` (standalone) or `ctx.skip(reason)` (inside test body) to skip based on runtime conditions:

```lua
D.describe("Optional integration", { tags = { "entity" } }, function()
    D.test("resolves preplaced entity", function(ctx)
    		ctx.expect(MY_GUID).toBeUuid()
        local entity = Ext.Entity.Get(MY_GUID)
        if entity == nil then
            D.skip("Entity not in current save")
        end
        ctx.expect(entity).toBeEntity()
    end)
end)
```

`ctx.requireClient()` and `ctx.requireServer()` are shorthand skips for context guards.

## Waiting for the game

Test bodies, `beforeEach`, `afterEach`, and teardown functions can wait for real game ticks:

- `ctx.nextTick()` returns after one game tick.
- `ctx.waitUntil(predicate, { timeoutTicks = n })` checks `predicate` once per tick. It returns `true` and the elapsed ticks. If `predicate` is still false after `n` ticks, the test fails and the message names the bound.

```lua
D.test("moves the item to the camp chest", function(ctx)
    Osi.ToInventory(item, campChest)
    ctx.waitUntil(function()
        return Osi.GetInventoryOwner(item) == campChest
    end, { timeoutTicks = 30 })
end)
```

`ctx.waitForEvent(name, { timeoutTicks, match, arity })` waits on the server for an Osiris event and returns its arguments:

```lua
D.test("adds a potion to the host", function(ctx)
    local host = Osi.GetHostCharacter()
    Ext.OnNextTick(function()
        Osi.TemplateAddTo(POTION_TEMPLATE, host, 1, 0)
    end)
    local item, holder = ctx.waitForEvent("AddedTo", {
        timeoutTicks = 30,
        match = function(_, inventoryHolder)
            return inventoryHolder == host
        end,
    })
end)
```

- DribbleSpec reads the arity from the story (`Osi[name].Arities`). Pass `arity` only for an event with several arities; an arity the story does not have, or an unknown event, raises an error.
- Only events that fire after the call count. Start the engine action after the wait starts (for example, from `Ext.OnNextTick`) when the event can fire in the same frame.
- `match` (optional) receives the event arguments; only an event it accepts ends the wait. A `match` that throws fails the test.
- The test resumes on the next tick, so every other listener of the event (the mod under test, other mods) has run before you assert. Osiris does not order listeners of the same event.
- DribbleSpec removes its listener when the wait ends: on success, timeout, a throwing `match`, or a test failure.
- On the client, `ctx.waitForEvent` raises an error, because `Ext.Osiris` exists only on the server.

Rules:

- Bound every wait in ticks. Do not wait for a fixed time.
- Call waits only from a test body, a hook, or a teardown function. DribbleSpec runs each run in one coroutine; a wait from an engine callback (an Osiris listener, a tick subscription) or from another coroutine raises an error.
- A run whose tests never wait ends in the same call. A run that waits returns a result with `status = "pending"` and ends on a later tick. Read the final summary from the console output, or pass `onComplete = function(run) ... end` to `Run`/`RunMine`.
- The `beforeRun` cleanup runs after the last test.
- Only one run can be active. A run started while another run waits is refused.
- A server run started from the client (`--context server`), a mutation run, and a coverage run cannot wait: a wait in such a run fails the test at once. Run these tests from the server console.

## E2E tests on a live save

An E2E test runs against whatever save is loaded. A passing E2E test proves something only if it can go red. For each test:

- **Pin every input the code path reads**, including the mod's own enable toggle and other mods' settings. Set each one with `ctx.sandbox:TrackRestore` to undo it.
- **Require a clean slate.** Skip when the save already holds what the test creates (same item template, same flag). Teardown removes only what the test added.
- **Require the actors.** Skip when a character the test uses is absent or not in the host's party.
- **Make the expected value differ from the start value.** If the save's configuration makes them equal, skip with the reason.
- **Prove red once.** Revert or disable the behavior under test and run the test: it must fail. Record the result in the commit or PR.
- **Prefer the real trigger.** Dispatch the engine action and wait for its event. When the test calls a handler directly, say so in a comment: it skips the mod's event wrappers (enable checks, listener registration).

## Unit test example

```lua

D.describe("Settings model", { tags = { "unit" } }, function()
    D.test("toEqual enabled", function()
        local expected = {
            stable = { enabled = true },
        }
        local actual = {
            stable = { enabled = true },
        }

        D.expect(actual).toEqual(expected)
    end)
end)
```

## Entity test example (server)

Example: `entity.DisplayName` assertions should run in server context.

```lua
D.describe("Entity checks", { tags = { "entity", "server" } }, function()
    D.test("preplaced entity has DisplayName", function(ctx)
        ctx.requireServer()

        local guid = "3ed74f06-3c60-42dc-83f6-f034cb47c679"
        local entity = Ext.Entity.Get(guid)
        if entity == nil then
            return
        end

        ctx.expect(guid).toBeUuid()
        ctx.expect(entity).toBeEntity()
        ctx.expect(entity).toHaveComponent("DisplayName")

        local ref = ctx.entityRef(guid)
        ctx.expect(ref).toBeEntity()
    end)
end)
```

## Doubles example

```lua
D.describe("Doubles", { tags = { "unit" } }, function()
    D.test("spy and assertions", function(ctx)
        local target = {
            Add = function(a, b)
                return a + b
            end,
        }

        local spy = ctx.spyOn(target, "Add")
        local value = target.Add(2, 3)

        ctx.expect(value).toBe(5)
        ctx.expect(spy).toHaveBeenCalledTimes(1)
        ctx.expect(spy).toHaveBeenCalledWith(2, 3)
    end)
end)
```

```lua
D.describe("Inventory service", { tags = { "unit" } }, function()
    D.test("stub replaces an existing method for this test", function(ctx)
        local inventory = {
            Count = function(itemId)
                return 1
            end,
        }
        local stub = ctx.stub(inventory, "Count", function(itemId)
            return 99
        end)
        local count = inventory.Count("potion")
        ctx.expect(count).toBe(99)
        ctx.expect(stub).toHaveBeenCalledTimes(1)
        ctx.expect(stub).toHaveBeenCalledWith("potion")
    end)
end)
```

## Fixture example

```lua
D.describe("Fixture usage", { tags = { "runtime", "entity" } }, function()
    D.test("spawn fallback fixture and restore state", function(ctx)
        local snapshot = ctx.fixture.state.snapshot({
            player = true,
        })

        local handle = ctx.fixture.entity("test_dummy")
        ctx.expect(handle).toBeTruthy()

        snapshot:restore()
    end)
end)
```

## Per-test teardown

`ctx.sandbox:TrackRestore(fn)` registers a teardown function for the current test. DribbleSpec runs it after `afterEach`, whether the test passed, failed, or was skipped. Teardown functions run last registered first, so teardown reverses setup.

A teardown function that throws fails a passing test, with the same rules as `afterEach`. The other teardown functions still run.

Example: set an MCM option for one test and restore the player's value:

```lua
D.test("sends books when the option is on", function(ctx)
    local previous = MCM.Get("send_books")
    MCM.Set("send_books", true)
    ctx.sandbox:TrackRestore(function()
        MCM.Set("send_books", previous)
    end)

    -- ...
end)
```

## Extending DribbleSpec for mod-specific needs

Use runner options to plug custom fixture behavior:

```lua
local run = D.RunMine({
    fixtureProviders = {
        {
            name = "mod-preplaced",
            Resolve = function(request)
                if request.alias == "boss" then
                    return {
                        guid = "11111111-2222-3333-4444-555555555555",
                        value = Ext.Entity.Get("11111111-2222-3333-4444-555555555555"),
                    }
                end
                return nil
            end,
        },
    },
})
```

Other extension points coming in the future.

***DribbleSpec is in beta and still evolving. While it is used in practice and even to actively test itself, some advanced features may be unreliable, and breaking API changes are still possible.***


<!-- - `fixtureAliases` for alias-to-spec lookup -->
<!-- - `fixtureSpawner` for custom spawn behavior -->
<!-- - `--tag destructive` for explicitly opt-in world mutation suites -->
