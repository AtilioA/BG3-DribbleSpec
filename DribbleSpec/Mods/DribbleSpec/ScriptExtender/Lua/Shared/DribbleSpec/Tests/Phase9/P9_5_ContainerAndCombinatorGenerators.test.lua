local DribbleSpec = _G.DribbleSpec or Ext.Require("Shared/DribbleSpec/init.lua")
local Assertions = Ext.Require("Shared/DribbleSpec/Tests/Support/Assertions.lua")
local RunnerHarness = Ext.Require("Shared/DribbleSpec/Tests/Support/RunnerHarness.lua")

DribbleSpec.describe(
    "DribbleSpec Phase9 P9.5 container and combinator generators",
    { tags = { "unit", "phase9", "property" } },
    function()
        DribbleSpec.test("array supports min=max, empty collections, maxLen, and bounded defaults", function()
            local Random = Ext.Require("Shared/DribbleSpec/Property/Random.lua")
            local Source = Ext.Require("Shared/DribbleSpec/Property/Source.lua")
            local Gen = DribbleSpec.gen

            -- min=max fixed length
            local fixedGen = Gen.array(Gen.int(1, 5), { minLen = 3, maxLen = 3 })
            local rng = Random.Create(11)
            for _ = 1, 20 do
                local arr = fixedGen:draw(Source.FromRng(rng))
                Assertions.Equals(#arr, 3, "fixed array length is 3")
                for i = 1, 3 do
                    Assertions.Equals(arr[i] ~= nil, true, "dense item at " .. tostring(i))
                end
            end

            -- Choice 0 stops immediately for empty collection
            local emptyGen = Gen.array(Gen.int(1, 10), { minLen = 0, maxLen = 5 })
            local emptyArr = emptyGen:draw(Source.FromChoices({ 0 }))
            Assertions.Equals(#emptyArr, 0, "choice 0 yields empty array")

            -- Bounded defaults and maxLen respected
            local defaultGen = Gen.array(Gen.bool())
            local sawNonEmpty = false
            for _ = 1, 40 do
                local arr = defaultGen:draw(Source.FromRng(rng))
                Assertions.Equals(type(arr) == "table" and #arr <= 16, true, "default array bounded")
                if #arr > 0 then sawNonEmpty = true end
            end
            Assertions.Equals(sawNonEmpty, true, "default array produces non-empty samples")

            -- Expected validation errors for invalid array length bounds.
            Assertions.Equals(pcall(Gen.array, Gen.bool(), { minLen = -1, maxLen = 2 }), false, "negative minLen")
            -- Expected validation error for minLen > maxLen.
            Assertions.Equals(pcall(Gen.array, Gen.bool(), { minLen = 4, maxLen = 2 }), false, "minLen > maxLen")
        end)

        DribbleSpec.test("dict counts unique keys, respects bounds, and terminates on impossible key counts", function()
            local Random = Ext.Require("Shared/DribbleSpec/Property/Random.lua")
            local Source = Ext.Require("Shared/DribbleSpec/Property/Source.lua")
            local Gen = DribbleSpec.gen

            local rng = Random.Create(22)
            local dictGen = Gen.dict(Gen.int(1, 20), Gen.string({ minLen = 1, maxLen = 4 }), { minLen = 2, maxLen = 4 })
            for _ = 1, 25 do
                local d = dictGen:draw(Source.FromRng(rng))
                local count = 0
                for k, v in pairs(d) do
                    Assertions.Equals(type(k), "number", "dict key is number")
                    Assertions.Equals(type(v), "string", "dict value is string")
                    count = count + 1
                end
                Assertions.Equals(count >= 2 and count <= 4, true, "unique key count in [2, 4]")
            end

            -- Choice 0 yields empty dict when minLen = 0
            local emptyDict = Gen.dict(Gen.int(1, 5), Gen.bool(), { minLen = 0, maxLen = 3 })
                :draw(Source.FromChoices({ 0 }))
            Assertions.Equals(next(emptyDict), nil, "choice 0 yields empty dict")

            -- Impossible unique key count (bool has only 2 values, minLen=3) terminates via discard cap
            local run = RunnerHarness.Run(function(d)
                d.describe("impossible dict", function()
                    d.property("impossible dict terminates", { runs = 3, seed = 7 }, function(ctx)
                        ctx.draw(Gen.dict(Gen.bool(), Gen.int(1, 5), { minLen = 3, maxLen = 3 }), "d")
                    end)
                end)
            end)
            Assertions.Equals(run.summary.failed, 1, "impossible dict fails via discard cap")
            Assertions.Contains(
                run.suites[1].tests[1].error.message,
                "exceeded maximum discards",
                "discard cap reported"
            )
        end)

        DribbleSpec.test("nil handling for optional, record, tuple, array, and dict", function()
            local Source = Ext.Require("Shared/DribbleSpec/Property/Source.lua")
            local Gen = DribbleSpec.gen

            -- optional yields nil on choice 0 and inner value on choice 1
            local optGen = Gen.optional(Gen.constant(42))
            Assertions.Equals(optGen:draw(Source.FromChoices({ 0 })), nil, "optional choice 0 is nil")
            Assertions.Equals(optGen:draw(Source.FromChoices({ 1 })), 42, "optional choice 1 is value")

            -- record omits nil fields
            local rec = Gen.record({
                a = Gen.constant(1),
                b = Gen.constant(nil),
                c = Gen.constant("ok"),
            }):draw(Source.FromChoices({}))
            Assertions.Equals(rec.a, 1, "record keeps non-nil a")
            Assertions.Equals(rec.b, nil, "record omits nil b")
            Assertions.Equals(rec.c, "ok", "record keeps non-nil c")

            -- tuple preserves positions via n even with nil
            local tup = Gen.tuple(Gen.constant("x"), Gen.constant(nil), Gen.constant("z")):draw(Source.FromChoices({}))
            Assertions.Equals(tup.n, 3, "tuple arity n=3")
            Assertions.Equals(tup[1], "x", "tuple[1]")
            Assertions.Equals(tup[2], nil, "tuple[2] is nil")
            Assertions.Equals(tup[3], "z", "tuple[3]")

            -- nil array items discard and terminate via discard cap
            local arrRun = RunnerHarness.Run(function(d)
                d.describe("nil array", function()
                    d.property("nil array item terminates", { runs = 2, seed = 5 }, function(ctx)
                        ctx.draw(Gen.array(Gen.constant(nil), { minLen = 1, maxLen = 1 }), "a")
                    end)
                end)
            end)
            Assertions.Equals(arrRun.summary.failed, 1, "nil array item fails via discard cap")
            Assertions.Contains(
                arrRun.suites[1].tests[1].error.message,
                "exceeded maximum discards",
                "array discard cap"
            )

            -- nil dict value discards and terminates via discard cap
            local dictRun = RunnerHarness.Run(function(d)
                d.describe("nil dict", function()
                    d.property("nil dict value terminates", { runs = 2, seed = 5 }, function(ctx)
                        ctx.draw(Gen.dict(Gen.int(1, 5), Gen.constant(nil), { minLen = 1, maxLen = 1 }), "d")
                    end)
                end)
            end)
            Assertions.Equals(dictRun.summary.failed, 1, "nil dict value fails via discard cap")
            Assertions.Contains(
                dictRun.suites[1].tests[1].error.message,
                "exceeded maximum discards",
                "dict discard cap"
            )
        end)

        DribbleSpec.test("filter exhaustion discards through property cap", function()
            local Gen = DribbleSpec.gen

            local run = RunnerHarness.Run(function(d)
                d.describe("filter exhaustion", function()
                    d.property("impossible filter terminates", { runs = 2, seed = 9 }, function(ctx)
                        local impossible = Gen.int(1, 5):filter(function()
                            return false
                        end)
                        ctx.draw(impossible, "x")
                    end)
                end)
            end)
            Assertions.Equals(run.summary.failed, 1, "filter exhaustion fails via discard cap")
            Assertions.Contains(run.suites[1].tests[1].error.message, "exceeded maximum discards", "filter discard cap")
        end)

        DribbleSpec.test("synthetic setting with flatMap, map, and filter using both combinator forms", function()
            local Gen = DribbleSpec.gen

            -- Form 1: method syntax (gen:flatMap, gen:map, gen:filter)
            local methodSettingGen = Gen.int(-50, 50)
                :filter(function(v)
                    return v % 2 == 0
                end)
                :flatMap(function(minVal)
                    return Gen.int(minVal, minVal + 100):flatMap(function(maxVal)
                        return Gen.int(minVal, maxVal):map(function(defaultVal)
                            return { min = minVal, max = maxVal, default = defaultVal }
                        end)
                    end)
                end)

            -- Form 2: module function syntax (D.gen.flatMap, D.gen.map, D.gen.filter)
            local funcSettingGen = Gen.flatMap(
                Gen.filter(Gen.int(-50, 50), function(v)
                    return v % 2 == 0
                end),
                function(minVal)
                    return Gen.flatMap(Gen.int(minVal, minVal + 100), function(maxVal)
                        return Gen.map(Gen.int(minVal, maxVal), function(defaultVal)
                            return { min = minVal, max = maxVal, default = defaultVal }
                        end)
                    end)
                end
            )

            local function collectSequence(gen)
                local seq = {}
                local run = RunnerHarness.Run(function(d)
                    d.describe("setting ordering", function()
                        d.property("setting ordering", { runs = 25, seed = 1337 }, function(ctx)
                            local s = ctx.draw(gen, "setting")
                            ctx.expect(s.min % 2).toBe(0)
                            ctx.expect(s.min <= s.default).toBe(true)
                            ctx.expect(s.default <= s.max).toBe(true)
                            table.insert(seq, string.format("%d:%d:%d", s.min, s.default, s.max))
                        end)
                    end)
                end)
                Assertions.Equals(run.summary.passed, 1, "setting property passes")
                return seq
            end

            local seq1 = collectSequence(methodSettingGen)
            local seq2 = collectSequence(funcSettingGen)
            Assertions.Equals(#seq1, 25, "25 samples collected")
            Assertions.Equals(table.concat(seq1, ","), table.concat(seq2, ","), "identical sequence under same seed")
        end)

        DribbleSpec.test("equivalent records in different insertion orders replay identically", function()
            local Random = Ext.Require("Shared/DribbleSpec/Property/Random.lua")
            local Source = Ext.Require("Shared/DribbleSpec/Property/Source.lua")
            local Gen = DribbleSpec.gen

            local fieldsA = {}
            fieldsA.zeta = Gen.int(1, 100)
            fieldsA.alpha = Gen.string({ minLen = 1, maxLen = 5, alphabet = "abc" })
            fieldsA.middle = Gen.bool()

            local fieldsB = {}
            fieldsB.alpha = Gen.string({ minLen = 1, maxLen = 5, alphabet = "abc" })
            fieldsB.middle = Gen.bool()
            fieldsB.zeta = Gen.int(1, 100)

            local genA = Gen.record(fieldsA)
            local genB = Gen.record(fieldsB)

            local srcA = Source.FromRng(Random.Create(404))
            local srcB = Source.FromRng(Random.Create(404))
            local valA = genA:draw(srcA)
            local valB = genB:draw(srcB)

            Assertions.Equals(valA.alpha, valB.alpha, "alpha matches")
            Assertions.Equals(valA.middle, valB.middle, "middle matches")
            Assertions.Equals(valA.zeta, valB.zeta, "zeta matches")

            -- Fresh output tables on replay
            local replayA = genA:draw(Source.FromChoices(srcA:Choices()))
            Assertions.Equals(replayA ~= valA, true, "replay returns fresh table")
            Assertions.Equals(replayA.alpha, valA.alpha, "replay alpha matches")
            Assertions.Equals(replayA.middle, valA.middle, "replay middle matches")
            Assertions.Equals(replayA.zeta, valA.zeta, "replay zeta matches")
        end)

        DribbleSpec.test("callback errors retain original location and close spans", function()
            local Random = Ext.Require("Shared/DribbleSpec/Property/Random.lua")
            local Source = Ext.Require("Shared/DribbleSpec/Property/Source.lua")
            local Gen = DribbleSpec.gen

            local function failingMapper()
                error("custom-mapper-boom")
            end

            local badGen = Gen.int(1, 10):map(failingMapper)
            local src = Source.FromRng(Random.Create(55))
            -- Captures expected callback error to verify location preservation and span closure.
            local ok, err = pcall(function()
                badGen:draw(src)
            end)
            Assertions.Equals(ok, false, "callback error propagates")
            Assertions.Contains(tostring(err), "custom-mapper-boom", "error message preserved")
            Assertions.Contains(
                tostring(err),
                "P9_5_ContainerAndCombinatorGenerators.test.lua",
                "original file preserved"
            )

            local spans = src:Spans()
            Assertions.Equals(#spans > 0, true, "spans recorded before error")
            for i = 1, #spans do
                Assertions.Equals(spans[i].closed, true, "span " .. tostring(i) .. " closed on error")
            end
        end)
    end
)
