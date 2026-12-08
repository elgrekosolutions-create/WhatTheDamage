-- Generates the "talent effects" block of each WhatTheDamage/Classes/<Class>.lua: per class, every talent that changes how much ONE spell does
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

local STATS = { Intellect = "int", Spirit = "spi", Strength = "str", Agility = "agi", Stamina = "sta" }

-- Effects that change a stat or how long a spell lasts (not a % on damage). Returns mods and the text without them.
--   { k = "dur", sec, spells }              "Increases the duration of your Moonfire and Rejuvenation spells by 3 sec, ..."
--   { k = "stat", stat, pct }               "Increases your (total) Intellect by 10%"
--   { k = "power", power = sp|heal|ap, from = int|spi|level, pct, cond = form|pet }
--                                           "Increases your spell damage by up to 60% of your Intellect"
local function parseOther(desc)
    local mods = {}
    local s = desc:find("duration of your ")
    if s then
        local sentence = desc:sub(s):match("^[^%.]+") or ""
        for names, secs in sentence:gmatch("your ([%a ':]-) [sa][pb]%a+ by (%d+%.?%d*) sec") do
            local list = {}
            for n in (names:gsub(" and ", ",")):gmatch("[^,]+") do list[#list + 1] = trim(n) end
            mods[#mods + 1] = { k = "dur", sec = tonumber(secs), spells = list }
        end
    end
    local st, pct = desc:match("^[Ii]ncreases your t?o?t?a?l? ?(%a+) by (%d+)%%")
    if st and STATS[st] then mods[#mods + 1] = { k = "stat", stat = STATS[st], pct = tonumber(pct) } end
    local rest = desc
    for what, p, from in desc:gmatch("your ([%a',%s]-) by [%a ]-(%d+)%% of your (%a+ ?%a*)") do
        from = from:gsub("^total ", ""):match("^%a+")
        local src = ({ Intellect = "int", Spirit = "spi", level = "level" })[from]
        local cond = what:find("Form") and "form" or (desc:find("[Dd]emon pet active") and "pet") or nil
        local powers = {}
        if what:find("Attack Power") then powers = { "ap" }
        elseif what:find("spell damage and healing") then powers = { "sp", "heal" }
        elseif what:find("spell healing") then powers = { "heal" }
        elseif what:find("spell damage") then powers = { "sp" } end
        if src then
            for _, pw in ipairs(powers) do
                mods[#mods + 1] = { k = "power", power = pw, from = src, pct = tonumber(p), cond = cond }
            end
        end
    end
    if #mods > 0 then
        rest = rest:gsub("duration of your [^%.]+", ""):gsub("[^%.]-%d+%% of your %a+ ?%a*", "")
    end
    return mods, rest
end

local function parse(desc)
    local other
    other, desc = parseOther(desc)
    local mods, seen = {}, {}
    for _, m in ipairs(other) do mods[#mods + 1] = m end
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

local CF = dofile("tools/spec/classfile.lua")
local HEADER = {
    "-- Talent effects (what PlayerModel applies for this class): { talent, node, tree (talent tree order), level, max,",
    "--   mods = { { k = dmg|crit|heal|periodic|critbonus, pct (at max rank), spells = {names} | schools | all | instant }",
    "--   | { k = dur, sec, spells } | { k = stat, stat, pct } | { k = power, power = sp|heal|ap, from = int|spi|level, pct,",
    "--   cond = form|pet } } }" }
local skipped = {}
for _, cls in ipairs(CLASSES) do
    local f = assert(io.open("reference/forever/classes/" .. cls .. ".md"))
    local tree = 0
    local out = {}
    for _, h in ipairs(HEADER) do out[#out + 1] = h end
    out[#out + 1] = string.format("ns.Classes:SetData(%q, \"talentMods\", {", cls:upper())
    for line in f:lines() do
        if line:match("^## .- talents %(") then tree = tree + 1
        elseif line:match("^## ") then tree = -1
        elseif tree > 0 and line:match("^| %d+,%d+ |") then
            local cells = {}
            for c in line:gmatch("|([^|]*)") do cells[#cells + 1] = trim(c) end
            local node = tonumber(cells[2]:match("%(node (%d+)%)"))
            local name = cells[2]:gsub("%s*%(node %d+%)", "")
            local max, level, desc = tonumber(cells[3]) or 1, tonumber(cells[6]) or 10, cells[7] or ""
            local mods = parse(desc)
            if #mods > 0 then
                local ms = {}
                for _, m in ipairs(mods) do
                    if m.k == "dur" then
                        ms[#ms + 1] = string.format("{ k = \"dur\", sec = %s, spells = %s }", tostring(m.sec), list(m.spells))
                    elseif m.k == "stat" then
                        ms[#ms + 1] = string.format("{ k = \"stat\", stat = %q, pct = %d }", m.stat, m.pct)
                    elseif m.k == "power" then
                        ms[#ms + 1] = string.format("{ k = \"power\", power = %q, from = %q, pct = %d%s }", m.power, m.from,
                            m.pct, m.cond and string.format(", cond = %q", m.cond) or "")
                    else
                        local tgt = m.spells and ("spells = " .. list(m.spells)) or m.schools and ("schools = " .. list(m.schools))
                            or m.instant and "instant = true" or "all = true"
                        ms[#ms + 1] = string.format("{ k = %q, pct = %d, %s }", m.k, m.pct, tgt)
                    end
                end
                out[#out + 1] = string.format("    { talent = %q, node = %s, tree = %d, level = %d, max = %d, mods = { %s } },",
                    name, tostring(node), tree, level, max, table.concat(ms, ", "))
            elseif desc:find("damage") and (desc:find("Increases") or desc:find("increases")) then
                skipped[#skipped + 1] = cls .. ": " .. name .. " - " .. desc:sub(1, 110)
            end
        end
    end
    f:close()
    out[#out + 1] = "})"
    CF.writeBlock(cls, "talent effects", "tools/spec/talentmods.lua", table.concat(out, "\n"))
end
print("wrote the talent effects into WhatTheDamage/Classes/*.lua; damage talents not parsed (conditional or new wording):")
for _, s in ipairs(skipped) do print("  " .. s) end
