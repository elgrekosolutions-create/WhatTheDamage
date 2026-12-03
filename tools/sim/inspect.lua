-- Load a real SavedVariables file into the mock client and dump every Explorer panel + DB checks.
-- Usage (repo root): tools\bin\lua5.1.exe tools\sim\inspect.lua data\live\WhatTheDamage.lua [category] [maxRows]
package.path = "tools/sim/?.lua;" .. package.path
local print = print
local file, onlyCat, maxRows = arg[1], arg[2] ~= "" and arg[2] or nil, tonumber(arg[3]) or 15
assert(file, "usage: inspect.lua <SV file> [category] [maxRows]")
local M = require("wowmock")
M.unit("player", { name = "Me", guid = "Player-1-0001", level = 40, health = 5000, max = 5000, isPlayer = true, class = "DRUID" })
-- spell names + tooltips from the reference dump, so rows read as in game
for line in io.lines("reference/forever/spells.tsv") do
    local id, name, _, _, _, _, _, text = line:match("^(%d+)	([^	]*)	([^	]*)	([^	]*)	([^	]*)	([^	]*)	([^	]*)	?(.*)$")
    id = tonumber(id)
    if id then M.spellNames[id] = name; if text and text ~= "" then M.descriptions[id] = text end end
end
C_Spell.GetSpellName = function(id) return M.spellNames[id] end
dofile(file)
local ns = M.loadAddon("WhatTheDamage", "WhatTheDamage")
M.boot("WhatTheDamage")
for _ = 1, 3000 do M.advance(1 / 30 + 1e-6); if ns.Util.QueueLength() == 0 then break end end
for _, e in ipairs(M.errors) do print("LUA ERROR: " .. e) end

local db = WhatTheDamageDB
local n, byPrefix = 0, {}
for k in pairs(db.samples) do
    n = n + 1
    local p = k:match("^([%a]+):") or "?"
    byPrefix[p] = (byPrefix[p] or 0) + 1
end
print(("samples=%d players=%d allies=%d"):format(n, 0 + (function() local c = 0 for _ in pairs(db.players or {}) do c = c + 1 end return c end)(),
    (function() local c = 0 for _ in pairs(db.allies or {}) do c = c + 1 end return c end)()))
local pl = {}
for p, c in pairs(byPrefix) do pl[#pl + 1] = p .. "=" .. c end
table.sort(pl); print("prefixes: " .. table.concat(pl, " "))

-- keys that fall into no category but "all"
local E = ns.Explorer
local cats = E.CATS or {}
local function fmt(v) if type(v) ~= "number" then return tostring(v) end return v == math.floor(v) and tostring(v) or ("%.1f"):format(v) end
for _, c in ipairs(cats) do
    if not onlyCat or onlyCat == c.id then
        local rows = E:Rows(c.id)
        print(("\n== %s (%s): %d rows"):format(c.label, c.id, #rows))
        table.sort(rows, function(a, b) return a.key < b.key end)
        for i, r in ipairs(rows) do
            if i > maxRows then print("  ...") break end
            print(("  %-44s | %-26s | %-14s | %-10s | L=%s P=%s inst=%s over=%s lo=%s hi=%s n=%s/%s"):format(
                r.key:sub(1, 44), r.name:sub(1, 26), r.group:sub(1, 14), tostring(r.class), fmt(r.learned), fmt(r.used),
                fmt(r.direct), fmt(r.over), fmt(r.min), fmt(r.max), fmt(r.n), fmt(r.total)))
        end
    end
end

-- panel health: shown categories, missing classes, suspicious values
local has = E:NonEmptyCats()
local shown = {}
for _, c in ipairs(cats) do if has[c.id] then shown[#shown + 1] = c.label end end
print("\nshown categories: " .. table.concat(shown, ", "))
for _, c in ipairs(cats) do
    local rows = E:Rows(c.id)
    local noClass, zero, spellN, big = 0, 0, 0, {}
    local med = {}
    for _, r in ipairs(rows) do
        if not r.class then noClass = noClass + 1 end
        if (r.learned or 0) <= 0 then zero = zero + 1 end
        if r.name:find("^spell %d") then spellN = spellN + 1 end
        if r.max and r.mean and r.mean > 0 and r.max > 4 * r.mean and r.n >= 3 then big[#big + 1] = r.key .. " mean=" .. fmt(r.mean) .. " max=" .. fmt(r.max) end
    end
    if #rows > 0 then
        print(("%-16s rows=%d noClass=%d learned<=0=%d unnamed=%d spread>4x=%d"):format(c.id, #rows, noClass, zero, spellN, #big))
        for i = 1, math.min(3, #big) do print("    " .. big[i]) end
    end
end

-- Inspector (main window): every tab, top sources, the first one's header + abilities + a tooltip
local I = ns.Inspector
local function strip(t) return (tostring(t):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")) end
I:Toggle()
for _, m in ipairs(I.MODES) do
    I.mode, I.selected, I.spell, I.spec = m.id, nil, nil, nil
    I:Refresh()
    local src = I:Sources(m.id)
    print(("\n## %s | %s"):format(m.label, strip(I.leftTitle:GetText())))
    for i = 1, math.min(maxRows, #src) do
        local s = src[i]
        local _, v, suf = I.Measure(s)
        print(("   %3s %-26s %-8s %s%s%s"):format(tostring(s.level or "??"), s.name:sub(1, 26), tostring(s.class),
            fmt(v), suf, s.noData and " (no data)" or ""))
    end
    print("   header: " .. (strip(I.header:GetText()):gsub("\n", " / ")))
    for _, row in ipairs(I.spellBox._rows or {}) do
        local cells = {}
        for k = #row.cells, 1, -1 do cells[#cells + 1] = strip(row.cells[k]:GetText()) end
        print(("     | %-40s %s"):format(strip(row.left:GetText()):sub(1, 40), table.concat(cells, " | ")))
    end
    local rows = I.spellBox._rows or {}
    local pick = rows[2] or rows[1]
    if pick and pick.data and not pick.data.header then
        print("   tooltip (alt):")
        for _, l in ipairs(I:TooltipLines(pick.data, m, I.cur, true)) do print("      " .. l[1] .. (l[2] and ("  =  " .. l[2]) or "")) end
    end
end
for _, e in ipairs(M.errors) do print("LUA ERROR: " .. e) end

-- 4th argument: one person or mob by name -> their full ability list (all sections, totals included)
if arg[4] then
    local I2 = ns.Inspector
    I2:Open(arg[4])
    print(("\n## %s (%s)"):format(tostring(I2.selected), I2.mode))
    for _, r in ipairs(I2:Breakdown(I2.cur, nil, { totals = true })) do
        print(r.header and ("  == " .. r.name) or ("     %-44s %8s  %s"):format(r.name, fmt(r.mean), r.key))
    end
end
