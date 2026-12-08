-- Provider: ALL remaining DoT ticks on `unit` (any origin: mine/ally/enemy), from readable auras.
-- A timed harmful aura is only treated as a DoT when there is EVIDENCE it deals damage —
-- many debuffs (Infected Wound, Disarm, slows) don't, and a made-up prior then sits on the bar
-- for the whole duration. Evidence, best first:
--   1. aura.points[1] > 0               (readable tick value, e.g. Rend points=11)
--   2. learned tick samples for it      (dot:<spellID>)
--   3. our own spell's tooltip says "... damage over N sec"
--   4. C_DamageMeter saw this spellID deal damage to us (ns.store.damaging)
local _, ns = ...

local function tickValue(d)
    if d.points and d.points[1] and d.points[1] > 0 then return d.points[1], true end
    local key = ns.Samples:Key("dot", d.spellId)
    local e = ns.store.samples[key]
    if e and e.n > 0 then return ns.Priors:Estimate("dot", nil, nil, d.spellId), true end
    if d.origin == "mine" then
        local own = ns.Priors:ForOwnDotTick(d.spellId, d.duration)
        if own then return own, true end
    end
    if ns.store.damaging[d.spellId] then return ns.Priors:Estimate("dot", nil, nil, d.spellId), true end
    return nil, false
end

ns.Estimator:Register({
    name = "dots",
    Collect = function(_, unit, ctx, out)
        for _, d in ipairs(ns.Auras:Dots(unit)) do
            local prior, isDot = tickValue(d)
            -- our DoTs on the target come from Track/OwnDots (works in combat); don't double count
            local ownOnTarget = (unit == "target" or unit:find("^nameplate%d") ~= nil) and d.origin == "mine"
            local row = d.origin == "mine" and "player"
                or d.origin == "ally" and ns.Units:SourceRow(d.sourceUnit or "party1") or "enemies"
            if isDot and d.spellId and not ownOnTarget and ns.Show(row, "dots") then
                -- all remaining ticks (unknown expiry: assume one more tick)
                local interval = ns.Priors:TickInterval(d.spellId)
                local remaining = d.expirationTime and (d.expirationTime - ctx.now) or interval
                local ticks = math.floor(remaining / interval)
                if ticks > 0 then
                    local perTick, conf = ns.Samples:Expected(ns.Samples:Key("dot", d.spellId), prior)
                    local stacks = (d.applications and d.applications > 0) and d.applications or 1
                    local amount = perTick * ticks * stacks
                    -- ramping DoT (Agony): aura points = the CURRENT tick, x every tick left collapsed
                    -- (70 -> 35, 12-08): use the tooltip total x the share still to come
                    local parts = ns.Priors:IsRamping(d.spellId) and ns.Priors:DotParts(d.spellId)
                    if parts and parts.dot and parts.dot > 0 then
                        local n = math.max(1, math.floor(d.duration / interval + 0.5))
                        amount = parts.dot * ns.Priors:RemainingShare(d.spellId, ticks, n) * stacks
                    end
                    if unit == "player" then amount = amount * ctx.factor end
                    local r, g, b, a, icon = ns.Colors:ForDot(d)
                    local seg = ns.Estimator:Segment(out, amount, conf, "dot:" .. tostring(d.origin), d.name, r, g, b, a, icon,
                        amount / ticks / interval)
                    -- bar order: oldest leftmost (UI/Overlay); applied = expiry - duration when both are known
                    if seg and type(d.expirationTime) == "number" and type(d.duration) == "number" and d.duration > 0 then
                        seg.t = d.expirationTime - d.duration
                    end
                end
            end
        end
    end,
})
