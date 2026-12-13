--- Deterministic SplitMix64 PRNG and FNV-1a 31-bit seed derivation.
--- Seed derivation mix: 32-bit FNV-1a over `tostring(base) .. "\0" .. tostring(fullName)`,
--- masked to a nonnegative 31-bit integer (`hash & 0x7fffffff`).

local Random = {}

local MAX_SEED = 0x7fffffff
local FNV_OFFSET_BASIS = 0x811c9dc5
local FNV_PRIME = 0x01000193

---@param value any
---@param label string
---@return integer
function Random.ValidateSeed(value, label)
    if type(value) ~= "number" or value ~= math.floor(value) or value < 0 or value > MAX_SEED then
        error(string.format("%s must be a nonnegative 31-bit integer (0..%d)", label or "seed", MAX_SEED), 2)
    end
    return math.tointeger(value)
end

--- Computes 32-bit FNV-1a hash of a string.
---@param text string
---@return integer
function Random.Fnv1a32(text)
    local hash = FNV_OFFSET_BASIS
    for i = 1, #text do
        hash = (hash ~ string.byte(text, i)) * FNV_PRIME
        hash = hash & 0xffffffff
    end
    return hash
end

--- Derives a nonnegative 31-bit effective seed from a run base seed and full test name.
---@param baseSeed integer
---@param fullName string
---@return integer
function Random.DeriveSeed(baseSeed, fullName)
    local validBase = Random.ValidateSeed(baseSeed, "base seed")
    local key = tostring(validBase) .. "\0" .. tostring(fullName or "")
    return Random.Fnv1a32(key) & MAX_SEED
end

---@class DribbleSpecRng
---@field private _state integer
local Rng = {}
Rng.__index = Rng

--- Creates a SplitMix64 PRNG initialized with a nonnegative 31-bit seed.
---@param seed integer
---@return DribbleSpecRng
function Random.Create(seed)
    local validSeed = Random.ValidateSeed(seed, "seed")
    return setmetatable({
        _state = validSeed,
    }, Rng)
end

--- Advances SplitMix64 and returns a 64-bit integer.
---@return integer
function Rng:NextU64()
    local s = self._state + 0x9e3779b97f4a7c15
    self._state = s
    local z = s
    z = (z ~ (z >> 30)) * 0xbf58476d1ce4e5b9
    z = (z ~ (z >> 27)) * 0x94d049bb133111eb
    return z ~ (z >> 31)
end

--- Returns an integer uniformly in [0, maxInclusive].
---@param maxInclusive integer
---@return integer
function Rng:NextInt(maxInclusive)
    if
        type(maxInclusive) ~= "number"
        or maxInclusive ~= maxInclusive
        or maxInclusive == math.huge
        or maxInclusive == -math.huge
        or maxInclusive < 0
        or math.tointeger(maxInclusive) == nil
    then
        error("Rng:NextInt(maxInclusive) requires a nonnegative integer", 2)
    end
    local maxInt = math.tointeger(maxInclusive)
    if maxInt == 0 then return 0 end

    -- Mask to the smallest 2^k - 1 >= maxInt and reject out-of-range draws for uniformity.
    local mask = maxInt
    mask = mask | (mask >> 1)
    mask = mask | (mask >> 2)
    mask = mask | (mask >> 4)
    mask = mask | (mask >> 8)
    mask = mask | (mask >> 16)
    mask = mask | (mask >> 32)

    while true do
        local candidate = self:NextU64() & mask
        if candidate >= 0 and candidate <= maxInt then return candidate end
    end
end

--- Returns a finite float in [0, 1).
---@return number
function Rng:NextFloat()
    local bits = (self:NextU64() >> 11) & 0x1fffffffffffff
    return bits * (1.0 / 9007199254740992.0)
end

return Random
