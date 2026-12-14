-- Longevity / scale test: a DB as it would look after years of play with sharing on.
-- Usage (from repo root): tools\bin\lua5.1.exe tools\sim\stress.lua [keys]
-- Reports times (os.clock, this PC; WoW's Lua is in the same ballpark) and the saved size.
package.path = "tools/sim/?.lua;" .. package.path
local print = print
local KEYS = tonumber(arg and arg[1]) or 20000
local PEERS = 5

local failures = 0
local function check(cond, msg) if not cond then failures = failures + 1; print("  FAIL: " .. msg) end end
local function ms(t0) return (os.clock() - t0) * 1000 end

--- rough saved-file size: what WoW writes for this table
local function size(v)
    local t = type(v)
    if t == "string" then return #v + 4 elseif t == "number" then return 8 elseif t == "boolean" then return 6 end
    if t ~= "table" then return 4 end
    local s = 4
    for k, x in pairs(v) do s = s + size(k) + size(x) + 6 end
    return s
end

local DAY = 86400
local function ring(n, base)
    local r = {}
    for i = 1, n do r[i] = base + (i % 7) * 3 end
    return r
end

--- years of data: own keys, mobs by name/id/zone, enemy players, peers from guild sharing
local function bigDB(now)
    local samples, players, npcSpells = {}, {}, {}
    local kinds = { "melee:name:Mob%d", "cast:name:Mob%d", "npc:%d:9613", "plr:Player%d:116", "cls:MAGE:%d",
        "melee:zone:Zone%d:normal", "my:%d" }
    for i = 1, KEYS do
        local key = kinds[(i % #kinds) + 1]:format(i)
        local age = (i % 1100) * DAY -- spread over 3 years
        local e = { n = 50, ring = ring(50, 100 + i % 50), idx = 50, landed = 3, noDamage = 1, own = true,
            lastSeen = now - age, name = "Spell " .. i, src = "Mob" .. i, zone = "Zone" .. (i % 80) }
        if i % 2 == 0 then
            e.peers = {}
            for p = 1, PEERS do e.peers["Peer" .. p .. "-Surname"] = { r = ring(10, 90), t = now - age - p * 30 * DAY } end
        end
        samples[key] = e
        if i % 4 == 0 then npcSpells["Mob" .. i] = { [9613] = 50, [133] = 80 } end
    end
    for i = 1, 2000 do players["Player" .. i] = { class = "MAGE", level = 60, guid = "Player-1-" .. i, seen = now - i * DAY } end
    return { schema = 99, profile = { devMode = true }, samples = samples, players = players, npcSpells = npcSpells, log = {},
        probes = {}, meter = {}, travel = {}, damaging = {} }
end

local M = require("wowmock")
M.unit("player", { name = "Me", guid = "Player-1-0001", level = 60, health = 5000, max = 5000, isPlayer = true, class = "MAGE" })
M.unit("nameplate1", { name = "Mob1", guid = "Creature-0-1-1-1-1234-0001", level = 60, health = 8000, max = 8000, hostile = true })
M.unit("target", M.units.nameplate1)
local now = os.time()
local db = bigDB(now)
local before = size(db)
WhatTheDamageDB = db
print(string.format("DB: %d sample keys, %d with %d peers; saved size ~%.1f MB", KEYS, KEYS / 2, PEERS, before / 1e6))

local t0 = os.clock()
local ns = M.loadAddon("WhatTheDamage", "WhatTheDamage")
M.boot("WhatTheDamage")
print(string.format("load + migrate + seed: %.0f ms", ms(t0)))
WhatTheDamageDB.profile.devMode = true

-- pruning runs as queued jobs after login: let them finish, track the worst single frame
t0 = os.clock()
local worst = 0
for _ = 1, 2000 do
    local f0 = os.clock()
    M.advance(1 / 30 + 1e-6)
    worst = math.max(worst, ms(f0))
    if ns.Util.QueueLength() == 0 then break end
end
local after = size(WhatTheDamageDB)
local n = 0
for _ in pairs(WhatTheDamageDB.samples) do n = n + 1 end
for _, l in ipairs(WhatTheDamageDB.log) do if l:find("prune") then print("  " .. l) end end
print(string.format("prune: %.0f ms total, worst frame %.1f ms -> %d keys, ~%.1f MB", ms(t0), worst, n, after / 1e6))
check(worst < 16, "prune never takes a whole frame")
check(after < 10e6, "saved size stays under 10 MB (every key full, 5 sharers: worst case)")
check(n <= (ns.Prune and ns.Prune.MAX_KEYS or math.huge), "key count capped")

-- shown when opened: one page, not every key
local Explorer = ns.Explorer
t0 = os.clock()
local rows = Explorer:Rows("melee", nil, nil, nil)
print(string.format("Explorer:Rows (mob melee): %d rows %.0f ms", #rows, ms(t0)))

-- sharing: build + encode our payload, decode + merge a full one from a peer
local Share = ns.Share
t0 = os.clock()
local payload, count = Share:Build()
local tb = ms(t0)
local parts = Share:Chunks(payload)
local encWorst, decWorst, bytes, merged = 0, 0, 0, 0
for i, part in ipairs(parts) do
    t0 = os.clock()
    local msg = Share:Encode(part)
    encWorst = math.max(encWorst, ms(t0))
    bytes = bytes + #msg
    t0 = os.clock()
    local decoded = Share:Decode(msg)
    Share:Merge(decoded, "Stranger-Newname")
    decWorst = math.max(decWorst, ms(t0))
    merged = merged + i * 0
end
print(string.format("Share: build %d keys %.0f ms; %d parts, worst encode %.1f ms, worst decode+merge %.1f ms, %d KB",
    count, tb, #parts, encWorst, decWorst, math.floor(bytes / 1024)))
check(encWorst < 30 and decWorst < 30, "one share part fits in a couple of frames")

-- in combat: the 0.15 s overlay tick with a cast going. Time and garbage per Predict.
M.setCombat(true)
M.startCast("player", 133, "Fireball", 3.0)
M.startCast("nameplate1", 9613, "Shadow Bolt", 2.0, "player")
M.advance(0.5)
collectgarbage("collect"); collectgarbage("stop")
local kb0 = collectgarbage("count")
t0 = os.clock()
local N = 2000
for _ = 1, N do ns.Estimator:Recycle(); ns.Estimator:Predict("player"); ns.Estimator:Predict("target") end
local per = ms(t0) / N
local garbage = (collectgarbage("count") - kb0) / N
collectgarbage("restart")
print(string.format("Predict player+target: %.3f ms, %.2f KB garbage per tick", per, garbage))
check(per < 1, "predict under 1 ms per tick")

-- log: a long session must not grow the saved log past its cap
for i = 1, 20000 do ns.Log:Info("stress", "line", i) end
print(string.format("log lines kept: %d", #WhatTheDamageDB.log))
check(#WhatTheDamageDB.log <= 3500, "log capped (release build, devMode on: 3000)")
ns.devInstall = true; ns.db.logLines = 5000
for i = 1, 20000 do ns.Log:Info("stress", "line", i) end
check(#WhatTheDamageDB.log <= 5900, "developer install: log capped at its setting")
ns.devInstall = nil

for _, e in ipairs(M.errors) do print("  ERROR: " .. e) end
check(#M.errors == 0, "no Lua errors")
print(failures == 0 and "STRESS OK" or (failures .. " STRESS FAILURES"))
os.exit(failures == 0 and 0 or 1)
