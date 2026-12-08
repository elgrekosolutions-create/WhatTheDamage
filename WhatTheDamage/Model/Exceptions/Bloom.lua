-- Bloom (druid Restoration talent, spell 1328621, node 104918): "When your Rejuvenation or Regrowth spell
-- expires due to its duration, the target is instantly healed for an amount equal to 100% of your Spirit.
-- If either spell expires due to being dispelled, ... 50% of your Spirit instead." (Wowhead Forever data,
-- reference/forever/classes/Druid.md). Drawn as a green segment after the HoT's own; we can't foresee
-- dispels, so the full 100% is shown.
local _, ns = ...

local HOTS = { Rejuvenation = true, Regrowth = true } -- by name: every rank has its own spell ID

ns.Exceptions:Define({
    id = "bloom", name = "Bloom", class = "DRUID",
    node = 104918, maxRank = 1, tree = "Restoration", level = 20,
    spells = { 1328621, "Bloom" },
    Collect = function(_, unit, _, out)
        if not ns.Show("player", "hots") then return end
        local spirit = ns.Exceptions:Stat("spirit", function() return UnitStat("player", 5) end)
        if not spirit or spirit <= 0 then return end
        local c = ns.db.colors.hot
        for _, h in ipairs(ns.OwnHots:On(unit)) do
            local base = h.name and (h.name:gsub("%s*%(.*$", "")) -- "Rejuvenation (Rank 3)" -> "Rejuvenation"
            if not h.shield and base and HOTS[base] then
                local seg = ns.Estimator:Segment(out, spirit, 0.5, "hot", "Bloom (" .. base .. ")",
                    math.min(1, c.r + 0.3), math.min(1, c.g + 0.1), math.min(1, c.b + 0.3), c.a)
                if seg then seg.heal = true end
            end
        end
    end,
})
