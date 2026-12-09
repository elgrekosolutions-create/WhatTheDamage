-- Provider: our own DoTs on the target (from Track/OwnDots.lua, cast-based).
-- Per tick = learned damage per cast ("my:<id>", from the meter) x DoT share / ticks,
-- falling back to the tooltip's DoT amount / ticks.
local _, ns = ...

ns.Estimator:Register({
    name = "owndots",
    Collect = function(_, unit, ctx, out)
        local plate = unit:find("^nameplate%d") ~= nil
        if unit ~= "target" and not plate then return end
        if not ns.Show("player", "dots") then return end
        -- the target's nameplate already shows them through the target overlay
        -- (plate frames, not UnitIsUnit: that one is secret in instance combat)
        if plate and ns.Units:PlateIsTarget(unit) ~= false then return end
        for _, d in ipairs(ns.OwnDots:On(unit)) do
            local interval = d.interval
            local totalTicks = math.max(1, math.floor(d.over / interval))
            local tooltipTotal = ns.Priors:ForOwnSpell(d.spellID) or 0
            local perCast, conf = ns.Samples:Expected("my:" .. d.spellID, tooltipTotal)
            local dotShare = 1 - ns.Priors:DirectShare(d.spellID)
            -- class-computed total (finisher DoT at its combo points, learned % applied): all of it is DoT
            if d.total then perCast, dotShare = d.total, 1 end
            local perTick = perCast * dotShare / totalTicks
            -- best: learned per tick (out-of-combat ticks, killing tick excluded; Track/Ticks.lua)
            local tick, tn
            if not d.total then tick, tn = ns.Ticks:PerTick(d.spellID) end
            if tick then perTick, conf = tick, math.max(conf, tn / (tn + ns.db.priorWeight)) end
            -- all whole ticks still to come (ticks at applied + k*interval): shrinks one tick at a time
            local ticks = ns.Util.RemainingTicks(d.applied, interval, totalTicks, ctx.now)
            -- perTick = the average tick; ramping DoTs (Agony) weigh the ticks left (Priors tick shape)
            local amount = perTick * totalTicks * ns.Priors:RemainingShare(d.spellID, ticks, totalTicks)
            -- class effects on the ticks still to come (Warlock: Wrack makes Shadow DoTs hit 10% harder)
            local bonus = ns.Classes:DotBonus(d, ticks) * ns.Classes:SpellMult(d.spellID, unit)
            amount = amount * bonus
            local rate = perTick / interval * bonus
            if ticks > 0 then rate = rate * ns.Priors:TickWeight(d.spellID, totalTicks - ticks + 1, totalTicks) end
            local r, g, b, a, icon = ns.Colors:ForDot(d)
            local seg = ns.Estimator:Segment(out, amount, conf, "dot:mine", d.name, r, g, b, a, icon, rate)
            if seg then seg.t = d.applied end -- bar order: oldest leftmost (UI/Overlay)
        end
    end,
})
