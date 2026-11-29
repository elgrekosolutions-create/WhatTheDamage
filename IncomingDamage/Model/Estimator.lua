-- Estimator: predicted damage onto a unit, as drawable segments. What each segment means:
--   DoTs  -> ALL remaining ticks (shrinks one tick at a time)
--   autos -> the NEXT auto-attack of each attacking mob
--   casts -> the full expected direct damage, for the whole cast
-- seg.rate = sustained damage per second (DoT tick/interval, auto/swing); casts have none.
-- Providers (Model/Providers/*.lua) each add segments; Estimator just runs them in order.
-- segment = { amount, r, g, b, a, kind, label, confidence }
local _, ns = ...

local Estimator = {}
ns.Estimator = Estimator

local providers = {}

--- provider = { name, Collect = function(self, unit, ctx, out) end }
function Estimator:Register(provider)
    providers[#providers + 1] = provider
end

--- Shared helper for providers: sample-blended amount for a key.
function Estimator:Amount(key, prior)
    local amount, conf = ns.Samples:Expected(key, prior)
    return amount * ns.Samples:HitChance(key), conf
end

function Estimator:Predict(unit)
    local segs = {}
    if not UnitExists(unit) or ns.Secret.Bool(UnitIsDeadOrGhost(unit)) then return segs end
    local ctx = {
        now = GetTime(),
        factor = ns.Mitigation:Factor(unit),
    }
    for _, p in ipairs(providers) do
        -- one broken provider must not freeze the bar or hide the others
        local before = #segs
        local ok, err = pcall(p.Collect, p, unit, ctx, segs)
        if not ok then
            for i = #segs, before + 1, -1 do segs[i] = nil end
            ns.Log:ErrorOnce("estimator", p.name .. ": " .. tostring(err))
        end
    end
    return segs
end

function Estimator:Total(segs)
    local t = 0
    for _, s in ipairs(segs) do t = t + s.amount end
    return t
end

function Estimator:Segment(out, amount, conf, kind, label, r, g, b, a, icon, rate)
    -- damage is whole numbers; fractions only come from averaging and mean nothing to the player
    amount = amount and math.floor(amount + 0.5)
    if amount and amount > 0 then
        out[#out + 1] = { amount = amount, confidence = conf, kind = kind, label = label,
            r = r, g = g, b = b, a = a, icon = icon, rate = rate or 0 }
    end
end

--- Sustained damage per second across segments (DoTs + autos; casts are one-off).
function Estimator:Rate(segs)
    local t = 0
    for _, s in ipairs(segs) do t = t + (s.rate or 0) end
    return t
end
