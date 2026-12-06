-- Prune: keeps the saved data at a size WoW loads quickly, however many years and players it covers.
-- Runs once per session after login, as background jobs (a slice of keys per job, never in combat):
--   * shared copies older than PEER_MAX_AGE: their blend weight halves every 14 days, so by then it is ~0
--   * entries, enemy players and NPC spell lists not seen for `keepDays` (setting; 0 = keep forever)
--   * past MAX_KEYS sample entries: the least recently seen go first (no sort: a histogram by day)
-- Entries without a timestamp (learned before it was stored, starter data) get "now": a full grace period.
local _, ns = ...

local Prune = {}
ns.Prune = Prune

Prune.MAX_KEYS = 5000
Prune.MAX_NPCS = 4000
Prune.PEER_MAX_AGE = 180 * 86400
local SLICE = 250 -- keys per job (the queue runs a few jobs per frame)
local DAY = 86400

local function keys(t)
    local list = {}
    for k in pairs(t) do list[#list + 1] = k end
    return list
end

--- run `fn(key)` over a snapshot of the keys, SLICE per queued job, then `done()`
local function sliced(list, fn, done)
    local i = 1
    local function job()
        local last = math.min(#list, i + SLICE - 1)
        for j = i, last do fn(list[j]) end
        i = last + 1
        if i <= #list then ns.Util.Queue(job) elseif done then done() end
    end
    ns.Util.Queue(job)
end

--- newest timestamp an entry has: our own learning or the newest shared copy
local function lastSeen(e)
    local t = e.lastSeen or 0
    if e.peers then for _, p in pairs(e.peers) do if p.t and p.t > t then t = p.t end end end
    return t
end

--- drop entries until at most `max` remain, oldest first. `age(k)` = seconds since seen.
local function cap(t, max, age)
    local list = keys(t)
    if #list <= max then return 0 end
    local buckets, ages = {}, {}
    for i, k in ipairs(list) do
        local d = math.floor(age(k) / DAY)
        ages[i] = d
        buckets[d] = (buckets[d] or 0) + 1
    end
    local days = keys(buckets)
    table.sort(days) -- distinct days only: a few hundred at most
    local kept, cutoff = 0, nil
    for _, d in ipairs(days) do
        if kept + buckets[d] > max then cutoff = d; break end
        kept = kept + buckets[d]
    end
    local removed = 0
    for i, k in ipairs(list) do
        if ages[i] >= cutoff then t[k] = nil; removed = removed + 1 end
    end
    return removed
end

function Prune:Run(done)
    local store, now = ns.store, time()
    local keep = (ns.db.keepDays or 0) * DAY
    local stats = { keys = 0, peers = 0, players = 0, npcs = 0, capped = 0 }
    local samples = store.samples
    local starter = ns.Samples.STARTER

    local function sample(key)
        local e = samples[key]
        if not e then return end
        if e.peers then
            for who, p in pairs(e.peers) do
                if who ~= starter and p.t and now - p.t > Prune.PEER_MAX_AGE then
                    e.peers[who] = nil
                    stats.peers = stats.peers + 1
                end
            end
            if not next(e.peers) then e.peers = nil end
        end
        local seen = lastSeen(e)
        if seen == 0 then e.lastSeen = now; return end
        if keep > 0 and now - seen > keep then
            samples[key] = nil
            stats.keys = stats.keys + 1
        end
    end

    -- each step its own queued job (together they took a whole frame, stress test)
    local function finish3()
        local npcSeen = store.npcSeen
        stats.npcs = stats.npcs + cap(store.npcSpells, Prune.MAX_NPCS, function(k) return now - (npcSeen[k] or now) end)
        for name in pairs(npcSeen) do if not store.npcSpells[name] then npcSeen[name] = nil end end
        ns.Samples:ClearCache()
        store.lastPrune = now
        ns.Log:Info("prune", "dropped keys=" .. stats.keys, "capped=" .. stats.capped, "peerCopies=" .. stats.peers,
            "players=" .. stats.players, "npcs=" .. stats.npcs)
        if done then done(stats) end
    end
    local function finish2()
        -- enemy players / NPC spell lists: same age rule
        for _, which in ipairs({ "players", "allies" }) do
            local list = store[which] or {}
            for name, p in pairs(list) do
                if not p.seen then p.seen = now
                elseif keep > 0 and now - p.seen > keep then list[name] = nil; stats.players = stats.players + 1 end
            end
        end
        local npcSeen = store.npcSeen
        for name in pairs(store.npcSpells) do
            if not npcSeen[name] then npcSeen[name] = now
            elseif keep > 0 and now - npcSeen[name] > keep then
                store.npcSpells[name], npcSeen[name] = nil, nil
                stats.npcs = stats.npcs + 1
            end
        end
        ns.Util.Queue(finish3)
    end
    local function finish()
        stats.capped = cap(samples, Prune.MAX_KEYS, function(k) return now - lastSeen(samples[k]) end)
        ns.Util.Queue(finish2)
    end

    sliced(keys(samples), sample, finish)
end

ns:On("ID_LOGIN", function() Prune:Run() end)
