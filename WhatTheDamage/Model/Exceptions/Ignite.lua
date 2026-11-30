-- Ignite (fire mage talent, node 105794, spell 11119 for every rank): a fire spell crit adds a DoT for
-- rank x 8% of the spell's damage over 4 s (Wowhead Forever data, reference/forever/classes/Mage.md).
-- Rank from the talent node; when that can't be read, assume 5/5. Crits can't be seen before they happen, so while a fire spell is cast
-- or in flight at the target this shows the EXPECTED Ignite: hit x crit chance x 1.5 x rank x 8%.
local _, ns = ...

local PER_RANK, CRIT_MULT = 0.08, 1.5

ns.Exceptions:Define({
    id = "ignite", name = "Ignite", class = "MAGE",
    node = 105794, maxRank = 5, tree = "Fire", level = 15,
    spells = { 11119, "Ignite" },
    Collect = function(_, unit, _, out, rank)
        if unit ~= "target" then return end
        local crit = ns.Exceptions:Stat("critFire", function() return GetSpellCritChance and GetSpellCritChance(3) end)
        if not crit or crit <= 0 then return end
        for _, rec in ns.Casts:Pending() do
            if rec.unit == "player" and rec.spellID and rec.targetsTarget ~= false
                and ns.Priors:SchoolOf(rec.spellID) == "Fire" then
                local hit = ns.Samples:Expected("my:" .. rec.spellID, ns.Priors:ForOwnSpell(rec.spellID) or 0)
                hit = hit * ns.Priors:DirectShare(rec.spellID) * ns.Mitigation:OwnHitFactor(rec.spellID, "target")
                local amount = hit * (crit / 100) * CRIT_MULT * PER_RANK * rank
                local c = ns.db.colors.myDot
                ns.Estimator:Segment(out, amount, 0.3, "dot", "Ignite (expected)", c.r, c.g * 0.6, c.b, c.a * 0.7, nil, amount / 4)
            end
        end
    end,
})
