-- Provider: our HoTs on `unit` -> green heal segments (seg.heal = true), drawn growing RIGHT
-- from the HP edge like Blizzard's heal prediction. All remaining ticks, shrinking per tick.
-- Per tick = max(learned healing per cast, tooltip) ("myheal:<id>", meter HealingDone / our casts) x HoT share
-- / ticks, falling back to the tooltip's HoT amount.
local _, ns = ...

ns.Estimator:Register({
    name = "ownhots",
    Collect = function(_, unit, ctx, out)
        if not ns.Show("player", "hots") then return end
        for _, h in ipairs(ns.OwnHots:On(unit)) do
            if h.shield then
                -- not drawn; only counts toward the net HP number
                local seg = ns.Estimator:Segment(out, h.shield, 0, "shield", h.name, 1, 1, 1, 0)
                if seg then seg.hidden = true end
            else
            local interval = h.interval
            local totalTicks = math.max(1, math.floor(h.over / interval))
            local tooltipHot = ns.Priors:OwnHot(h.spellID) or 0
            local share = ns.Priors:HotShare(h.spellID)
            -- The meter counts EFFECTIVE healing only (no overhealing field), so learned values run low
            -- whenever a HoT ticked on a full-health target. Overhealing can only lower them, and Forever
            -- tooltips already include our spell power: the tooltip is the floor.
            local tooltipCast = tooltipHot / share
            local perCast, conf = ns.Samples:Expected("myheal:" .. h.spellID, tooltipCast)
            perCast = math.max(perCast, tooltipCast)
            local perTick = perCast * share / totalTicks
            -- best: learned per tick from ticks that didn't overheal (Track/Ticks.lua)
            local tick, tn = ns.Ticks:PerTick(h.spellID)
            if tick then perTick, conf = tick, math.max(conf, tn / (tn + ns.db.priorWeight)) end
            local ticks = ns.Util.RemainingTicks(h.applied, interval, totalTicks, ctx.now)
            local c = ns.db.colors.hot
            local seg = ns.Estimator:Segment(out, perTick * ticks, conf, "hot", h.name, c.r, c.g, c.b, c.a, nil, perTick / interval)
            if seg then seg.heal = true end
            end
        end
    end,
})
