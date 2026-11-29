-- Provider: our own DoTs on the target (from Track/OwnDots.lua, cast-based).
-- Per tick = learned damage per cast ("my:<id>", from the meter) x DoT share / ticks,
-- falling back to the tooltip's DoT amount / ticks.
local _, ns = ...

ns.Estimator:Register({
    name = "owndots",
    Collect = function(_, unit, ctx, out)
        if unit ~= "target" then return end
        for _, d in ipairs(ns.OwnDots:OnTarget()) do
            local interval = d.interval
            local totalTicks = math.max(1, math.floor(d.over / interval))
            local tooltipTotal = ns.Priors:ForOwnSpell(d.spellID) or 0
            local perCast, conf = ns.Samples:Expected("my:" .. d.spellID, tooltipTotal)
            local dotShare = 1 - ns.Priors:DirectShare(d.spellID)
            local perTick = perCast * dotShare / totalTicks
            -- all whole ticks still to come (ticks at applied + k*interval): shrinks one tick at a time
            local ticks = 0
            for k = 1, totalTicks do
                if d.applied + k * interval > ctx.now then ticks = ticks + 1 end
            end
            local r, g, b, a, icon = ns.Colors:ForDot(d)
            ns.Estimator:Segment(out, perTick * ticks, conf, "dot:mine", d.name, r, g, b, a, icon, perTick / interval)
        end
    end,
})
