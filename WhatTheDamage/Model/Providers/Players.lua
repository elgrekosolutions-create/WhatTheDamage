-- Provider: other PLAYERS' next hit, drawn on whoever they target.
--   allies  -> their next hit on the mob they target (our target bar / that mob's nameplate)
--   enemies -> an enemy player's next hit on us or the groupmate they target (player / party / raid frames)
-- Their casts are barely reported in instances (5-20 per fight), so this is not a cast in progress: it is
-- what ONE cast of their main damage ability does (goal = per cast), from what we learned about them
-- (counted per cast, else the model for that ability: tooltip + their spell power / weapon hit).
-- A cast we DO see in progress is drawn by the casts provider instead (that unit is skipped here).
local _, ns = ...

local Players = {}
ns.PlayerHits = Players

local CACHE_SECS = 20
local cache = {} -- [kind .. name] = { t, amount, label, interval } (amount false = nothing known)

-- Sample keys per person: [prefix .. name .. ":"] = { {id, key}, ... }. Scanning every sample per lookup
-- cost 9-18 ms in combat every ~5 s (4 groupmates on 20 s caches, log 12-06): built once instead, and
-- rebuilt only after a fight's data is learned (or lazily when missing).
local PREFIXES = { "allyfight:", "allycast:", "ally:", "plrfight:", "plr:", "rate:name:" }
local index
local function indexKey(key)
    for _, p in ipairs(PREFIXES) do
        if key:sub(1, #p) == p then
            local who, id = key:sub(#p + 1):match("^(.-):(%d+)")
            if who then
                local k = p .. who .. ":"
                local list = index[k] or {}
                index[k] = list
                list[#list + 1] = { tonumber(id), key }
            end
            return
        end
    end
end
local function buildIndex()
    index = {}
    for key, e in pairs(ns.store.samples) do
        if type(e) == "table" then indexKey(key) end
    end
end
-- the same, 1000 keys per queued job (after a prune / shared-data merge: no hitch at login)
local building = false
local pendingNew -- the index being built (keys created meanwhile go straight into it)
local function buildIndexSliced()
    if building then return end
    building = true
    local list = {}
    for key in pairs(ns.store.samples) do list[#list + 1] = key end
    local new, i = {}, 1
    pendingNew = new
    local function job()
        local saved = index
        index = new
        for j = i, math.min(#list, i + 999) do
            if type(ns.store.samples[list[j]]) == "table" then indexKey(list[j]) end
        end
        index = saved
        i = i + 1000
        if i <= #list then ns.Util.Queue(job) else index, building, pendingNew = new, false, nil; wipe(cache) end
    end
    ns.Util.Queue(job)
end
--- A sample key was created (Samples:Add): add it to the index if one is built.
function Players.NoteKey(key)
    if index then indexKey(key)
    elseif pendingNew then index = pendingNew; indexKey(key); index = nil end
end
--- Bulk change (shared data merged, prune): rebuild lazily.
function Players.Reindex()
    if building then return end -- the running rebuild reads the store as it is now (dropped keys are skipped)
    index = nil; wipe(cache)
    buildIndexSliced() -- out of combat, in slices; lookups wait for it (never a full scan in a redraw)
end

local function each(prefixes, fn)
    if not index then
        if building then return false end -- being rebuilt: nothing yet (and not cached)
        buildIndex()
    end
    for _, p in ipairs(prefixes) do
        for _, it in ipairs(index[p] or {}) do
            local e = ns.store.samples[it[2]]
            if type(e) == "table" and (e.n or 0) > 0 then fn(it[1], it[2], e, p) end
        end
    end
end

--- Main damage ability of a person: the one with the biggest learned damage (per fight > per second),
--- and what one cast of it does. `kind` = "ally" | "enemy".
function Players:Next(kind, name, class, level)
    if not name then return nil end
    local ck = kind .. ":" .. name
    local c = cache[ck]
    local now = GetTime()
    if c and now - c.t < CACHE_SECS then return c.amount or nil, c.label, c.interval end
    if not index and building then return nil end -- index being rebuilt: ask again later (not cached)
    local src = { name = name, class = class, level = level }
    local score = {} -- [id] = { fight = mean total, rate = mean /s, cast = learned per cast }
    local function slot(id) score[id] = score[id] or {}; return score[id] end
    local mean = function(key) return (ns.Samples:Mean(key, ns.db.sampleWindow)) end
    if kind == "ally" then
        each({ "allyfight:" .. name .. ":" }, function(id, key) slot(id).fight = mean(key) end)
        each({ "ally:" .. name .. ":" }, function(id, key) slot(id).rate = mean(key) end)
        each({ "allycast:" .. name .. ":" }, function(id, key) slot(id).cast = mean(key) end)
    else
        local pk = ns.Units:PlayerKey(name)
        local fights = { "plrfight:" .. pk .. ":" }
        local casts = { "plr:" .. pk .. ":" }
        if pk ~= name then fights[2] = "plrfight:" .. name .. ":"; casts[2] = "plr:" .. name .. ":" end
        each(fights, function(id, key) slot(id).fight = slot(id).fight or mean(key) end)
        each(casts, function(id, key) slot(id).cast = slot(id).cast or mean(key) end)
        each({ "rate:name:" .. name .. ":", "rate:name:" .. (name:gsub("-", " ")) .. ":" },
            function(id, key) slot(id).rate = slot(id).rate or mean(key) end)
    end
    -- order: biggest per-fight total, then biggest per second, then biggest per cast
    local best, bestRank
    for id, s in pairs(score) do
        local rank = (s.fight and 3e6 + s.fight) or (s.rate and 2e6 + s.rate * 10) or (s.cast and 1e6 + s.cast) or 0
        local amount = s.cast
        if not amount then
            if kind == "ally" then amount = ns.EnemyPower:AllyEstimate(id, name)
            else
                local total = ns.EnemyPower:Estimate(id, src)
                amount = total and total * ns.Mitigation:DefenseAdjust(
                    { school = ns.Priors:SchoolOf(id), resist = 0, armor = 0 }, level)
            end
        end
        local r = ns.EnemyPower:Rank(id)
        local heal = (r and r.kind == "h") or false
        if amount and amount > 0 and not heal and (not bestRank or rank > bestRank) then
            best, bestRank = { id = id, amount = amount }, rank
        end
    end
    if not best then
        cache[ck] = { t = now, amount = false }
        return nil
    end
    local info = C_Spell.GetSpellInfo(best.id)
    local label = (name:match("^([^%- ]+)") or name) .. ": " .. (info and info.name or "hit")
    cache[ck] = { t = now, amount = best.amount, label = label, interval = ns.EnemyPower.CastInterval(best.id) }
    return best.amount, label, cache[ck].interval
end

-- new data after each fight (new keys reach the index through NoteKey)
ns:On("PLAYER_REGEN_ENABLED", function() wipe(cache) end)

local function groupUnits()
    local n = GetNumGroupMembers and GetNumGroupMembers() or 0
    if n == 0 then return {} end
    local out = {}
    if IsInRaid() then
        for i = 1, n do out[#out + 1] = "raid" .. i end
    else
        for i = 1, math.min(4, n) do out[#out + 1] = "party" .. i end
    end
    return out
end

--- Is `a` the same unit as `b`? UnitIsUnit, else (secret in instances/BGs) their nameplate frames.
local function same(a, b)
    local v = ns.Secret.Bool(UnitIsUnit(a, b))
    if v ~= nil then return v end
    local pa, pb = ns.Units:PlateOf(a), ns.Units:PlateOf(b)
    return pa ~= nil and pa == pb
end

local function isMob(unit)
    return unit == "target" or unit:find("^nameplate%d") ~= nil
end

local function isGroupVictim(unit)
    return unit == "player" or unit:find("^party%d$") ~= nil or unit:find("^raid%d+$") ~= nil
end

ns.Estimator:Register({
    name = "players",
    Collect = function(_, unit, ctx, out)
        local S = ns.Secret
        local casting = ns.Casts:Active()
        if isMob(unit) and ns.db.showAllyHits then
            if unit ~= "target" and ns.Units:PlateIsTarget(unit) ~= false then return end -- target overlay draws it
            if S.Bool(UnitCanAttack("player", unit)) == false then return end
            for _, g in ipairs(groupUnits()) do
                local name = ns.Util.FullName(g)
                if name and ns.Show(ns.Units:SourceRow(g), "casts")
                    and not casting[g] and UnitExists(g .. "target") and S.Bool(UnitIsUnit(g, "player")) ~= true
                    and same(g .. "target", unit) then
                    local _, class = UnitClass(g)
                    local amount, label, interval = Players:Next("ally", name, S.Str(class), S.Num(UnitLevel(g)))
                    if amount then
                        amount = amount * ns.Mitigation:Factor(unit)
                        local r, g2, b, a = ns.Colors:ForCast({ friendly = true, unit = g, src = { class = S.Str(class) } })
                        ns.Estimator:Segment(out, amount, 0.5, "outgoing", label, r, g2, b, a, nil, amount / (interval or 1.5))
                    end
                end
            end
        elseif isGroupVictim(unit) and ns.Show("enemies", "casts") then
            for _, np in ipairs(ns.Units:AttackerUnits()) do
                if not casting[np] and S.Bool(UnitIsPlayer(np)) == true and S.Bool(UnitCanAttack("player", np)) == true
                    and S.Bool(UnitIsUnit(np .. "target", unit)) == true
                    and (ns.db.enemyHitsAll or same(np, "target") or same(np, "focus")) then
                    local d = ns.Units:Describe(np)
                    local name = ns.Util.FullName(np) or d.name
                    local amount, label, interval = Players:Next("enemy", name, d.class, d.level)
                    if amount then
                        if unit == "player" then amount = amount * ctx.factor end
                        local r, g, b, a = ns.Colors:ForCast({ friendly = false, unit = np, src = { class = d.class, isPlayer = true } })
                        ns.Estimator:Segment(out, amount, 0.5, "cast", label, r, g, b, a, nil, amount / (interval or 1.5))
                    end
                end
            end
        end
    end,
})
