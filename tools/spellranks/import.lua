-- Builds WhatTheDamage/Data/SpellRanks.lua from PrettyTooltip's Data/SpellParts.lua
-- (MIT, (c) 2026 FallenShard, https://github.com/FallenShard/PrettyTooltip), which is generated
-- from WoW Forever's client tables. We keep, per damage rank: level learned, coefficients of the
-- direct part and of the over-time part (talent conditions resolved to "no talent"), tick count.
-- Usage: tools\bin\lua5.1.exe tools\spellranks\import.lua <PrettyTooltip>\Data\SpellParts.lua <commit>
local src, commit = arg[1], arg[2] or "?"
GetLocale = function() return "enUS" end
local ns = {}
assert(loadfile(src))("PrettyTooltip", ns)

-- class of each damage spell family (ours: PrettyTooltip has no class mapping)
local CLASS = {
    WARRIOR = { "Bloodthirst", "Cleave", "Heroic Strike", "Mortal Strike", "Overpower", "Revenge", "Slam",
        "Slam (Improved Slam)", "Victory Rush" },
    ROGUE = { "Ambush", "Backstab", "Ghostly Strike", "Hemorrhage", "Mutilate", "Riposte", "Sinister Strike" },
    HUNTER = { "Aimed Shot", "Black Arrow", "Counterattack", "Mongoose Bite", "Raptor Strike", "Scatter Shot", "Mend Pet" },
    MAGE = { "Ice Barrier", "Frost Ward", "Arcane Blast", "Arcane Explosion", "Arcane Missiles", "Blast Wave", "Blizzard", "Cone of Cold",
        "Fire Blast", "Fireball", "Flamestrike", "Frost Nova", "Frostbolt", "Frostfire Bolt", "Pyroblast", "Scorch" },
    WARLOCK = { "Bane of Agony", "Bane of Doom", "Conflagrate", "Corruption", "Death Coil", "Drain Life", "Drain Soul",
        "Hellfire", "Immolate", "Incinerate", "Rain of Fire", "Searing Pain", "Shadow Bolt", "Shadowburn",
        "Siphon Life", "Soul Fire" },
    PRIEST = { "Devouring Plague", "Holy Fire", "Holy Nova", "Mind Blast", "Mind Flay", "Penance", "Shadow Word: Death",
        "Shadow Word: Pain", "Smite", "Starshards", "Touch of Weakness", "Chastise", "Shadowguard",
        "Flash Heal", "Greater Heal", "Heal", "Lesser Heal", "Prayer of Healing", "Prayer of Mending", "Renew",
        "Power Word: Shield", "Desperate Prayer" },
    DRUID = { "Arcane Wrath", "Entangling Roots", "Hurricane", "Insect Swarm", "Moonfire", "Starfire", "Wrath",
        "Thorns", "Nature's Grasp", "Claw", "Maul", "Ravage", "Shred", "Swipe",
        "Healing Touch", "Regrowth", "Rejuvenation", "Tranquility", "Wild Growth" },
    SHAMAN = { "Chain Lightning", "Earth Shock", "Fire Nova", "Flame Shock", "Frost Shock", "Lightning Bolt",
        "Lightning Shield", "Magma Totem", "Searing Totem", "Lava Breath", "Stormstrike", "Flametongue Weapon",
        "Frostbrand Weapon", "Chain Heal", "Healing Wave", "Lesser Healing Wave", "Healing Stream Totem", "Riptide" },
    PALADIN = { "Consecration", "Exorcism", "Exorcism (Exorcist)", "Hammer of Wrath", "Holy Shock", "Holy Wrath",
        "Holy Shield", "Judgement of Command", "Judgement of Righteousness", "Judgement of Fury", "Retribution Aura",
        "Holy Strike", "Seal of Command", "Seal of Fury", "Seal of Righteousness", "Flash of Light", "Holy Light" },
}
local classOf = {}
for cls, names in pairs(CLASS) do for _, n in ipairs(names) do classOf[n] = cls end end

local function resolve(v)
    if type(v) == "number" then return v end
    if type(v) ~= "table" then return nil end
    -- { "s"|"a", id, ifNot, ifYes } -> ifNot;  { "r", talent, rank0, ... } -> rank0
    return resolve(v[3])
end

local out, families, skipped = {}, {}, {}
for name, ids in pairs(ns.spellPartsByName) do
    local cls = classOf[name]
    if not cls then skipped[#skipped + 1] = name else
        local ranks = {}
        for _, id in ipairs(ids) do
            local p = ns.spellParts[id]
            if p then
                -- kind: "s" spell damage, "w" weapon % ability, "f" weapon + flat bonus, "h" heal/absorb
                local d, o, ticks, kind
                for i = 3, #p do
                    local part = p[i]
                    local t = part[1]
                    if not part.hidden and (t == "damage" or t == "heal" or t == "absorb") then
                        if kind == nil or kind == "h" then kind = (t == "damage") and "s" or "h" end
                        if (t == "damage") == (kind == "s") then
                            local c = resolve(part.sp) or resolve(part.heal)
                            if part.ticks then o, ticks = (o or 0) + (c or 0), part.ticks
                            elseif not d then d = c end
                        end
                    elseif t == "weapon" and not kind then
                        kind = part.pct and "w" or "f"
                    end
                end
                if kind then
                    out[#out + 1] = string.format("    [%d] = { %d, %q, %s, %s, %s, %q },", id, p[1], name,
                        d and string.format("%.4g", d) or "nil", o and string.format("%.4g", o) or "nil", ticks or "nil", kind)
                    ranks[#ranks + 1] = { id = id, level = p[1] }
                end
            end
        end
        table.sort(ranks, function(a, b) return a.level < b.level end)
        if #ranks > 0 then
            local list = {}
            for _, r in ipairs(ranks) do list[#list + 1] = tostring(r.id) end
            families[#families + 1] = string.format("    [%q] = { class = %q, %s },", name, cls, table.concat(list, ", "))
        end
    end
end
table.sort(out); table.sort(families)

local f = assert(io.open("WhatTheDamage/Data/SpellRanks.lua", "w"))
f:write([[
-- GENERATED by tools/spellranks/import.lua - do not edit by hand.
-- Source: PrettyTooltip Data/SpellParts.lua, commit ]] .. commit .. [[ (generated from WoW Forever's
-- client tables). Coefficients are with no talents; level = level the rank is learned.
--
-- PrettyTooltip - MIT License - Copyright (c) 2026 FallenShard
-- Permission is hereby granted, free of charge, to any person obtaining a copy of this software and
-- associated documentation files (the "Software"), to deal in the Software without restriction, including
-- without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
-- copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the
-- following conditions: The above copyright notice and this permission notice shall be included in all
-- copies or substantial portions of the Software.
-- THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT
-- LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO
-- EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER
-- IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE
-- USE OR OTHER DEALINGS IN THE SOFTWARE.
local _, ns = ...

ns.SpellRanks = {
    -- [spellID] = { level learned, family, direct coef, over-time coef (total), ticks, kind }
    -- kind: "s" spell damage, "w" weapon-% ability, "f" weapon + flat bonus, "h" heal / absorb
    byId = {
]] .. table.concat(out, "\n") .. [[

    },
    -- [family] = { class = CLASS, rank IDs from lowest level up }
    families = {
]] .. table.concat(families, "\n") .. [[

    },
}
]])
f:close()
table.sort(skipped)
print(#out .. " ranks, " .. #families .. " families. Unmapped (no class known, skipped): " .. table.concat(skipped, ", "))
