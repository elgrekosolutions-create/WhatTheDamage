-- Provider: our HoTs on `unit` -> green heal segments (seg.heal = true), drawn growing RIGHT
-- from the HP edge like Blizzard's heal prediction. All remaining ticks, shrinking per tick.
-- Per tick = learned healing per cast ("myheal:<id>", meter HealingDone / our casts) x HoT share
-- / ticks, falling back to the tooltip's HoT amount.
local _, ns = ...

ns.Estimator:Register({
    name = "ownhots",
    Collect = function(_, unit, ctx, out)
        if not ns.db.showHots then return end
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
            local perCast, conf = ns.Samples:Expected("myheal:" .. h.spellID, tooltipHot / share)
            local perTick = perCast * share / totalTicks
            local ticks = ns.Util.RemainingTicks(h.applied, interval, totalTicks, ctx.now)
            local c = ns.db.colors.hot
            local seg = ns.Estimator:Segment(out, perTick * ticks, conf, "hot", h.name, c.r, c.g, c.b, c.a, nil, perTick / interval)
            if seg then seg.heal = true end
            end
        end
    end,
})
