-- Mage (Classes/Classes.lua hooks).
--   Winter's Chill (Frost talent): "Gives your Frostbolt and Fingers of Frost empowered Ice Lance
--     spells a 100% chance to apply Winter's Chill, increasing the target's damage taken from your next Cone of Cold
--     by 20% and it gains an additional 7% of your spell damage, stacking up to 5 times." Read as per stack
--     (UNCONFIRMED): stacks counted per target from our Frostbolts / Ice Lances landing, used up by Cone of Cold,
--     which is predicted x (1 + 20% x stacks) + 7% x stacks x Frost spell power. Stack lifetime 15 s (Classic,
--     UNCONFIRMED).
--   Ignite: below (an Exceptions entry). Arcane Blast stacks and "% of max mana" bonuses: the tooltip moves with
--   them (Priors re-reads it every second). Arcane Missiles procs: the channel logic (Track/Casts).
local _, ns = ...

local M = {}
ns.Mage = M

-- What we assume about any player of this class (enemies, allies, us) when nothing better is known.
-- Base stats are Classic, race-averaged, UNCONFIRMED on Forever.
M.PROFILE = {
    armor = "cloth",           -- armor type (enemy player armor by group)
    spellPower = 1,         -- share of a pure caster's gear spell power their gear carries (0 = none)
    attackPower = 0.15,        -- share of a melee class's attack power
    busy = 0.73,               -- share of a fight spent casting (tools/sim/backtest.lua, 12-04)
    base60 = { str = 35, agi = 40, sta = 45, int = 125, spi = 120 },
    -- deep talents only one tree gets (spec detection): { spec, role, spell names... }
    signature = {
        { "Fire", "caster", "Combustion", "Blast Wave", "Dragon's Breath" },
        { "Frost", "caster", "Ice Barrier", "Cold Snap", "Summon Water Elemental" },
        { "Arcane", "caster", "Arcane Power", "Presence of Mind" },
    },
}

local WC_PER_STACK, WC_SP_PER_STACK, WC_MAX, WC_SECS = 0.20, 0.07, 5, 15
local APPLIERS = { Frostbolt = true, ["Ice Lance"] = true }
local chill = {} -- [unit key] = { stacks, untilT }

-- talents this module reads (Classes:Talent; checked against the talent trees below by the tests)
M.TALENTS = { "Winter's Chill" }

local function hasWintersChill() return ns.Classes:Talent("Winter's Chill") > 0 end

--- Winter's Chill stacks of ours on `unit`.
function M:Stacks(unit)
    local k = ns.Classes.UnitKey(unit)
    local c = k and chill[k]
    if not c or c.untilT < GetTime() then return 0 end
    return c.stacks
end

function M:OnCastLanded(rec)
    local name = ns.Util.SpellName(rec.spellID)
    local unit = rec.destTok or "target"
    local k = ns.Classes.UnitKey(unit)
    if not k then return end
    if name == "Cone of Cold" then chill[k] = nil
    elseif APPLIERS[name or ""] and hasWintersChill() then
        local c = chill[k]
        local stacks = (c and c.untilT >= GetTime()) and c.stacks or 0
        chill[k] = { stacks = math.min(WC_MAX, stacks + 1), untilT = GetTime() + WC_SECS }
    end
end

--- Cone of Cold on a chilled target: tooltip x learned ratio x the stacks' bonus. amount, conf | nil
function M:CastEstimate(rec, unit)
    if ns.Util.SpellName(rec.spellID) ~= "Cone of Cold" or unit == "player" then return nil end
    local stacks = self:Stacks(unit)
    if stacks <= 0 then return nil end
    local tip = ns.Priors:ForOwnSpell(rec.spellID)
    if not tip then return nil end
    local ratio = ns.Samples:Expected(ns.Priors:RatioKey(rec.spellID), 100) / 100
    local amount = tip * ratio * (1 + WC_PER_STACK * stacks) + WC_SP_PER_STACK * stacks * ns.Classes.SpellPower("Frost")
    return amount * ns.Mitigation:OwnHitFactor(rec.spellID, unit), 0.4
end

ns:On("PLAYER_REGEN_ENABLED", function() wipe(chill) end)

function M:Reset() wipe(chill) end

------------------------------------------------------------------ Ignite (talent effect: Model/Exceptions.lua runs it)
-- Ignite (fire mage talent, node 105794, spell 11119 for every rank): a fire spell crit adds a DoT for
-- rank x 8% of the spell's damage over 4 s (Wowhead Forever data, reference/forever/classes/Mage.md).
-- Rank from the talent node; when that can't be read, assume 5/5. Crits can't be seen before they happen, so while a fire spell is cast
-- or in flight at the target this shows the EXPECTED Ignite: hit x crit chance x 1.5 x rank x 8%.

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

-- BEGIN GENERATED talent trees (tools/spec/talenttrees.lua from reference/forever, don't hand-edit)
-- luacheck: push ignore 631
-- Talent trees in the game's order: { name, role, nodes = { nodeID... }, talents = { [name] = { node, max,
--   level } } }. Classes:Talent(name) reads our rank from these.
ns.Classes:SetData("MAGE", "talentTrees", {
    { name = "Arcane", role = "damage", nodes = { 105815, 105813, 105802, 105812, 105811, 105810, 105809, 105808, 105807, 105806, 105805, 105804, 105803, 113627, 105801, 105800, 105799, 105798 }, talents = {
        ["Wand Specialization"] = { node = 105815, max = 2, level = 10 },
        ["Improved Channeling"] = { node = 105813, max = 5, level = 10 },
        ["Arcane Resilience"] = { node = 105802, max = 3, level = 10 },
        ["Arcane Subtlety"] = { node = 105812, max = 2, level = 15 },
        ["Magic Absorption"] = { node = 105811, max = 2, level = 15 },
        ["Arcane Concentration"] = { node = 105810, max = 5, level = 15 },
        ["Missile Barrage"] = { node = 105809, max = 2, level = 15 },
        ["Arcane Geometry"] = { node = 105808, max = 2, level = 20 },
        ["Arcane Impact"] = { node = 105807, max = 3, level = 20 },
        ["Arcane Blast"] = { node = 105806, max = 1, level = 20 },
        ["Arcane Shielding"] = { node = 105805, max = 2, level = 25 },
        ["Improved Counterspell"] = { node = 105804, max = 2, level = 25 },
        ["Arcane Meditation"] = { node = 105803, max = 3, level = 25 },
        ["Arcane Wrath"] = { node = 113627, max = 1, level = 25 },
        ["Presence of Mind"] = { node = 105801, max = 1, level = 30 },
        ["Arcane Mind"] = { node = 105800, max = 5, level = 30 },
        ["Arcane Instability"] = { node = 105799, max = 3, level = 35 },
        ["Arcane Power"] = { node = 105798, max = 1, level = 40 },
    } },
    { name = "Fire", role = "damage", nodes = { 105796, 105795, 105794, 105793, 105792, 105789, 105791, 105790, 105797, 105788, 105787, 105786, 105785, 105784, 105783, 105782, 105781 }, talents = {
        ["Incineration"] = { node = 105796, max = 5, level = 10 },
        ["Accelerant"] = { node = 105795, max = 5, level = 10 },
        ["Ignite"] = { node = 105794, max = 5, level = 15 },
        ["Flame Throwing"] = { node = 105793, max = 2, level = 15 },
        ["Impact"] = { node = 105792, max = 3, level = 15 },
        ["Burning Soul"] = { node = 105789, max = 3, level = 20 },
        ["Improved Flamestrike"] = { node = 105791, max = 3, level = 20 },
        ["Pyroblast"] = { node = 105790, max = 1, level = 20 },
        ["Improved Fire Blast"] = { node = 105797, max = 2, level = 20 },
        ["Improved Scorch"] = { node = 105788, max = 3, level = 25 },
        ["Improved Fire Ward"] = { node = 105787, max = 2, level = 25 },
        ["Heating Up"] = { node = 105786, max = 1, level = 25 },
        ["Master of Elements"] = { node = 105785, max = 3, level = 25 },
        ["Critical Mass"] = { node = 105784, max = 3, level = 30 },
        ["Blast Wave"] = { node = 105783, max = 1, level = 30 },
        ["Fire Power"] = { node = 105782, max = 3, level = 35 },
        ["Combustion"] = { node = 105781, max = 1, level = 40 },
    } },
    { name = "Frost", role = "damage", nodes = { 105780, 105779, 105778, 105777, 105774, 105775, 105776, 105772, 105771, 105767, 105770, 105769, 105768, 105765, 105766, 105764, 105763, 105762 }, talents = {
        ["Frost Warding"] = { node = 105780, max = 2, level = 10 },
        ["Improved Frostbolt"] = { node = 105779, max = 5, level = 10 },
        ["Precision"] = { node = 105778, max = 3, level = 10 },
        ["Ice Shards"] = { node = 105777, max = 5, level = 15 },
        ["Frostbite"] = { node = 105774, max = 3, level = 15 },
        ["Improved Frost Nova"] = { node = 105775, max = 2, level = 15 },
        ["Permafrost"] = { node = 105776, max = 3, level = 15 },
        ["Frost Channeling"] = { node = 105772, max = 3, level = 20 },
        ["Improved Blizzard"] = { node = 105771, max = 3, level = 20 },
        ["Ice Lance"] = { node = 105767, max = 1, level = 20 },
        ["Arctic Reach"] = { node = 105770, max = 2, level = 25 },
        ["Ice Block"] = { node = 105769, max = 1, level = 25 },
        ["Shatter"] = { node = 105768, max = 3, level = 25 },
        ["Improved Cone of Cold"] = { node = 105765, max = 3, level = 30 },
        ["Cold Snap"] = { node = 105766, max = 1, level = 30 },
        ["Fingers of Frost"] = { node = 105764, max = 2, level = 30 },
        ["Winter's Chill"] = { node = 105763, max = 5, level = 35 },
        ["Ice Barrier"] = { node = 105762, max = 1, level = 40 },
    } },
})
-- luacheck: pop
-- END GENERATED talent trees

-- BEGIN GENERATED talent effects (tools/spec/talentmods.lua from reference/forever, don't hand-edit)
-- luacheck: push ignore 631
-- Talent effects (what PlayerModel applies for this class): { talent, node, tree (talent tree order), level, max,
--   mods = { { k = dmg|crit|heal|periodic|critbonus, pct (at max rank), spells = {names} | schools | all | instant }
--   | { k = dur, sec, spells } | { k = stat, stat, pct } | { k = power, power = sp|heal|ap, from = int|spi|level, pct,
--   cond = form|pet } } }
ns.Classes:SetData("MAGE", "talentMods", {
    { talent = "Arcane Impact", node = 105807, tree = 1, level = 20, max = 3, mods = { { k = "crit", pct = 6, schools = { "Arcane" } } } },
    { talent = "Arcane Mind", node = 105800, tree = 1, level = 30, max = 5, mods = { { k = "stat", stat = "int", pct = 10 }, { k = "critbonus", pct = 100, schools = { "Arcane" } } } },
    { talent = "Arcane Instability", node = 105799, tree = 1, level = 35, max = 3, mods = { { k = "dmg", pct = 3, all = true }, { k = "crit", pct = 3, all = true } } },
    { talent = "Incineration", node = 105796, tree = 2, level = 10, max = 5, mods = { { k = "crit", pct = 10, spells = { "Fire Blast", "Ice Lance", "Arcane Blast", "Scorch" } } } },
    { talent = "Improved Flamestrike", node = 105791, tree = 2, level = 20, max = 3, mods = { { k = "crit", pct = 15, spells = { "Flamestrike" } } } },
    { talent = "Critical Mass", node = 105784, tree = 2, level = 30, max = 3, mods = { { k = "crit", pct = 6, schools = { "Fire" } } } },
    { talent = "Ice Shards", node = 105777, tree = 3, level = 15, max = 5, mods = { { k = "critbonus", pct = 100, schools = { "Frost" } } } },
    { talent = "Improved Cone of Cold", node = 105765, tree = 3, level = 30, max = 3, mods = { { k = "dmg", pct = 35, spells = { "Cone of Cold" } } } },
})
-- luacheck: pop
-- END GENERATED talent effects

ns.Classes:Define("MAGE", M)
