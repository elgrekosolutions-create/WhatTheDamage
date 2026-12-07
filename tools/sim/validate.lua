-- Real-data validation: loads a real SavedVariables file and the Forever spell reference (every tooltip),
-- then checks invariants that must hold whatever the data. Unlike run.lua (scenarios with data we made up),
-- this catches wrong assumptions about what the game really gives us.
-- Usage (repo root): tools\bin\lua5.1.exe tools\sim\validate.lua data\live\WhatTheDamage.lua [maxPerCheck]
package.path = "tools/sim/?.lua;" .. package.path
local print = print
local file, maxShow = arg[1], tonumber(arg[2]) or 8
assert(file, "usage: validate.lua <SV file> [maxPerCheck]")
local M = require("wowmock")
M.unit("player", { name = "Me", guid = "Player-1-0001", level = 40, health = 5000, max = 5000, isPlayer = true, class = "DRUID" })

-- real tooltips: the reference text minus its header ("Frostbolt 25 Mana ... Requires level 4 <effect>"),
-- with unrendered formulas "(18.8 * 1)" turned into numbers as the client shows them
local refName = {}
for line in io.lines("reference/forever/spells.tsv") do
    local id, name, text = line:match("^(%d+)\t([^\t]*)\t[^\t]*\t[^\t]*\t[^\t]*\t[^\t]*\t[^\t]*\t?(.*)$")
    id = tonumber(id)
    if id then
        M.spellNames[id] = name
        refName[id] = name
        local effect = text:match("Requires level %d+ (.*)$") or text
        effect = effect:gsub("^Requires [%a ]-Weapon ", ""):gsub("%((%d+%.?%d*) %* [%d%.]+%)", function(n)
            return tostring(math.floor(tonumber(n) + 0.5)) end)
        if effect ~= "" then M.descriptions[id] = effect end
    end
end
C_Spell.GetSpellName = function(id) return M.spellNames[id] end
dofile(file)
local ns = M.loadAddon("WhatTheDamage", "WhatTheDamage")
M.boot("WhatTheDamage")
for _ = 1, 3000 do M.advance(1 / 30 + 1e-6); if ns.Util.QueueLength() == 0 then break end end

local failed, total = 0, 0
local function report(name, bad, checked)
    total = total + 1
    if #bad == 0 then print(("ok    %-62s (%d checked)"):format(name, checked)); return end
    failed = failed + 1
    print(("FAIL  %-62s %d of %d"):format(name, #bad, checked))
    for i = 1, math.min(maxShow, #bad) do print("        " .. bad[i]) end
    if #bad > maxShow then print("        ...") end
end
local EP, Priors = ns.EnemyPower, ns.Priors
local ranks = ns.SpellRanks.byId

-- 1. every ranked spell/heal with a number in its tooltip has a positive base
do
    local bad, n = {}, 0
    for id, r in pairs(ranks) do
        if (r[6] == "s" or r[6] == "h") and M.descriptions[id] and M.descriptions[id]:find("%d") and Priors:TooltipTotal(id) then
            n = n + 1
            local bd, bo = EP:Base(id)
            if not bd or (bd + bo) <= 0 then bad[#bad + 1] = ("%s %d (%s): base %s+%s | %s"):format(r[2], id, r[6],
                tostring(bd), tostring(bo), M.descriptions[id]:sub(1, 90)) end
        end
    end
    report("spell base > 0 when the tooltip has a number", bad, n)
end

-- 1b. ranks of one family never go down in tooltip value as their learn level goes up (a misparse of
--     another number in the text breaks this), and seals read their per-hit number, not the Judgement's
do
    local bad, n = {}, 0
    for family, fam in pairs(ns.SpellRanks.families) do
        local list = {}
        for _, id in ipairs(fam) do
            local tip = M.descriptions[id] and Priors:TooltipTotal(id)
            if tip then list[#list + 1] = { lv = ranks[id][1], tip = tip, id = id } end
        end
        table.sort(list, function(a, b) return a.lv < b.lv end)
        for i = 2, #list do
            n = n + 1
            if list[i].tip < list[i - 1].tip * 0.95 then
                bad[#bad + 1] = ("%s: L%d %s -> L%d %s"):format(family, list[i - 1].lv, list[i - 1].tip, list[i].lv, list[i].tip)
            end
        end
        if family:find("^Seal of") then
            for _, x in ipairs(list) do
                local want = tonumber((M.descriptions[x.id] or ""):match("additional (%d+)"))
                if want and math.abs(x.tip - want) > 0.5 then
                    bad[#bad + 1] = ("%s %d: read %s, the seal's hit is %d"):format(family, x.id, x.tip, want)
                end
            end
        end
    end
    report("tooltip values rise with rank; seals read their own hit", bad, n)
end

-- 2. predictions for every class family at every level it exists: positive, >= base, not absurd
do
    local bad, n = {}, 0
    for family, fam in pairs(ns.SpellRanks.families) do
        for level = 10, 60, 10 do
            local id = EP:RankFor(family, level)
            if id and M.descriptions[id] then
                n = n + 1
                local est = EP:Raw(id, { class = fam.class, level = level })
                local r = EP:Rank(id)
                if r.kind == "h" then est = EP:HealEstimate(id, { class = fam.class, level = level }) end
                local tip = Priors:TooltipTotal(id)
                local w = EP:WeaponAbility(id, { class = fam.class, level = level })
                local upper = (tip or 0) * 3 + 3 * (w and w.total or 0) + 3 * (r.direct + r.over) * EP:PriorSP(level, fam.class) + 50
                if tip and not est then
                    bad[#bad + 1] = ("%s L%d (%s %s): no estimate, tooltip %s"):format(family, level, fam.class, r.kind, tip)
                elseif est and (est <= 0 or est ~= est or est > upper) then
                    bad[#bad + 1] = ("%s L%d (%s %s): estimate %.0f, tooltip %s, upper %.0f"):format(family, level, fam.class,
                        r.kind, est, tostring(tip), upper)
                end
            end
        end
    end
    report("class spell predictions positive and bounded (lvl 10-60)", bad, n)
end

-- 3. own learned values: no reactive spells; within MAX_TOOLTIP_RATIO of the tooltip + realistic power
do
    local bad, n = {}, 0
    for key, e in pairs(WhatTheDamageDB.samples) do
        local id = tonumber(key:match("^my:(%d+)") or key:match("^myheal:(%d+)"))
        if id and e.n and e.n > 0 then
            n = n + 1
            local mean = ns.Samples:Mean(key, ns.db.sampleWindow)
            local tip = Priors:TooltipTotal(id)
            local r = EP:Rank(id)
            local power = r and (r.direct + r.over) * 3 * EP:PriorSP(60, "MAGE") * (r.kind == "h" and 1.4 or 1) or 0
            if Priors:IsReactive(id) then bad[#bad + 1] = key .. " reactive spell learned per cast: " .. math.floor(mean)
            elseif Priors:IsWeaponBased(id) then
                -- weapon-based (Sinister Strike "6 damage in addition to your normal weapon damage"): the tooltip
                -- is only the bonus; the weapon part is checked through myweappct, not here (real data 12-07)
            elseif tip and mean > Priors.MAX_TOOLTIP_RATIO * tip + power then
                bad[#bad + 1] = ("%s %s: %.0f vs tooltip %s (+%.0f power)"):format(key, refName[id] or "?", mean, tip, power)
            end
        end
    end
    report("own per-cast values plausible vs tooltip", bad, n)
end

-- 4. people: never ourselves, never both ally and enemy, one entry per person
do
    local bad, n = {}, 0
    local mine = {}
    for _, e in pairs(WhatTheDamageDB.samples) do if e.char then mine[(e.char:gsub("%-", " ", 1))] = true end end
    local canon = ns.Inspector.Canon
    local seen = {}
    for _, which in ipairs({ "players", "allies" }) do
        for name in pairs(WhatTheDamageDB[which] or {}) do
            n = n + 1
            local c = canon(name)
            if mine[c] then bad[#bad + 1] = which .. ": own character " .. name end
            if seen[c] and seen[c] ~= which then bad[#bad + 1] = c .. " is both " .. seen[c] .. " and " .. which end
            if seen[c] == which then bad[#bad + 1] = c .. " listed twice in " .. which end
            seen[c] = which
        end
    end
    for key in pairs(WhatTheDamageDB.samples) do
        local who = key:match("^rate:name:(.+):%d+$") or key:match("^plrfight:(.+):%d+$") or key:match("^melee:name:(.+)$")
        if who and mine[(who:gsub("@.*$", ""))] then bad[#bad + 1] = "own character as a damage source: " .. key end
    end
    report("people stores: no self, no overlap, no duplicates", bad, n)
end

-- 5. mob categories hold no known players
do
    local bad, n = {}, 0
    for _, cat in ipairs({ "melee", "casts" }) do
        for _, r in ipairs(ns.Explorer:Rows(cat)) do
            n = n + 1
            if ns.Units:Player(r.group) or ns.Units:Ally(r.group) then bad[#bad + 1] = cat .. ": " .. r.key end
        end
    end
    report("mob panels: no players", bad, n)
end

-- 6. every Inspector row: finite numbers, low <= average <= high, a name; tooltips build
do
    local bad, n = {}, 0
    local I = ns.Inspector
    local function finite(v) return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge end
    for _, m in ipairs(I.MODES) do
        I.mode = m.id
        for _, s in ipairs(I:Sources(m.id)) do
            local items = I:Breakdown(s, nil, { totals = true }, m)
            for _, r in ipairs(items) do
                if not r.header then
                    n = n + 1
                    if not finite(r.mean) then bad[#bad + 1] = m.id .. " " .. s.name .. " " .. r.key .. " mean " .. tostring(r.mean)
                    elseif not r.predicted and r.min >= 0 and (r.min > r.mean + 0.5 or r.max < r.mean - 0.5) then
                        bad[#bad + 1] = ("%s %s %s: low %s avg %s high %s"):format(m.id, s.name, r.key, r.min, r.mean, r.max)
                    elseif not r.name or r.name == "" or r.name:find("^spell %d") and not r.predicted then
                        -- (unnamed: the reference has no entry for that ID; fine in game, noted here)
                    end
                    local ok, err = pcall(I.TooltipLines, I, r, m, s, true)
                    if not ok then bad[#bad + 1] = m.id .. " " .. r.key .. " tooltip error: " .. tostring(err) end
                end
            end
        end
    end
    report("inspector rows finite, low <= avg <= high, tooltips build", bad, n)
end

-- 7. implied power from tooltips: within 0..3x the level's typical (what the tooltip claims)
do
    local bad, n = {}, 0
    local I = ns.Inspector
    I.mode = "me"
    for _, s in ipairs(I:Sources("me")) do
        for _, r in ipairs(I:Breakdown(s, nil, {}, I.MODES[1])) do
            if not r.header then
                for _, l in ipairs(I:TooltipLines(r, I.MODES[1], s, false)) do
                    local v = tonumber(tostring(l[1]):match("means ~(%d+)"))
                    if v then
                        n = n + 1
                        if v > 3 * EP:PriorSP(60, "MAGE") * 1.4 + 200 then bad[#bad + 1] = s.name .. " " .. r.key .. " implies " .. v end
                    end
                end
            end
        end
    end
    report("implied spell/healing power plausible", bad, n)
end

-- 8. enemy/ally values per hit: within 4x of the model where the model has a number
do
    local bad, n = {}, 0
    for key, e in pairs(WhatTheDamageDB.samples) do
        local who, id = key:match("^plr:(.+):(%d+)$")
        if not who then who, id = key:match("^allycast:(.+):(%d+)$") end
        id = tonumber(id)
        if who and id and e.n > 0 then
            local p = ns.Units:Player(who) or ns.Units:Ally(who)
            local est = p and EP:Raw(id, { name = who, class = p.class, level = p.level })
            if est and est > 0 then
                n = n + 1
                local mean = ns.Samples:Mean(key, ns.db.sampleWindow)
                if mean > 4 * est or mean < est / 4 then bad[#bad + 1] = ("%s: %.0f vs model %.0f"):format(key, mean, est) end
            end
        end
    end
    report("player per-hit values within 4x of the model", bad, n)
end

-- 9. calibration factors (pow:plr) within the accepted range, and only for known enemy players
do
    local bad, n = {}, 0
    for key, e in pairs(WhatTheDamageDB.samples) do
        local who = key:match("^pow:plr:(.+)$")
        if who and e.n > 0 then
            n = n + 1
            local k = ns.Samples:Mean(key, ns.db.sampleWindow) / 100
            if k < ns.Calibrate.K_MIN or k > ns.Calibrate.K_MAX then bad[#bad + 1] = ("%s factor %.2f"):format(key, k) end
            if not ns.Units:Player(who) then bad[#bad + 1] = key .. ": not a known enemy player" end
        end
    end
    report("calibration factors in range, for known enemy players", bad, n)
end

for _, e in ipairs(M.errors) do print("LUA ERROR: " .. e) end
print(("\n%d of %d checks failed"):format(failed, total))
os.exit(failed == 0 and 0 or 1)
