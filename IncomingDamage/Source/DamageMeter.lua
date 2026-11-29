-- DamageMeter: reads Blizzard's C_DamageMeter per-spell breakdown after combat, for
-- damage TAKEN (incoming learning) and damage DONE (our outgoing spells).
-- This is the sanctioned data source on Midnight/Forever (Details uses it). For now it dumps
-- fields + secrecy so the learner can be designed around real data, and saves readable totals.
local _, ns = ...

local function dumpTable(prefix, t, depth)
    depth = depth or 0
    if type(t) ~= "table" or depth > 1 then return end
    for k, v in pairs(t) do
        if type(v) == "table" and not ns.Secret.Is(v) then
            ns.Log:Info("meter", prefix .. "." .. tostring(k) .. " = {table}")
            dumpTable(prefix .. "." .. tostring(k), v, depth + 1)
        else
            ns.Log:Info("meter", prefix .. "." .. tostring(k) .. " =", v)
        end
    end
end

local function enumKeys(e)
    if type(e) ~= "table" then return "nil" end
    local out = {}
    for k, v in pairs(e) do out[#out + 1] = k .. "=" .. tostring(v) end
    table.sort(out)
    return table.concat(out, " ")
end

ns.DamageMeter = { doneIDs = {} }

local MELEE_SPELL = 6603 -- "Attack"
local ASSUMED_SWING = 2.0  -- mob swing speed is secret in combat; 2.0s is the common default
local READ_DELAY = 5       -- meter totals lag behind combat end (1.5s read got 148, later 507)

--- Learn from one damage-taken entry (one entry per spell+source mob). Confirmed fields (71139):
--- spellID, totalAmount, amountPerSecond, combatSpellDetails = { unitName, classification, amount, ... }.
--- No hit counts. total / amountPerSecond = that source's ACTIVE time (first..last hit), e.g.
--- 144 @ 57.78/s = 2.5s -> 2 swings; 62 @ 3100/s = 0.02s -> 1 swing. GetSessionDurationSeconds is
--- useless (0-2s) and whole-fight length overcounts swings (mobs idle, die, get CC'd).
--- Mob names are secret in instance combat, so melee is stored under two keys:
---   melee:name:<mob>               (browsing / open world)
---   melee:zone:<zone>:<class>      (usable in instance combat: zone + classification readable)
--- Every non-melee spell seen here is remembered as "damaging" (lets Dots tell real DoTs from
--- harmless debuffs like Infected Wound).
local function learnTaken(sp, fightDuration)
    local S = ns.Secret
    local id = S.Num(sp.spellID)
    local d = sp.combatSpellDetails
    if not id or type(d) ~= "table" or S.Is(d) then return end
    local name = S.Str(d.unitName)
    local amount = S.Num(d.amount) or S.Num(sp.totalAmount)
    if not amount or amount <= 0 then return end
    local class = S.Str(d.classification) or "normal"

    if id ~= MELEE_SPELL then
        ns.store.damaging[id] = true
        local agg = ns.DamageMeter.castAgg
        if agg then
            agg.total = agg.total + amount
            if name and name ~= "" then agg.byName[name] = (agg.byName[name] or 0) + amount end
        end
    end
    if not name or name == "" then return end

    if id == MELEE_SPELL then
        -- Hit count is unknown. total/amountPerSecond = active time, BUT amountPerSecond is
        -- total / METER session length, which is sometimes bogus (12s fight reported as 314s).
        --  * active time plausible (<= our fight +20%): trust it -> hits by time
        --    (log: 144 @ 57.78/s = 2.5s -> 2 hits of 72; 296 in 6.9s -> 4 hits of 74)
        --  * bogus: fewer of (time capped by fight, total / prior hit) = bigger hits = safer warning
        local aps = S.Num(sp.amountPerSecond)
        local active = (aps and aps > 0) and (amount / aps) or nil
        local plausible = active and (not fightDuration or active <= fightDuration * 1.2)
        local hits
        if plausible then
            hits = math.floor(active / ASSUMED_SWING + 0.5) + 1
        else
            local capped = fightDuration or ASSUMED_SWING
            local byTime = math.floor(capped / ASSUMED_SWING + 0.5) + 1
            local prior = ns.Priors:Estimate("melee", UnitLevel("player"), class)
            hits = math.min(byTime, math.max(1, math.floor(amount / prior + 0.5)))
        end
        local perHit = amount / hits
        local meta = { name = "Melee", kind = "melee", srcName = name, classification = class }
        ns.Samples:Add("melee:name:" .. name, perHit, 1, meta)
        ns.Samples:Add(ns.Samples:ZoneMeleeKey(class), perHit, 1, meta)
        ns.Log:Info("learn", "melee", name, class, "perHit=" .. math.floor(perHit + 0.5),
            "total=" .. amount, string.format("active=%s hits=%d %s", tostring(active and math.floor(active * 10) / 10), hits,
                plausible and "(by time)" or "(meter time bogus, conservative)"))
    elseif fightDuration and fightDuration >= 3 then
        local key = "rate:name:" .. name .. ":" .. id
        ns.Samples:Add(key, amount / fightDuration, 1, { name = name, kind = "rate", srcName = name, classification = class })
        ns.Log:Info("learn", key, "dps=" .. math.floor(amount / fightDuration + 0.5))
    end
end

--- Our own damage: meter total per spell / how many times we landed it this fight = per cast.
--- Our healing: meter HealingDone total per spell / our casts of it = healing per cast.
local function learnHeal(sp)
    local S = ns.Secret
    local id, amount = S.Num(sp.spellID), S.Num(sp.totalAmount)
    if not id or not amount or amount <= 0 or not ns.Priors:OwnHot(id) then return end
    local casts = ns.Casts:OwnCount(id)
    if casts <= 0 then return end
    local info = C_Spell.GetSpellInfo(id)
    ns.Samples:Add("myheal:" .. id, amount / casts, 1, { name = info and info.name, kind = "myheal" })
    ns.Log:Info("learn", "myheal:" .. id, info and info.name or "?", "perCast=" .. math.floor(amount / casts + 0.5),
        "total=" .. amount, "casts=" .. casts)
end

local function learnDone(sp)
    local S = ns.Secret
    local id, amount = S.Num(sp.spellID), S.Num(sp.totalAmount)
    if not id or id == MELEE_SPELL or not amount or amount <= 0 then return end
    local casts = ns.Casts:OwnCount(id)
    if casts <= 0 then return end
    local info = C_Spell.GetSpellInfo(id)
    -- Ranks: each rank has its own spell ID. If we also cast OTHER ranks of this spell this fight
    -- (e.g. downranked Frostbolt) and the meter only lists this ID, it may have merged the ranks:
    -- total / casts would blend two ranks into one wrong value, so skip learning this spell.
    if info and info.name and ns.Casts:OwnOtherRanks(id, info.name) and not ns.DamageMeter.doneIDs[id .. ":solo"] then
        ns.Log:Info("learn", "my:" .. id, info.name, "skipped: several ranks cast this fight, meter can't split them")
        return
    end
    ns.Samples:Add("my:" .. id, amount / casts, 1, { name = info and info.name, kind = "mycast" })
    ns.Log:Info("learn", "my:" .. id, info and info.name or "?", "perCast=" .. math.floor(amount / casts + 0.5),
        "total=" .. amount, "casts=" .. casts)
end

--- Which of our spells the meter listed separately this read (so ranks it splits are fine).
local function noteDoneIDs(spells)
    local ids = {}
    local byName = {}
    for _, sp in ipairs(spells) do
        local id = ns.Secret.Num(sp.spellID)
        local info = id and C_Spell.GetSpellInfo(id)
        if info and info.name then byName[info.name] = (byName[info.name] or 0) + 1 end
        if id then ids[id] = info and info.name or true end
    end
    -- a rank is "solo" when the meter listed several IDs for its name, i.e. it splits ranks
    -- (collect first: adding keys to `ids` while iterating it with pairs() is undefined in Lua)
    local solo = {}
    for id, name in pairs(ids) do
        if type(name) == "string" and byName[name] > 1 then solo[#solo + 1] = id .. ":solo" end
    end
    for _, k in ipairs(solo) do ids[k] = true end
    ns.DamageMeter.doneIDs = ids
end

local function readType(typeName, sessionType, learn, fightDuration)
    local dmType = Enum.DamageMeterType and Enum.DamageMeterType[typeName]
    if not dmType then
        ns.Log:Warn("meter", "no Enum.DamageMeterType." .. typeName)
        return nil
    end
    local ok, src = pcall(C_DamageMeter.GetCombatSessionSourceFromType, sessionType, dmType, UnitGUID("player"))
    if not ok or type(src) ~= "table" then
        ns.Log:Warn("meter", typeName, "GetCombatSessionSourceFromType failed:", src)
        return nil
    end
    local spells = src.combatSpells or {}
    if typeName == "DamageDone" then noteDoneIDs(spells) end
    local meterDuration
    if C_DamageMeter.GetSessionDurationSeconds then
        meterDuration = ns.Secret.Num(C_DamageMeter.GetSessionDurationSeconds(sessionType))
    end
    ns.Log:Info("meter", typeName, "total=", src.totalAmount, "spells=", #spells,
        "meterDuration=", meterDuration, "ourFight=", fightDuration)
    local saved = {}
    for i, sp in ipairs(spells) do
        local id = ns.Secret.Num(sp.spellID)
        local info = id and C_Spell.GetSpellInfo(id)
        ns.Log:Info("meter", typeName, "#" .. i, info and info.name or "?", "id=", sp.spellID,
            "total=", sp.totalAmount, "from=", sp.creatureName)
        if i == 1 and ns.db.debug then dumpTable(typeName .. ".spell1", sp) end
        -- learning (sample writes, logging) runs in the background queue, a few entries per frame
        if learn then ns.Util.Queue(function() learn(sp, fightDuration) end) end
        saved[#saved + 1] = { id = id, total = ns.Secret.Num(sp.totalAmount), from = ns.Secret.Str(sp.creatureName) }
    end
    return saved
end

--- After all DamageTaken entries are learned: non-melee damage / enemy casts landed on us.
--- Includes enemy DoT ticks too (can't separate them), so it errs high (a safer warning).
local function learnEnemyCasts(agg)
    local count, byName = ns.Casts:EnemyCounts()
    if count == 0 or agg.total <= 0 then return end
    for name, n in pairs(byName) do
        local dmg = agg.byName[name]
        if dmg and dmg > 0 then
            ns.Samples:Add("cast:name:" .. name, dmg / n, 1, { name = "Enemy cast", kind = "enemycast", srcName = name })
            ns.Log:Info("learn", "cast:name:" .. name, "perCast=" .. math.floor(dmg / n + 0.5), "casts=" .. n)
        end
    end
    local zoneKey = "cast:zone:" .. tostring(GetRealZoneText() or "?")
    ns.Samples:Add(zoneKey, agg.total / count, 1, { name = "Enemy cast", kind = "enemycast" })
    ns.Log:Info("learn", zoneKey, "perCast=" .. math.floor(agg.total / count + 0.5), "casts=" .. count, "dmg=" .. agg.total)
end

local function read(fightDuration)
    if not C_DamageMeter then
        ns.Log:Warn("meter", "C_DamageMeter not available")
        return
    end
    local sessionEnum = Enum.DamageMeterSessionType
    ns.Log:Info("meter", "SessionType enum:", enumKeys(sessionEnum))
    local sessionType = sessionEnum and (sessionEnum.Current or sessionEnum.Last or 1) or 1
    local entry = {
        t = time(), zone = GetRealZoneText(),
        version = ns.version, build = ns.build,
        taken = (function()
            -- aggregate is filled by the queued learnTaken jobs, consumed by a job queued after them
            local agg = { total = 0, byName = {} }
            ns.Util.Queue(function() ns.DamageMeter.castAgg = agg end)
            local r = readType("DamageTaken", sessionType, learnTaken, fightDuration)
            ns.Util.Queue(function()
                ns.DamageMeter.castAgg = nil
                if fightDuration then learnEnemyCasts(agg) end
            end)
            return r
        end)(),
        done = readType("DamageDone", sessionType, learnDone, fightDuration),
        healed = readType("HealingDone", sessionType, learnHeal, fightDuration),
    }
    -- reset own cast counts only after the queued learnDone jobs have used them
    if fightDuration then ns.Util.Queue(function() ns.Casts:ResetOwnCounts() end) end
    local log = ns.store.meter
    log[#log + 1] = entry
    while #log > 30 do table.remove(log, 1) end
end

local combatStart
local readToken = 0 -- only the newest scheduled read runs (no double-learning one session)
ns:On("PLAYER_REGEN_DISABLED", function()
    combatStart = GetTime()
    readToken = readToken + 1 -- new pull: cancel a pending read of the previous session
end)
ns:On("PLAYER_REGEN_ENABLED", function()
    local fight = combatStart and (GetTime() - combatStart) or nil
    combatStart = nil
    readToken = readToken + 1
    local mine = readToken
    C_Timer.After(READ_DELAY, function()
        if mine ~= readToken or InCombatLockdown() then return end
        ns.Util.Queue(function()
            -- the queue pauses in combat: if another pull started meanwhile, "Current" is a different fight
            if mine ~= readToken then return end
            read(fight)
        end)
    end)
end)

ns.DamageMeter.Read = read
