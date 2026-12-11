--- @meta
--- @diagnostic disable

--- Aggregated EmmyLua annotations for the DribbleSpec testing framework public API (1.0.0+).
--- Consumers should include this file in their code-workspace to enable IDE autocomplete and type hints.

---@class DribbleSpecTestOptions
---@field tags? string[] An optional array of tags for filtering (e.g., {"unit", "phase1", "server"})
---@field skip? boolean If true, this test or suite will be unconditionally skipped.
---@field only? boolean If true, only tests/suites marked with `only` will be executed.

---@alias DribbleSpecTestCallback fun(ctx: DribbleSpecTestContext)
---@alias DribbleSpecHookCallback fun(ctx: DribbleSpecTestContext)

---@class DribbleSpecTestContextMeta
---@field suiteName? string
---@field testName? string
---@field fullName string

---@class DribbleSpecExpectationModifier
---@field toBe fun(expected: any)
---@field toEqual fun(expected: any, options?: table)
---@field toBeTruthy fun()
---@field toBeFalsy fun()
---@field toBeNil fun()
---@field toThrow fun(errPattern?: string)
---@field toHaveBeenCalled fun()
---@field toHaveBeenCalledTimes fun(count: integer)
---@field toHaveBeenCalledWith fun(...)
---@field toBeUuid fun()
---@field toContain fun(needle: any) Substring for a string, element for an array
---@field toBeEntity fun()
---@field toHaveComponent fun(componentName: string)

---@class DribbleSpecExpectation : DribbleSpecExpectationModifier
---@field Not DribbleSpecExpectationModifier Negates the expectation

---@class DribbleSpecFixtureStateApi
---@field snapshot fun(options: table): DribbleSpecFixtureSnapshot
---@field restore fun()

---@class DribbleSpecFixtureSnapshot
---@field restore fun(self: DribbleSpecFixtureSnapshot)

---@class DribbleSpecFixtureApi
---@field entity fun(alias: string, overrides?: table): string Retrieves or spawns an entity fixture and returns its GUID
---@field item fun(alias: string, overrides?: table): string Retrieves or spawns an item fixture and returns its GUID
---@field character fun(alias: string, overrides?: table): string Retrieves or spawns a character fixture and returns its GUID
---@field state DribbleSpecFixtureStateApi State manipulation/snapshotting methods

---@class DribbleSpecTestSandbox
---@field TrackRestore fun(self: DribbleSpecTestSandbox, restoreFn: function) Per-test teardown: runs restoreFn after afterEach on pass, failure, and skip, last registered first; a throwing restoreFn fails a passing test
---@field RestoreAll fun(self: DribbleSpecTestSandbox): string[] Runs every tracked restore now and returns the errors of those that threw

---@class DribbleSpecWaitForEventOptions
---@field arity? integer Needed only for an event with several arities; otherwise read from the story
---@field timeoutTicks integer Fails the test after this many ticks without a matching event
---@field match? fun(...): boolean Receives the event arguments; only events it accepts end the wait

---@class DribbleSpecTestContext
---@field meta DribbleSpecTestContextMeta Metadata about the currently executing test/suite
---@field sandbox DribbleSpecTestSandbox Restores tracked state after the test or suite
---@field expect fun(actual: any): DribbleSpecExpectation Creates an expectation for the given value
---@field mockFn fun(impl?: function): table Creates a new mock function
---@field spyOn fun(target: table, methodName: string): table Replaces a method on a target object with a spy
---@field stub fun(target: table, methodName: string, impl: function): table Replaces a method on a target object with a mock implementation
---@field skip fun(reason?: string) Throws a SkipSignal to bypass the rest of the current test
---@field requireClient fun() Skips the test if it is not running in the client context
---@field requireServer fun() Skips the test if it is not running in the server context
---@field nextTick fun() Returns after one real game tick; call only from a test body or hook
---@field waitUntil fun(predicate: (fun(): boolean), opts: {timeoutTicks: integer}): (boolean, integer) Checks predicate once per real tick; returns true and the elapsed ticks, or fails the test after timeoutTicks
---@field waitForEvent fun(name: string, opts: DribbleSpecWaitForEventOptions): ... Server only: waits for the first matching Osiris event after the call and returns its arguments; resumes on the next tick, after every other listener of the event ran
---@field fixture DribbleSpecFixtureApi Fixture management API
---@field entityRef fun(source: any): table Retrieves a stable entity reference

---@class DribbleSpecTestFunction
---@field skip fun(name: string, optionsOrCallback: DribbleSpecTestOptions|DribbleSpecTestCallback, maybeCallback?: DribbleSpecTestCallback)
---@field only fun(name: string, optionsOrCallback: DribbleSpecTestOptions|DribbleSpecTestCallback, maybeCallback?: DribbleSpecTestCallback)
---@overload fun(name: string, optionsOrCallback: DribbleSpecTestOptions|DribbleSpecTestCallback, maybeCallback?: DribbleSpecTestCallback)

---@class DribbleSpecDescribeFunction
---@field skip fun(name: string, optionsOrCallback: DribbleSpecTestOptions|function, maybeCallback?: function)
---@field only fun(name: string, optionsOrCallback: DribbleSpecTestOptions|function, maybeCallback?: function)
---@overload fun(name: string, optionsOrCallback: DribbleSpecTestOptions|function, maybeCallback?: function)

---@class DribbleSpecGlobals
---@field describe DribbleSpecDescribeFunction Defines a test suite
---@field test DribbleSpecTestFunction Defines a test case
---@field it DribbleSpecTestFunction Alias for `test`
---@field beforeAll fun(callback: DribbleSpecHookCallback) Registers a hook to run once before all tests in the current suite
---@field beforeEach fun(callback: DribbleSpecHookCallback) Registers a hook to run before each test in the current suite
---@field afterEach fun(callback: DribbleSpecHookCallback) Registers a hook to run after each test in the current suite
---@field afterAll fun(callback: DribbleSpecHookCallback) Registers a hook to run once after all tests in the current suite
---@field expect fun(actual: any): DribbleSpecExpectation Creates an expectation for the given value
---@field entityRef fun(source: any): table Retrieves a stable entity reference
---@field skip fun(reason?: string) Throws a SkipSignal to bypass execution
---@field RunMine fun(options?: DribbleSpecRunOptions): table Runs tests filtered to the registered owner module; the result has status "pending" while tests wait for game ticks
---@field RegisterTestGlobals fun(options?: DribbleSpecRegisterOptions): DribbleSpecGlobals Returns the DribbleSpec API symbols

---@class DribbleSpecRunOptions: table
---@field onComplete? fun(run: table) Receives the final result; called after the last test, also when the run waits for game ticks
---@field disallowWait? string Internal: a reason; a wait in this run fails the test at once, so the run never returns "pending"
---@field testIds? string[] Internal: runs only tests whose full name matches exactly (ANDed with other filters); `{}` selects none; ignores `.only` focus

---@class DribbleSpecRegisterOptions
---@field ownerModuleUUID? string Defaults to current `ModuleUUID` when available; set explicitly when using `commandAlias`
---@field globalTags? string[] Appended to every `describe/test` metadata tags array
---@field commandAlias? string Optional extra console command that runs this mod's tests only; requires explicit `ownerModuleUUID`
---@field beforeRun? fun(options: table): (fun())|nil Called before a consumer run; the returned cleanup function is always called after the last test

---@param options? DribbleSpecRegisterOptions
---@return DribbleSpecGlobals
function RegisterTestGlobals(options) end

--- RegisterTestGlobals is the primary entrypoint for consumers.
--- Suggested usage: `D = RegisterTestGlobals({ ownerModuleUUID = ModuleUUID, commandAlias = "mytests" })`
---@param options? DribbleSpecRegisterOptions
---@return DribbleSpecGlobals
function Mods.Dribbles.RegisterTestGlobals(options) end

-- Provide autocomplete if users assign to `D` or use it directly
---@type DribbleSpecGlobals
D = {}
---@type DribbleSpecGlobals
Dribble = {}
---@type DribbleSpecGlobals
Dribbles = {}
---@type DribbleSpecGlobals
DribbleSpec = {}
