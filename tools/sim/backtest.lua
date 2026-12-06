-- Backtest of the PlayerModel time budget on OUR OWN fights, from the logs in SavedVariables backups.
--   tools\bin\lua5.1.exe tools\sim\backtest.lua [SV files...]   (default: data/backups/*.lua + data/live)
-- For our own fights the logs hold the truth: the fight's length (ourFight), every spell's meter total and
-- how many casts we made (learn my:/myheal:/myarea:/mychanfull: lines). The time budget assumes a player
-- spends BUSY of a fight casting; here we measure that share for real, and how far a per cast estimated
-- from the budget would be from the real one (estimate = real x actual busy / BUSY).
-- Only "complete" fights count: every non-auto spell the meter listed has a cast count.
local BUSY = tonumber(os.getenv("WTD_BUSY") or "") or 0.85
local GCD = 1.5
local AUTOS = { [6603] = true, [5019] = true, [75] = true, [3018] = true, [2764] = true }

-- cast time per spell id from the Forever tooltips: "1.5 sec cast", "Instant", "Channeled ... over 5 sec"
local castTime, names, classOf = {}, {}, {}
do
    local f = io.open("reference/forever/spells.tsv")
    if f then
        for line in f:lines() do
            local id, name, _, _, _, _, _, text = line:match("^(%d+)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t(.*)$")
            id = tonumber(id)
            if id and text then
                names[id] = name
                local cls = line:match("^%d+	[^	]*	([^	]*)")
                if cls and cls ~= "" then classOf[id] = cls end
                local cast = tonumber(text:match("(%d+%.?%d*) sec cast"))
                if text:find("Channeled") then
                    cast = tonumber(text:match("over (%d+%.?%d*) sec") or text:match("for (%d+%.?%d*) sec")) or 5
                end
                castTime[id] = math.max(GCD, cast or 0)
            end
        end
        f:close()
    else
        print("reference/forever/spells.tsv missing: cast times default to the GCD")
    end
end

local files = { ... }
if #files == 0 then
    local p = io.popen('dir /b /o:n "data\\backups\\*.lua" 2>nul')
    for l in p:lines() do files[#files + 1] = "data/backups/" .. l end
    p:close()
    files[#files + 1] = "data/live/WhatTheDamage.lua"
end

-- log lines, de-duplicated across snapshots (each backup holds the rolling log), first-seen order
local lines, seen = {}, {}
for _, path in ipairs(files) do
    local f = io.open(path)
    if f then
        for l in f:lines() do
            local s = l:match('^"(%d%d:%d%d:%d%d .-)",?$')
            if s and not seen[s] and (s:find("%] fight ") or s:find("%] learn ")) then
                seen[s] = true
                lines[#lines + 1] = s
            end
        end
        f:close()
    end
end

-- fights: "fight DamageDone total=" starts one (ourFight = seconds); its "#n ... id= X total= Y" spell lines,
-- the HealingDone ones, then learn lines with casts
local fights, cur = {}, nil
for _, s in ipairs(lines) do
    local secs = s:match("fight  DamageDone total= %d+ spells= %d+ meterDuration= %d+ ourFight= ([%d%.]+)")
    if secs then
        cur = { secs = tonumber(secs), spells = {}, casts = {} }
        fights[#fights + 1] = cur
    elseif cur then
        local id, total = s:match("fight  %a+Done #%d+ .- id= (%d+) total= (%d+)")
        if id then cur.spells[tonumber(id)] = (cur.spells[tonumber(id)] or 0) + tonumber(total) end
        local lid, casts = s:match("learn  my%a*:(%d+)[@%w]* .-casts=(%d+)")
        if not lid then lid, casts = s:match("learn  myarea:(%d+) .-casts (%d+)") end
        if lid then cur.casts[tonumber(lid)] = tonumber(casts) end
        local mapped, to = s:match("learn  my:(%d+) .- meter ID %-> our cast (%d+)")
        if mapped then cur.alias = cur.alias or {}; cur.alias[tonumber(mapped)] = tonumber(to) end
        if s:find("fight  DamageTaken total=") and cur.done then cur = nil end
        if s:find("fight  HealingDone total=") then cur.done = true end
    end
end

-- spells never counted as casts anywhere (seal procs, Judgement effects, missiles of a channel, meter effect
-- IDs): not casts of their own
local everCast = {}
for _, f in ipairs(fights) do for id in pairs(f.casts) do everCast[id] = true end end
local busy, skipped = {}, { short = 0, incomplete = 0, empty = 0 }
local why = {}
for _, f in ipairs(fights) do
    local t, n, missing = 0, 0, nil
    for id in pairs(f.spells) do
        local cid = f.alias and f.alias[id] or id
        if not AUTOS[id] and everCast[cid] then
            local c = f.casts[cid]
            if c then t = t + c * (castTime[cid] or GCD); n = n + c; f.class = f.class or classOf[cid]
            elseif f.spells[id] > 0 then missing = names[id] or tostring(id) end
        end
    end
    if f.secs < 8 then skipped.short = skipped.short + 1
    elseif missing then skipped.incomplete = skipped.incomplete + 1; why[missing] = (why[missing] or 0) + 1
    elseif n == 0 then skipped.empty = skipped.empty + 1
    else busy[#busy + 1] = { b = t / f.secs, secs = f.secs, n = n, class = f.class or "?" } end
end

table.sort(busy, function(a, b) return a.b < b.b end)
local function q(p) return busy[math.max(1, math.floor(#busy * p + 0.5))].b end
print(string.format("fights in logs: %d; usable: %d (skipped: %d under 8 s, %d with a spell without a cast count, %d no casts)",
    #fights, #busy, skipped.short, skipped.incomplete, skipped.empty))
if #busy == 0 then return end
print(string.format("real share of the fight spent casting (busy): min %.2f  25%% %.2f  median %.2f  75%% %.2f  max %.2f",
    busy[1].b, q(0.25), q(0.5), q(0.75), busy[#busy].b))
local within, sum = 0, 0
for _, x in ipairs(busy) do
    local ratio = BUSY / x.b -- estimate / real per cast
    sum = sum + math.abs(math.log(ratio))
    if ratio >= 0.8 and ratio <= 1.25 then within = within + 1 end
end
print(string.format("budget with BUSY=%.2f: per cast within +-25%% of the real one in %d of %d fights (%.0f%%), "
    .. "typical error x%.2f", BUSY, within, #busy, 100 * within / #busy, math.exp(sum / #busy)))
local best, bestErr
for b = 0.30, 1.0, 0.05 do
    local e = 0
    for _, x in ipairs(busy) do e = e + math.abs(math.log(b / x.b)) end
    if not bestErr or e < bestErr then best, bestErr = b, e end
end
print(string.format("best constant BUSY = %.2f (typical error x%.2f)", best, math.exp(bestErr / #busy)))
local top = {}
for k, v in pairs(why) do top[#top + 1] = { k, v } end
table.sort(top, function(a, b) return a[2] > b[2] end)
local t = {}
for i = 1, math.min(6, #top) do t[#t + 1] = top[i][1] .. " x" .. top[i][2] end
if #t > 0 then print("most common spell without a cast count: " .. table.concat(t, ", ")) end

local byClass = {}
for _, x in ipairs(busy) do
    local c = byClass[x.class] or {}
    byClass[x.class] = c
    c[#c + 1] = x.b
end
for cls, v in pairs(byClass) do
    table.sort(v)
    print(string.format("  %-8s fights %3d  busy median %.2f  (25%% %.2f, 75%% %.2f)", cls, #v, v[math.ceil(#v / 2)],
        v[math.max(1, math.floor(#v * 0.25 + 0.5))], v[math.max(1, math.floor(#v * 0.75 + 0.5))]))
end
local long = {}
for _, x in ipairs(busy) do if x.secs >= 30 then long[#long + 1] = x.b end end
table.sort(long)
if #long > 0 then print(string.format("fights of 30 s or more: %d, busy median %.2f", #long, long[math.ceil(#long / 2)])) end

-- the constants PlayerModel uses (per class): how far would its per cast be off?
local PER = { Mage = 0.73, Warlock = 0.34, Paladin = 0.18, Hunter = 0.20 }
local w, s2, n2 = 0, 0, 0
for _, x in ipairs(busy) do
    local b = PER[x.class] or 0.5
    local ratio = b / x.b
    s2, n2 = s2 + math.abs(math.log(ratio)), n2 + 1
    if ratio >= 0.8 and ratio <= 1.25 then w = w + 1 end
end
print(string.format("PlayerModel per-class constants: per cast within +-25%% in %d of %d fights (%.0f%%), typical error x%.2f",
    w, n2, 100 * w / n2, math.exp(s2 / n2)))
