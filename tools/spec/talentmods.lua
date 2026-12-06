-- Generates WhatTheDamage/Data/TalentMods.lua: per class, every talent that changes how much ONE spell does
-- (damage / heal multipliers, crit chance), parsed from the max-rank description in
-- reference/forever/classes/*.md. Re-run after regenerating the reference:
--   tools\bin\lua5.1.exe tools\spec\talentmods.lua
-- A talent modifies named spells, a school's spells, every spell, periodic effects or heals; conditional
-- effects ("your next ...", "for 10 sec after ...", "against Frozen targets") are left out. Unparsed talents
-- that mention damage are printed so the rules can be extended.
local CLASSES = { "Druid", "Hunter", "Mage", "Paladin", "Priest", "Rogue", "Shaman", "Warlock", "Warrior" }
local SCHOOLS = { Holy = true, Fire = true, Nature = true, Frost = true, Shadow = true, Arcane = true, Physical = true }

local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

-- "Fire Blast, Ice Lance, Arcane Blast, and Scorch spells" -> names; "Arcane and Nature spells" -> schools
local function target(list)
    list = trim(list):gsub("^all ", ""):gsub(" spells?$", ""):gsub(" abilit%a+$", ""):gsub(" effects?$", "")
    if list == "" or list == "spells" or list == "spells and abilities" then return { all = true } end
    if list:find("pet") or list:find("hawk") or list:find("[Tt]otem") then return nil end
    local items = {}
    list = list:gsub(", and ", ", "):gsub(" and ", ", "):gsub(" or ", ", ")
    for part in list:gmatch("[^,]+") do items[#items + 1] = trim(part) end
    local schools = {}
    for _, it in ipairs(items) do if SCHOOLS[it] then schools[#schools + 1] = it end end
    if #schools == #items then return { schools = schools } end
    for _, it in ipairs(items) do if SCHOOLS[it] or it:find("^%l") then return nil end end -- "melee weapon", "Bleeding"
    return { spells = items }
end

local CONDITIONAL = { "your next ", " for %d+ sec after", "Bleeding targets", "Frozen targets", "when cast on",
    "per each of", "per your", "at or below", "to your target by", "stacking", "chance to",
    "absorb", "while a ", "while in ", "with two%-handed", "closest enemy" }

local function conditional(clause)
    for _, c in ipairs(CONDITIONAL) do if clause:find(c) then return true end end
    return false
end

-- rules: pattern over one clause -> kind; captures (list, pct) or (pct) for fixed targets
local RULES = {
    { "critical strike damage bonus of your (.-) by (%d+)%%", { "critbonus" } },
    { "critical strike damage bonus", {} }, -- other wording ("melee ability critical strike damage"): not modelled
    { "damage and critical strike chance of your (.-) by (%d+)%%", { "dmg", "crit" } },
    { "your (.-) spell[%a%d ,]- and increases the damage it deals by (%d+)%%", { "dmg" } },
    { "initial damage of your (.-) by (%d+)%%", { "dmg" } },
    { "damage done,[%a ]- by your (.-) by (%d+)%%", { "dmg" } },
    { "periodic damage and healing done by your spells and abilities by (%d+)%%", { "periodic" }, { all = true } },
    { "damage and healing of your instant cast spells by (%d+)%%", { "dmg", "heal" }, { instant = true } },
    { "damage done by your spells by (%d+)%%", { "dmg" }, { all = true } },
    { "all damage you deal by (%d+)%%", { "dmg" }, { all = true } },
    { "all damage you and your pet deal by (%d+)%%", { "dmg" }, { all = true } },
    { "[Yy]our (%a+) damage done by (%d+)%%", { "dmg" }, "school" },
    { "[Yy]our (%a+) damage by (%d+)%%", { "dmg" }, "school" },
    { "[Yy]our (%a+) and (%a+) damage dealt by (%d+)%%", { "dmg" }, "school2" },
    { "damage [%a ]-by your (.-) by (%d+)%%", { "dmg" } },
    { "damage [%a ]-of your (.-) by (%d+)%%", { "dmg" } },
    { "critical strike chance with spells and melee attacks by (%d+)%%", { "crit" }, { all = true } },
    { "critical strike chance with all attacks[%a ]- by (%d+)%%", { "crit" }, { all = true } },
    { "critical strike chance by (%d+)%%", { "crit" }, { all = true } },
    { "critical strike chance of all your (.-) by (%d+)%%", { "crit" } },
    { "critical strike chance of your (.-) by (%d+)%%", { "crit" } },
    { "critical effect chance of your (.-) by (%d+)%%", { "crit" } },
    { "amount healed by your (.-) by (%d+)%%", { "heal" } },
    { "effect of all your healing spells by (%d+)%%", { "heal" }, { all = true } },
    { "effectiveness of your healing spells by (%d+)%%", { "heal" }, { all = true } },
    { "effect of your (.-) by (%d+)%%", { "heal" } },
}

local function parse(desc)
    local mods, seen = {}, {}
    -- clauses: sentences, then ", and " / " and increases"
    -- "Reduces the casting time of your Corruption spell by 2 sec and increases the damage it deals by 10%"
    local text = desc:gsub("(your ([%a ':]+) spell)([^%.]-)increases the damage it deals by", "%1%3increases the damage of your %2 spell by")
    for _, w in ipairs({ "increases", "gives", "reduces", "causes" }) do
        text = text:gsub(",? and " .. w .. " ", ". " .. w .. " ")
    end
    for clause in (text .. "."):gmatch("([^%.]+)%.") do
        if not conditional(clause) then
            for _, rule in ipairs(RULES) do
                local caps = { clause:match(rule[1]) }
                if #caps > 0 then
                    -- consume the matched words, so a later rule can't read them again ("damage bonus of your
                    -- Frost spells" is not a damage increase) but other effects in the clause still match (Shadowform)
                    local s1, e1 = clause:find(rule[1])
                    clause = clause:sub(1, s1 - 1) .. " | " .. clause:sub(e1 + 1)
                    local tgt, pct
                    if rule[3] == "school" then
                        if SCHOOLS[caps[1]] then tgt, pct = { schools = { caps[1] } }, caps[2] end
                    elseif rule[3] == "school2" then
                        if SCHOOLS[caps[1]] and SCHOOLS[caps[2]] then tgt, pct = { schools = { caps[1], caps[2] } }, caps[3] end
                    elseif rule[3] then tgt, pct = rule[3], caps[1]
                    else tgt, pct = target(caps[1]), caps[2] end
                    if tgt and tonumber(pct) then
                        for _, k in ipairs(rule[2]) do
                            local key = k .. ":" .. clause
                            if not seen[key] then
                                seen[key] = true
                                mods[#mods + 1] = { k = k, pct = tonumber(pct), spells = tgt.spells, schools = tgt.schools,
                                    all = tgt.all, instant = tgt.instant }
                            end
                        end
                    end
                end
            end
        end
    end
    return mods
end

local function list(t)
    local o = {}
    for _, v in ipairs(t) do o[#o + 1] = string.format("%q", v) end
    return "{ " .. table.concat(o, ", ") .. " }"
end

local out = { "-- luacheck: ignore 631", "-- GENERATED by tools/spec/talentmods.lua from reference/forever/classes/*.md. Don't hand-edit.",
    "-- [CLASS] = { { talent, tree (TalentTrees order), level, max, mods = { { k = dmg|crit|heal|periodic, pct (at max rank),",
    "--   spells = {names} | schools = {...} | all | instant } } } }", "local _, ns = ...", "ns.TalentMods = {" }
local skipped = {}
for _, cls in ipairs(CLASSES) do
    local f = assert(io.open("reference/forever/classes/" .. cls .. ".md"))
    local tree = 0
    out[#out + 1] = "    " .. cls:upper() .. " = {"
    for line in f:lines() do
        if line:match("^## .- talents %(") then tree = tree + 1
        elseif line:match("^## ") then tree = -1
        elseif tree > 0 and line:match("^| %d+,%d+ |") then
            local cells = {}
            for c in line:gmatch("|([^|]*)") do cells[#cells + 1] = trim(c) end
            local name = cells[2]:gsub("%s*%(node %d+%)", "")
            local max, level, desc = tonumber(cells[3]) or 1, tonumber(cells[6]) or 10, cells[7] or ""
            local mods = parse(desc)
            if #mods > 0 then
                local ms = {}
                for _, m in ipairs(mods) do
                    local tgt = m.spells and ("spells = " .. list(m.spells)) or m.schools and ("schools = " .. list(m.schools))
                        or m.instant and "instant = true" or "all = true"
                    ms[#ms + 1] = string.format("{ k = %q, pct = %d, %s }", m.k, m.pct, tgt)
                end
                out[#out + 1] = string.format("        { talent = %q, tree = %d, level = %d, max = %d, mods = { %s } },",
                    name, tree, level, max, table.concat(ms, ", "))
            elseif desc:find("damage") and (desc:find("Increases") or desc:find("increases")) then
                skipped[#skipped + 1] = cls .. ": " .. name .. " - " .. desc:sub(1, 110)
            end
        end
    end
    f:close()
    out[#out + 1] = "    },"
end
out[#out + 1] = "}"
local w = assert(io.open("WhatTheDamage/Data/TalentMods.lua", "wb"))
w:write(table.concat(out, "\n") .. "\n"); w:close()
print("wrote WhatTheDamage/Data/TalentMods.lua; damage talents not parsed (conditional or new wording):")
for _, s in ipairs(skipped) do print("  " .. s) end
