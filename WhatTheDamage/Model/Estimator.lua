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
    -- options page open: example segments that follow the settings live (UI/Preview.lua)
    if ns.Preview and ns.Preview:Active(unit) then return ns.Preview:Segments(unit) end
    local segs = {}
    if not UnitExists(unit) or ns.Secret.Bool(UnitIsDeadOrGhost(unit)) then return segs end
    local ctx = {
        now = GetTime(),
        factor = ns.Mitigation:Factor(unit),
    }
    local onRow = ns.Units:SourceRow(unit) -- receiver row of the incoming grid (ns.ShowOn)
    for _, p in ipairs(providers) do
        -- one broken provider must not freeze the bar or hide the others
        local before = #segs
        local ok, err = pcall(p.Collect, p, unit, ctx, segs)
        if not ok then
            for i = #segs, before + 1, -1 do segs[i] = nil end
            ns.Log:ErrorOnce("estimator", p.name .. ": " .. tostring(err))
        end
    end
    -- incoming grid: drop what this receiver shouldn't show (in place, no new table per tick)
    local n = 0
    for i = 1, #segs do
        local s = segs[i]
        if ns.ShowOn(onRow, ns.Config.SegmentCol(s)) then n = n + 1; segs[n] = s end
    end
    for i = #segs, n + 1, -1 do segs[i] = nil end
    return segs
end

--- Total predicted damage (heal segments excluded) and total predicted healing.
function Estimator:Total(segs)
    local dmg, heal = 0, 0
    for _, s in ipairs(segs) do
        if not s.hidden and not s.spacer then -- shields: number only (see Net); spacers: layout only
            if s.heal then heal = heal + s.amount else dmg = dmg + s.amount end
        end
    end
    return dmg, heal
end

--- Net periodic HP change: + HoTs (incl. overheal) + shields - DoTs. Casts and autos excluded.
function Estimator:Net(segs)
    local net = 0
    for _, s in ipairs(segs) do
        if s.kind == "hot" or s.kind == "shield" then
            net = net + s.amount
        elseif s.kind:sub(1, 3) == "dot" then
            net = net - s.amount
        end
    end
    return net
end

function Estimator:Segment(out, amount, conf, kind, label, r, g, b, a, icon, rate)
    -- damage is whole numbers; fractions only come from averaging and mean nothing to the player
    amount = amount and math.floor(amount + 0.5)
    if amount and amount > 0 then
        local seg = { amount = amount, confidence = conf, kind = kind, label = label,
            r = r, g = g, b = b, a = a, icon = icon, rate = rate or 0 }
        out[#out + 1] = seg
        return seg
    end
end

--- Sustained damage per second across segments (DoTs + autos; casts are one-off). Heals excluded.
function Estimator:Rate(segs)
    local t = 0
    for _, s in ipairs(segs) do if not s.heal then t = t + (s.rate or 0) end end
    return t
end
