# DribbleSpec Guide



## What DribbleSpec provides

[DribbleSpec](https://www.nexusmods.com/baldursgate3/mods/21808) is a reusable BG3SE Lua test framework that provides:

- Jest-like test DSL (`describe`, `test`, `property`, `stateful`, hooks)
- Property-based generators (`gen`) with deterministic seeding, bounded shrinking, and stateful command sequences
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
- `property`
- `gen`
- `stateful`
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
- help: `!dribbles --help` (topic help: `!dribbles --help seed`, `!dribbles --help runs`)
- name filter: `!dribbles --name "migration"`
- tag filter: `!dribbles --tag runtime --tag inventory`
- context: `!dribbles --context server`
- fail fast: `!dribbles --fail-fast`
- property seed: `!dribbles --seed 42` or `!dribbles --seed random`
- property runs: `!dribbles --runs 200`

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

## Property-based and stateful testing

Property tests generate inputs, check invariants across many attempts, and shrink failures to smaller examples. Reuse your mod's registered `D` table, load property test files explicitly from your `Tests/_Init.lua`, and select them by tag or command alias:

```lua
-- Shared/MyMod/Tests/_Init.lua
Ext.Require("Shared/MyMod/Tests/Smoke.test.lua")
Ext.Require("Shared/MyMod/Tests/Properties.test.lua")
```

Run them with `!dribbles --tag property` or your registered alias `!mytests --tag property`.

### Stateless invariant example

```lua
D.describe("Math invariants", { tags = { "property" } }, function()
    D.property("clamping is idempotent", { runs = 100 }, function(ctx)
        local x = ctx.draw(D.gen.int(-200, 200), "x")
        local function clamp(v)
            return math.max(0, math.min(100, v))
        end

        ctx.expect(clamp(clamp(x))).toBe(clamp(x))
    end)
end)
```

### Dependent settings record example (synthetic)

This example uses a synthetic settings schema with no external mod dependency. Combine `D.gen.record` and `:flatMap` (or `D.gen.flatMap(g, fn)`) when one field constrains another:

```lua
local syntheticSettingGen = D.gen.elements({ "int", "bool" }):flatMap(function(kind)
    if kind == "int" then
        return D.gen.int(0, 50):flatMap(function(minVal)
            return D.gen.int(minVal, minVal + 50):flatMap(function(maxVal)
                return D.gen.record({
                    kind = D.gen.constant("int"),
                    min = D.gen.constant(minVal),
                    max = D.gen.constant(maxVal),
                    value = D.gen.int(minVal - 20, maxVal + 20),
                })
            end)
        end)
    end

    return D.gen.record({
        kind = D.gen.constant("bool"),
        value = D.gen.bool(),
    })
end)

local function repairSyntheticSetting(setting)
    if setting.kind == "int" then
        return math.max(setting.min, math.min(setting.max, setting.value))
    end
    return setting.value == true
end

D.describe("Synthetic settings repair", { tags = { "property" } }, function()
    D.property("repaired value always satisfies schema bounds", { runs = 100 }, function(ctx)
        local setting = ctx.draw(syntheticSettingGen, "setting")
        local repaired = repairSyntheticSetting(setting)

        if setting.kind == "int" then
            ctx.expect(repaired >= setting.min and repaired <= setting.max).toBeTruthy()
        else
            ctx.expect(type(repaired)).toBe("boolean")
        end
    end)
end)
```

### Stateful in-memory model example

`D.stateful(spec)` builds a property callback that generates a sequence of commands (up to `maxSteps`, default `40`), runs `invariant(ctx, state)` after `setup` and after every command, and shrinks failing command sequences. Keep the model in memory and recreate it inside `setup`:

```lua
D.describe("In-memory mod-list model", { tags = { "property", "stateful" } }, function()
    D.property("enable/disable stays consistent with order", { runs = 50 }, D.stateful({
        input = D.gen.array(D.gen.elements({ "mod_a", "mod_b", "mod_c" }), { minLen = 0, maxLen = 3 }),
        maxSteps = 20,
        setup = function(_ctx, initialMods)
            local state = { order = {}, enabled = {} }
            for _, id in ipairs(initialMods) do
                if state.enabled[id] == nil then
                    table.insert(state.order, id)
                    state.enabled[id] = true
                end
            end
            return state
        end,
        invariant = function(ctx, state)
            local seen = {}
            for _, id in ipairs(state.order) do
                ctx.expect(seen[id]).toBeNil()
                ctx.expect(state.enabled[id] ~= nil).toBeTruthy()
                seen[id] = true
            end
        end,
        commands = {
            {
                name = "add",
                args = D.gen.elements({ "mod_a", "mod_b", "mod_c", "mod_d" }),
                pre = function(state)
                    return #state.order < 4
                end,
                run = function(_ctx, state, id)
                    if state.enabled[id] == nil then
                        table.insert(state.order, id)
                        state.enabled[id] = true
                    end
                end,
            },
            {
                name = "toggle",
                args = D.gen.int(1, 4),
                pre = function(state)
                    return #state.order > 0
                end,
                run = function(_ctx, state, idx)
                    local id = state.order[((idx - 1) % #state.order) + 1]
                    state.enabled[id] = not state.enabled[id]
                end,
            },
        },
    }))
end)
```

### Lifetimes, cleanup, and isolation

- **Outer hooks run once per property entry.** `beforeAll`, `beforeEach`, `afterEach`, and `afterAll` wrap the whole `D.property` entry, not individual generated attempts.
- **Each attempt gets a fresh sandbox.** Doubles (`ctx.spyOn`, `ctx.stub`, `ctx.mockFn`) and `ctx.sandbox:TrackRestore(fn)` created inside an attempt are restored when that attempt ends.
- **Cleanup limits.** DribbleSpec cannot roll back arbitrary writes to captured outer tables, files, or live game state. Recreate mutable models inside the property body or `D.stateful` `setup`.

### Discard vs skip

- `ctx.assume(condition)` discards only the current attempt when `condition` is falsy (as does `D.gen.filter` after 10 failed retries). Too many discards fail the property rather than silently passing.
- `ctx.skip(reason)`, `ctx.requireServer()`, and `ctx.requireClient()` skip the entire property entry.

### Bounded shrinking and nondeterminism

- When an attempt fails, DribbleSpec replays and shrinks up to `maxShrinks` attempts (default `500`, configurable on the property or run options). Shrinking is bounded and makes no global minimum guarantee.
- After shrinking, DribbleSpec verifies that replaying the final failing draws reproduces the failure (outside the shrink budget). If replay does not reproduce the same failure, DribbleSpec prints a nondeterminism warning and retains the original failure.

### Reproducing failures and converting to `D.test`

When a property fails, DribbleSpec reports the base seed (when not pinned), effective seed, attempt counts, original draws, reduced draws, and a replay hint. Example output from a controlled failure (`buggyClamp` failing for `x > 120` with `seed = 7`, `runs = 100`):

```text
Property failed (baseSeed=7, seed=1295388300, attempt=2, accepted=1, discarded=0)
Shrink: shrinkAttempts=28, shrinkAccepted=5
Draws:
  x=414
Reduced draws:
  x=121
Replay: --seed 7 --runs 100
Error: .../ScriptExtender/Lua/Shared/DribbleSpec/Expect/Expect.lua:73: expect.toBeTruthy failed: expected truthy value, actual=false
```

Use either replay path with the same code, context, and deterministic setup:

1. **Replay from the run base seed (CLI):** pass `--seed <baseSeed>` and at least enough `--runs` to reach the failing attempt:
   `!mytests --tag demo-fail --seed 7 --runs 100`
2. **Replay from the effective property seed (pinned in code):** set `seed = 1295388300` in `D.property` options:

```lua
D.describe("clamp", { tags = { "demo-fail" } }, function()
    D.property("buggyClamp stays within [0, 100]", { seed = 1295388300, runs = 100 }, function(ctx)
        local x = ctx.draw(D.gen.int(0, 500), "x")
        ctx.expect(buggyClamp(x) <= 100).toBeTruthy()
    end)
end)
```

Once you understand the failure, turn the reduced example (`x = 121`) into a permanent regression `D.test`, fix the bug, and remove the temporary pinned `seed`:

```lua
D.test("clamp caps values above 120", function(ctx)
    ctx.expect(clamp(121)).toBe(100)
end)
```

### Run controls, seed precedence, and mutation mode

- `--runs <n>` (or `runOptions.runs`) overrides property-level `runs` (default `100`).
- `--seed <n|random>` (or `runOptions.seed`) sets the run base seed (default `0`). A property-level `seed` pins the effective seed directly and takes precedence over CLI `--seed`.
- Mutation testing runs properties with `propertyShrink = false` (zero-replay mode) so mutants are killed immediately without spending time shrinking.

### Choosing between `D.property` and waiting `D.test`

- Every generated attempt (including `setup`, commands, `invariant`, and replay) is synchronous. `ctx.nextTick`, `ctx.waitUntil`, and `ctx.waitForEvent` are rejected immediately inside a property attempt.
- Use `D.test` when a test needs live-save actions, game ticks, Osiris events, or fixture spawning. Follow [Waiting for the game](#waiting-for-the-game) and [E2E tests on a live save](#e2e-tests-on-a-live-save) for those tests.
- When a mixed run includes waiting `D.test` cases, the run returns `status = "pending"` and finishes on a later tick; read the final summary in the console or pass `onComplete = function(run) ... end` to `Run`/`RunMine`.
- Client-forwarded server runs (`--context server`), mutation runs, and coverage runs require immediate results and reject waits.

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
