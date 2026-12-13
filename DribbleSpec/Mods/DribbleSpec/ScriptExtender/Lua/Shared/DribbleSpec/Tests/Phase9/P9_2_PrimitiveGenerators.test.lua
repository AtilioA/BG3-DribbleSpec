local DribbleSpec = _G.DribbleSpec or Ext.Require("Shared/DribbleSpec/init.lua")
local Assertions = Ext.Require("Shared/DribbleSpec/Tests/Support/Assertions.lua")

DribbleSpec.describe(
    "DribbleSpec Phase9 P9.2 primitive generators",
    { tags = { "unit", "phase9", "property" } },
    function()
        DribbleSpec.test("Source records choices and replays them without consuming randomness", function()
            local Random = Ext.Require("Shared/DribbleSpec/Property/Random.lua")
            local Source = Ext.Require("Shared/DribbleSpec/Property/Source.lua")

            local rng = Random.Create(123)
            local live = Source.FromRng(rng)
            local span = live:BeginSpan("root")
            local a = live:Choice(10)
            local b = live:Choice(100)
            local c = live:Choice(0)
            live:EndSpan(span)

            Assertions.Equals(c, 0, "maxChoice 0 returns 0")
            local recorded = live:Choices()
            Assertions.Equals(#recorded, 3, "three choices recorded")
            Assertions.Equals(#live:Spans(), 1, "one span recorded")

            local replay = Source.FromChoices(recorded)
            Assertions.Equals(replay:Choice(10), a, "replayed choice 1")
            Assertions.Equals(replay:Choice(100), b, "replayed choice 2")
            Assertions.Equals(replay:Choice(0), c, "replayed choice 3")
        end)

        DribbleSpec.test(
            "int respects bounds, choice-zero simplest value, nonnegative monotonicity, and boundaries",
            function()
                local Random = Ext.Require("Shared/DribbleSpec/Property/Random.lua")
                local Source = Ext.Require("Shared/DribbleSpec/Property/Source.lua")
                local Gen = DribbleSpec.gen

                -- Choice 0 yields simplest legal value
                local zeroSrc1 = Source.FromChoices({ 0, 0 })
                Assertions.Equals(Gen.int(-10, 10):draw(zeroSrc1), 0, "0 is simplest in [-10, 10]")
                local zeroSrc2 = Source.FromChoices({ 0, 0 })
                Assertions.Equals(Gen.int(5, 20):draw(zeroSrc2), 5, "lo is simplest in [5, 20]")
                local zeroSrc3 = Source.FromChoices({ 0, 0 })
                Assertions.Equals(Gen.int(-20, -5):draw(zeroSrc3), -5, "hi is simplest in [-20, -5]")

                -- Monotone on nonnegative ranges for direct branch (mode=0)
                local prev = -1
                for k = 0, 10 do
                    local v = Gen.int(5, 15):draw(Source.FromChoices({ 0, k }))
                    Assertions.Equals(v > prev, true, "monotone at " .. tostring(k))
                    prev = v
                end

                -- Bounds and boundary coverage
                local rng = Random.Create(77)
                local seen = {}
                for _ = 1, 200 do
                    local v = Gen.int(-100, 100):draw(Source.FromRng(rng))
                    Assertions.Equals(v >= -100 and v <= 100 and math.type(v) == "integer", true, "int in bounds")
                    seen[v] = true
                end
                Assertions.Equals(
                    seen[-100] or seen[100] or seen[0] or seen[1] or seen[-1],
                    true,
                    "boundaries favored early"
                )

                -- Invalid bounds rejected
                local ok = pcall(Gen.int, 10, 5)
                Assertions.Equals(ok, false, "lo > hi rejected")
            end
        )

        DribbleSpec.test("float, bool, constant, elements, oneOf, and string validate and generate", function()
            local Random = Ext.Require("Shared/DribbleSpec/Property/Random.lua")
            local Source = Ext.Require("Shared/DribbleSpec/Property/Source.lua")
            local Gen = DribbleSpec.gen

            local rng = Random.Create(99)
            for _ = 1, 50 do
                local f = Gen.float(-5.5, 5.5):draw(Source.FromRng(rng))
                Assertions.Equals(
                    type(f) == "number" and f == f and f >= -5.5 and f <= 5.5,
                    true,
                    "finite float in bounds"
                )
            end
            Assertions.Equals(Gen.float(-5.5, 5.5):draw(Source.FromChoices({ 0, 0 })), 0.0, "float simplest 0.0")
            -- Expected validation errors for invalid float bounds.
            Assertions.Equals(pcall(Gen.float, 5, 1), false, "float lo > hi rejected")
            -- Expected validation error for NaN float bound.
            Assertions.Equals(pcall(Gen.float, 0 / 0, 1), false, "float NaN rejected")
            -- Expected validation error for infinite float bound.
            Assertions.Equals(pcall(Gen.float, 0, math.huge), false, "float inf rejected")

            Assertions.Equals(Gen.bool():draw(Source.FromChoices({ 0 })), false, "bool choice 0 is false")
            Assertions.Equals(Gen.bool():draw(Source.FromChoices({ 1 })), true, "bool choice 1 is true")

            Assertions.Equals(Gen.constant("hello"):draw(Source.FromRng(rng)), "hello", "constant value")

            local elemGen = Gen.elements({ "a", "b", "c" })
            Assertions.Equals(elemGen:draw(Source.FromChoices({ 0 })), "a", "elements choice 0")
            -- Expected validation error for empty elements array.
            Assertions.Equals(pcall(Gen.elements, {}), false, "empty elements rejected")

            local oneOfGen = Gen.oneOf({ Gen.constant(1), Gen.constant(2) })
            Assertions.Equals(oneOfGen:draw(Source.FromChoices({ 0 })), 1, "oneOf choice 0")
            -- Expected validation error for empty oneOf array.
            Assertions.Equals(pcall(Gen.oneOf, {}), false, "empty oneOf rejected")

            local strGen = Gen.string({ minLen = 0, maxLen = 8, alphabet = "ab" })
            Assertions.Equals(strGen:draw(Source.FromChoices({ 0, 0 })), "", "string choice 0 is empty")
            local sawEmpty = false
            for _ = 1, 60 do
                local s = strGen:draw(Source.FromRng(rng))
                Assertions.Equals(#s >= 0 and #s <= 8, true, "string length in bounds")
                Assertions.Equals(string.match(s, "^[ab]*$") ~= nil, true, "string uses alphabet")
                if s == "" then sawEmpty = true end
            end
            Assertions.Equals(sawEmpty, true, "empty string favored early")
            -- Expected validation error for minLen > maxLen.
            Assertions.Equals(pcall(Gen.string, { minLen = 5, maxLen = 2 }), false, "string minLen > maxLen rejected")
            -- Expected validation error for empty alphabet.
            Assertions.Equals(pcall(Gen.string, { alphabet = "" }), false, "string empty alphabet rejected")
        end)

        DribbleSpec.test("Gen.int handles wide 64-bit signed bounds without overflow", function()
            local Random = Ext.Require("Shared/DribbleSpec/Property/Random.lua")
            local Source = Ext.Require("Shared/DribbleSpec/Property/Source.lua")
            local Gen = Ext.Require("Shared/DribbleSpec/Property/Gen.lua")
            local rng = Random.Create(77)
            local wideGen = Gen.int(-5000000000000000000, 5000000000000000000)
            Assertions.Equals(wideGen:draw(Source.FromChoices({ 0, 0, 0 })), 0, "wide choice 0 yields 0")
            for _ = 1, 50 do
                local v = wideGen:draw(Source.FromRng(rng))
                Assertions.Equals(
                    math.type(v) == "integer" and v >= -5000000000000000000 and v <= 5000000000000000000,
                    true,
                    "wide int in bounds"
                )
            end

            local minToZeroGen = Gen.int(math.mininteger, 0)
            Assertions.Equals(minToZeroGen:draw(Source.FromChoices({ 0, 0 })), 0, "mininteger..0 choice 0 yields 0")
            for _ = 1, 50 do
                local v = minToZeroGen:draw(Source.FromRng(rng))
                Assertions.Equals(
                    math.type(v) == "integer" and v >= math.mininteger and v <= 0,
                    true,
                    "min..0 in bounds"
                )
            end
        end)

        DribbleSpec.test("primitive generators close spans on ReplayRejectSignal", function()
            local Source = Ext.Require("Shared/DribbleSpec/Property/Source.lua")
            local Gen = Ext.Require("Shared/DribbleSpec/Property/Gen.lua")
            local generators = {
                Gen.int(0, 10),
                Gen.float(0.0, 10.0),
                Gen.string({ minLen = 0, maxLen = 5, alphabet = "ab" }),
            }
            for _, gen in ipairs(generators) do
                local src = Source.FromChoices({ 999999 })
                -- Expected ReplayRejectSignal when replay choice exceeds bound.
                local ok, err = pcall(gen.draw, gen, src)
                Assertions.Equals(ok, false, gen.name .. " rejected out-of-bounds replay choice")
                Assertions.Equals(Source.IsReplayRejectSignal(err), true, gen.name .. " raised ReplayRejectSignal")
                local spans = src:Spans()
                Assertions.Equals(#spans, 1, gen.name .. " recorded one span")
                Assertions.Equals(spans[1].closed, true, gen.name .. " closed span on ReplayRejectSignal")
            end
        end)
    end
)
