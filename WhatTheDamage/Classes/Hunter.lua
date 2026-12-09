-- Hunter (Classes/Classes.lua hooks).
--   Stings: "Only one Sting per Hunter can be active on any one target": a new Sting (Viper, Scorpid, another
--     rank of Serpent) replaces ours, so the old Serpent Sting's remaining ticks are no longer drawn.
--   Shots (bonus + ranged weapon hit), Auto Shot and the pet: generic (Priors, Track/Swing, Providers/Autos).
local _, ns = ...

local H = {}
ns.Hunter = H

-- What we assume about any player of this class (enemies, allies, us) when nothing better is known.
-- Base stats are Classic, race-averaged, UNCONFIRMED on Forever.
H.PROFILE = {
    armor = "mail",           -- armor type (enemy player armor by group)
    spellPower = 0,         -- share of a pure caster's gear spell power their gear carries (0 = none)
    attackPower = 1,        -- share of a melee class's attack power
    busy = 0.2,               -- share of a fight spent casting (tools/sim/backtest.lua, 12-04)
    base60 = { str = 55, agi = 125, sta = 90, int = 65, spi = 70 },
    -- deep talents only one tree gets (spec detection): { spec, role, spell names... }
    signature = {
        { "Beast Mastery", "ranged", "Bestial Wrath" }, { "Marksmanship", "ranged", "Trueshot Aura" },
        { "Survival", "ranged", "Wyvern Sting" },
    },
}

local function isSting(name) return name ~= nil and name:find("Sting$") ~= nil end

-- talents this module reads (Classes:Talent; checked against the talent trees below by the tests)
H.TALENTS = { "Bestial Wrath", "Lacerating Strikes" }

-- Bestial Wrath (Beast Mastery): "Send your pet into a rage causing 50% additional damage for 18 sec." Our cast ->
-- the pet's predicted hits x1.5 until it ends; the pet's learned hit (meter total / its swings) divides the boosted
-- share of the fight back out (PetFightMult).
local BW_MULT, BW_SECS = 1.5, 18
local wrathT = {}   -- this fight's Bestial Wrath cast times
local fightEnd

function H:PetBonus()
    local t = wrathT[#wrathT]
    return (t and GetTime() < t + BW_SECS) and BW_MULT or 1
end

function H:PetFightMult(secs)
    if #wrathT == 0 or not secs or secs <= 0 then return 1 end
    local stop = fightEnd or GetTime()
    local start, boosted = stop - secs, 0
    for _, t in ipairs(wrathT) do
        boosted = boosted + math.max(0, math.min(stop, t + BW_SECS) - math.max(start, t))
    end
    return 1 + (BW_MULT - 1) * math.min(1, boosted / secs)
end

ns:On("PLAYER_REGEN_DISABLED", function() if not ns.Util.combatResumed then wipe(wrathT); fightEnd = nil end end)
ns:On("PLAYER_REGEN_ENABLED", function() fightEnd = GetTime() end)

-- Lacerating Strikes (Survival): "Your Mongoose Bite also causes the target to Bleed for damage equal to 40% of the
-- damage done by Mongoose Bite over 21 sec" -> a DoT of 40% of the predicted bite, a tick every 3 s (UNCONFIRMED).
local LS_ID, LS_SHARE, LS_SECS, LS_TICK = 1310533, 0.4, 21, 3

function H:OnCastLanded(rec)
    local name = ns.Util.SpellName(rec.spellID)
    if name == "Bestial Wrath" then wrathT[#wrathT + 1] = GetTime(); return end
    if name == "Mongoose Bite" and rec.targetsTarget and ns.Classes:Talent("Lacerating Strikes") > 0 then
        local bite = ns.OwnSpellEstimate(rec.spellID, "target")
        if bite and bite > 0 then ns.OwnDots:AddEffect(LS_ID, "Lacerating Strikes", bite * LS_SHARE, LS_SECS, LS_TICK) end
        return
    end
    if not isSting(name) then return end
    ns.Classes:Consume(ns.OwnDots, rec.destTok or "target", function(dname, d)
        return isSting(dname) and d.spellID ~= rec.spellID
    end, "replaced by " .. tostring(rec.name))
end

-- BEGIN GENERATED talent trees (tools/spec/talenttrees.lua from reference/forever, don't hand-edit)
-- luacheck: push ignore 631
-- Talent trees in the game's order: { name, role, nodes = { nodeID... }, talents = { [name] = { node, max,
--   level } } }. Classes:Talent(name) reads our rank from these.
ns.Classes:SetData("HUNTER", "talentTrees", {
    { name = "Beast Mastery", role = "damage", nodes = { 104960, 104976, 104975, 104974, 104972, 104973, 104970, 104969, 104968, 104967, 104966, 104965, 104964, 104963, 104962, 104961 }, talents = {
        ["Deadly Aspects"] = { node = 104960, max = 5, level = 10 },
        ["Endurance Training"] = { node = 104976, max = 5, level = 10 },
        ["Focused Fire"] = { node = 104975, max = 2, level = 15 },
        ["Improved Aspect of the Monkey"] = { node = 104974, max = 3, level = 15 },
        ["Improved Revive Pet"] = { node = 104972, max = 2, level = 15 },
        ["Pathfinding"] = { node = 104973, max = 2, level = 20 },
        ["Bestial Swiftness"] = { node = 104970, max = 1, level = 20 },
        ["Unleashed Fury"] = { node = 104969, max = 5, level = 20 },
        ["Improved Mend Pet"] = { node = 104968, max = 2, level = 25 },
        ["Ferocity"] = { node = 104967, max = 5, level = 25 },
        ["Summon Hawk"] = { node = 104966, max = 1, level = 25 },
        ["Spirit Bond"] = { node = 104965, max = 2, level = 30 },
        ["Intimidation"] = { node = 104964, max = 1, level = 30 },
        ["Bestial Discipline"] = { node = 104963, max = 2, level = 30 },
        ["Frenzy"] = { node = 104962, max = 5, level = 35 },
        ["Bestial Wrath"] = { node = 104961, max = 1, level = 40 },
    } },
    { name = "Marksmanship", role = "damage", nodes = { 105013, 105012, 105011, 110870, 105009, 105008, 105005, 105006, 105007, 105004, 105002, 104999, 105001, 105000, 104998, 104997 }, talents = {
        ["Hawk Eye"] = { node = 105013, max = 3, level = 10 },
        ["Improved Concussive Shot"] = { node = 105012, max = 5, level = 10 },
        ["Lethal Attacks"] = { node = 105011, max = 5, level = 10 },
        ["Improved Stings"] = { node = 110870, max = 3, level = 15 },
        ["Efficiency"] = { node = 105009, max = 5, level = 15 },
        ["Careful Aim"] = { node = 105008, max = 5, level = 15 },
        ["Rapid Killing"] = { node = 105005, max = 2, level = 20 },
        ["Improved Arcane Shot"] = { node = 105006, max = 5, level = 20 },
        ["Lone Wolf"] = { node = 105007, max = 1, level = 20 },
        ["Trueshot Aura"] = { node = 105004, max = 1, level = 25 },
        ["Mortal Shots"] = { node = 105002, max = 5, level = 25 },
        ["Rapid Recuperation"] = { node = 104999, max = 2, level = 30 },
        ["Barrage"] = { node = 105001, max = 3, level = 30 },
        ["Scatter Shot"] = { node = 105000, max = 1, level = 30 },
        ["Ranged Weapon Specialization"] = { node = 104998, max = 5, level = 35 },
        ["Sniper Shot"] = { node = 104997, max = 1, level = 40 },
    } },
    { name = "Survival", role = "damage", nodes = { 104996, 104995, 104994, 104993, 104992, 104990, 104991, 104987, 104986, 104988, 110861, 104989, 104983, 104985, 110860, 104981, 110859, 104984 }, talents = {
        ["Improved Tracking"] = { node = 104996, max = 5, level = 10 },
        ["Deflection"] = { node = 104995, max = 5, level = 10 },
        ["Entrapment"] = { node = 104994, max = 5, level = 15 },
        ["Savage Strikes"] = { node = 104993, max = 2, level = 15 },
        ["Survivalist"] = { node = 104992, max = 5, level = 15 },
        ["Improved Wing Clip"] = { node = 104990, max = 3, level = 15 },
        ["Clever Traps"] = { node = 104991, max = 2, level = 20 },
        ["Surefooted"] = { node = 104987, max = 3, level = 20 },
        ["Deterrence"] = { node = 104986, max = 1, level = 20 },
        ["Survival Tactics"] = { node = 104988, max = 2, level = 25 },
        ["Predator's Edge"] = { node = 110861, max = 5, level = 25 },
        ["Counterattack"] = { node = 104989, max = 1, level = 25 },
        ["Resourcefulness"] = { node = 104983, max = 2, level = 30 },
        ["Expose Prey"] = { node = 104985, max = 2, level = 30 },
        ["Survivalist's Discipline"] = { node = 110860, max = 2, level = 30 },
        ["Strider Kick"] = { node = 104981, max = 1, level = 30 },
        ["Lightning Reflexes"] = { node = 110859, max = 5, level = 35 },
        ["Lacerating Strikes"] = { node = 104984, max = 1, level = 40 },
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
ns.Classes:SetData("HUNTER", "talentMods", {
    { talent = "Focused Fire", node = 104975, tree = 1, level = 15, max = 2, mods = { { k = "dmg", pct = 2, all = true } } },
    { talent = "Lethal Attacks", node = 105011, tree = 2, level = 10, max = 5, mods = { { k = "crit", pct = 5, all = true } } },
    { talent = "Improved Stings", node = 110870, tree = 2, level = 15, max = 3, mods = { { k = "dur", sec = 45, spells = { "Scorpid Sting" } }, { k = "dmg", pct = 20, spells = { "Serpent Sting" } } } },
    { talent = "Careful Aim", node = 105008, tree = 2, level = 15, max = 5, mods = { { k = "power", power = "ap", from = "int", pct = 100 } } },
    { talent = "Barrage", node = 105001, tree = 2, level = 30, max = 3, mods = { { k = "dmg", pct = 15, spells = { "Multi-Shot", "Aimed Shot", "Volley" } } } },
    { talent = "Lightning Reflexes", node = 110859, tree = 3, level = 35, max = 5, mods = { { k = "stat", stat = "agi", pct = 15 } } },
})
-- luacheck: pop
-- END GENERATED talent effects

ns.Classes:Define("HUNTER", H)
