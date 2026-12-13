--- @meta
--- @diagnostic disable

--- Aggregated EmmyLua annotations for the DribbleSpec testing framework public API (1.0.0+).
--- Consumers should include this file in their code-workspace to enable IDE autocomplete and type hints.

---@class DribbleSpecTestOptions
---@field tags? string[] An optional array of tags for filtering (e.g., {"unit", "phase1", "server"})
---@field skip? boolean If true, this test or suite will be unconditionally skipped.
---@field only? boolean If true, only tests/suites marked with `only` will be executed.

---@class DribbleSpecPropertyOptions : DribbleSpecTestOptions
---@field runs? integer Number of accepted attempts (positive integer; defaults to 100, overridden by run-level `runs`)
---@field seed? integer Pins the effective nonnegative 31-bit seed directly (0..2147483647), overriding run-level `seed`
---@field maxShrinks? integer Maximum shrink replay attempts on failure (nonnegative integer; defaults to 500)
---@field propertyShrink? boolean Set to false to disable shrinking for this property (defaults to true)

---@alias DribbleSpecTestCallback fun(ctx: DribbleSpecTestContext)
---@alias DribbleSpecPropertyCallback fun(ctx: DribbleSpecPropertyContext)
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

---@class DribbleSpecResolvedRunOptions
---@field seed integer Resolved base seed for the active run
---@field runs? integer Resolved property run-count override when provided
---@field propertyShrink boolean Whether property shrinking is enabled for the active run

---@class DribbleSpecTestContext
---@field meta DribbleSpecTestContextMeta Metadata about the currently executing test/suite
---@field sandbox DribbleSpecTestSandbox Restores tracked state after the test or suite
---@field runOptions DribbleSpecResolvedRunOptions Resolved run options for the active run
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

---@class DribbleSpecPropertyContext
---@field meta DribbleSpecTestContextMeta Metadata about the currently executing property
---@field sandbox DribbleSpecTestSandbox Per-attempt sandbox restored after each generated attempt
---@field runOptions DribbleSpecResolvedRunOptions Resolved run options for the active run
---@field expect fun(actual: any): DribbleSpecExpectation Creates an expectation for the given value
---@field mockFn fun(impl?: function): table Creates a new mock function
---@field spyOn fun(target: table, methodName: string): table Replaces a method on a target object with a spy
---@field stub fun(target: table, methodName: string, impl: function): table Replaces a method on a target object with a mock implementation
---@field skip fun(reason?: string) Throws a SkipSignal to skip the entire property entry
---@field requireClient fun() Skips the property if it is not running in the client context
---@field requireServer fun() Skips the property if it is not running in the server context
---@field entityRef fun(source: any): table Retrieves a stable entity reference
---@field draw fun(gen: DribbleSpecGenerator<any>, label?: string): any Draws a value from a generator and records it for failure reporting
---@field assume fun(condition: any) Discards the current attempt (not the whole property) when condition is falsy

---@class DribbleSpecPropertyFunction
---@field skip fun(name: string, optionsOrCallback: DribbleSpecPropertyOptions|DribbleSpecPropertyCallback, maybeCallback?: DribbleSpecPropertyCallback)
---@field only fun(name: string, optionsOrCallback: DribbleSpecPropertyOptions|DribbleSpecPropertyCallback, maybeCallback?: DribbleSpecPropertyCallback)
---@overload fun(name: string, callback: DribbleSpecPropertyCallback)
---@overload fun(name: string, options: DribbleSpecPropertyOptions, callback: DribbleSpecPropertyCallback)

---@class DribbleSpecStringGenOptions
---@field minLen? integer Nonnegative minimum string length (defaults to 0)
---@field maxLen? integer Maximum string length >= minLen (defaults to max(32, minLen))
---@field alphabet? string Non-empty string of candidate characters

---@class DribbleSpecCollectionGenOptions
---@field minLen? integer Nonnegative minimum collection length (defaults to 0)
---@field maxLen? integer Maximum collection length >= minLen (defaults to max(16, minLen))

---@class DribbleSpecGenerator<T>
---@field _isGenerator boolean
---@field name string
---@field map fun(self: DribbleSpecGenerator<T>, fn: fun(value: T): any): DribbleSpecGenerator<any>
---@field filter fun(self: DribbleSpecGenerator<T>, predicate: fun(value: T): any): DribbleSpecGenerator<T>
---@field flatMap fun(self: DribbleSpecGenerator<T>, fn: fun(value: T): DribbleSpecGenerator<any>): DribbleSpecGenerator<any>

---@class DribbleSpecGenApi
---@field int fun(lo: integer, hi: integer): DribbleSpecGenerator<integer> Inclusive finite integer generator in [lo, hi]
---@field float fun(lo: number, hi: number): DribbleSpecGenerator<number> Finite float generator in [lo, hi]
---@field bool fun(): DribbleSpecGenerator<boolean> Boolean generator (simplest value: false)
---@field constant fun(value: any): DribbleSpecGenerator<any> Always yields value
---@field elements fun(values: any[]): DribbleSpecGenerator<any> Picks one element from a non-empty array
---@field oneOf fun(generators: DribbleSpecGenerator<any>[]): DribbleSpecGenerator<any> Picks one generator from a non-empty array and draws from it
---@field string fun(opts?: DribbleSpecStringGenOptions): DribbleSpecGenerator<string> Bounded string generator
---@field array fun(itemGen: DribbleSpecGenerator<any>, opts?: DribbleSpecCollectionGenOptions): DribbleSpecGenerator<any[]> Dense array generator with non-nil items
---@field dict fun(keyGen: DribbleSpecGenerator<any>, valueGen: DribbleSpecGenerator<any>, opts?: DribbleSpecCollectionGenOptions): DribbleSpecGenerator<table<any, any>> Dictionary generator with unique non-nil keys and non-nil values
---@field record fun(fields: table<string, DribbleSpecGenerator<any>>): DribbleSpecGenerator<table<string, any>> Record generator drawing string keys in sorted order; nil field values are omitted
---@field tuple fun(...: DribbleSpecGenerator<any>): DribbleSpecGenerator<table<integer, any>> Positional tuple generator returning a table with field `n` for arity
---@field optional fun(gen: DribbleSpecGenerator<any>): DribbleSpecGenerator<any|nil> Yields nil or draws from gen
---@field map fun(gen: DribbleSpecGenerator<any>, fn: fun(value: any): any): DribbleSpecGenerator<any> Transforms values produced by gen
---@field filter fun(gen: DribbleSpecGenerator<any>, predicate: fun(value: any): any): DribbleSpecGenerator<any> Retries up to 10 draws until predicate is truthy, then discards the attempt
---@field flatMap fun(gen: DribbleSpecGenerator<any>, fn: fun(value: any): DribbleSpecGenerator<any>): DribbleSpecGenerator<any> Draws from gen, then draws from the dependent generator returned by fn
---@field IsGenerator fun(value: any): boolean Returns true if value is a DribbleSpec generator

---@class DribbleSpecStatefulCommand<TState, TArgs>
---@field name string Unique non-empty command name
---@field pre? fun(state: TState): boolean Optional precondition; command is eligible only when this returns truthy
---@field args? DribbleSpecGenerator<TArgs> Optional generator for command arguments
---@field run fun(ctx: DribbleSpecPropertyContext, state: TState, args: TArgs) Executes the command against state

---@class DribbleSpecStatefulSpec<TInput, TState>
---@field input? DribbleSpecGenerator<TInput> Optional generator drawn once per attempt and passed to `setup(ctx, input)`
---@field setup fun(ctx: DribbleSpecPropertyContext, input: TInput): TState Creates fresh initial state for each attempt
---@field invariant fun(ctx: DribbleSpecPropertyContext, state: TState) Checked after `setup` and after every executed command
---@field maxSteps? integer Maximum command steps per attempt (positive integer; defaults to 40)
---@field commands DribbleSpecStatefulCommand<TState, any>[] Non-empty list of commands with unique names

---@class DribbleSpecDescribeFunction
---@field skip fun(name: string, optionsOrCallback: DribbleSpecTestOptions|function, maybeCallback?: function)
---@field only fun(name: string, optionsOrCallback: DribbleSpecTestOptions|function, maybeCallback?: function)
---@overload fun(name: string, optionsOrCallback: DribbleSpecTestOptions|function, maybeCallback?: function)

---@class DribbleSpecGlobals
---@field describe DribbleSpecDescribeFunction Defines a test suite
---@field test DribbleSpecTestFunction Defines a test case
---@field it DribbleSpecTestFunction Alias for `test`
---@field property DribbleSpecPropertyFunction Defines a property-based test entry
---@field gen DribbleSpecGenApi Generator constructors and combinators for property tests
---@field stateful fun(spec: DribbleSpecStatefulSpec<any, any>): DribbleSpecPropertyCallback Builds a stateful command-sequence callback for `property`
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
---@field seed? integer|"random" Base seed (0..2147483647) or "random" for property tests without a pinned property `seed` (defaults to 0)
---@field runs? integer Overrides the accepted attempt count for all property tests in this run (positive integer)
---@field maxShrinks? integer Overrides the shrink attempt budget for property tests in this run (nonnegative integer; defaults to 500)
---@field propertyShrink? boolean Set to false to disable shrinking for this run (defaults to true; mutation runs set false)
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
