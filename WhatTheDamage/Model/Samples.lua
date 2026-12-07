-- Samples: learned damage store (WhatTheDamageDB.samples), keyed by source+ability.
-- Keys:  "my:<spellID>" (our own outgoing)  "npc:<npcID>:<spellID>"  "cls:<CLASS>:<spellID>"  "spell:<spellID>"  "dot:<spellID>"
--        "melee:npc:<npcID>"  — generalized so ally-targeted data can share the same store later.
local _, ns = ...

local Samples = {}
ns.Samples = Samples

local RING = 50  -- stored per key; sampleWindow (<= RING) is used for the mean
Samples.RING = RING

-- Mean cache: samples only change when we learn (after combat), so in combat every lookup is a
-- table hit instead of copy+sort. Invalidated per key on Add/AddNoDamage, fully on Reset/window change.
local meanCache = {}   -- [key] = { mean, n, window }

-- Own values are kept per spec: "my:133" is stored as "my:133@<spec token>" (Track/Spec.lua). Reads use the
-- spec's entry once it has data, else the plain key (learned before specs were tracked, or in no known spec).
local function isOwn(key)
    return key:find("^my") ~= nil or key:find("^tick:") ~= nil
end
Samples.IsOwn = isOwn

--- The key to write `key` to now (own keys: this spec's).
function Samples:WriteKey(key)
    if key and not key:find("@", 1, true) and isOwn(key) then
        local t = ns.Spec and ns.Spec:Token()
        if t then return key .. "@" .. t end
    end
    return key
end

--- The key to read `key` from now: this spec's entry when it has data, else the plain one.
function Samples:ReadKey(key)
    local w = self:WriteKey(key)
    if w ~= key then
        local e = ns.store.samples[w]
        if e and e.n > 0 then return w end
    end
    return key
end

--- Entry for `key` as reads see it (spec-aware for own keys).
function Samples:Get(key)
    return key and ns.store.samples[self:ReadKey(key)]
end

function Samples:Key(kind, spellID, src, friendly)
    if kind == "dot" then return spellID and ("dot:" .. spellID) end
    if kind == "melee" then return self:MeleeKey(src) end
    if not spellID then return nil end
    if friendly and src and src.guid and src.guid == ns.Secret.Str(UnitGUID("player")) then
        return "my:" .. spellID
    end
    if src and src.npcID then return "npc:" .. src.npcID .. ":" .. spellID end
    if src and src.isPlayer and src.class then return "cls:" .. src.class .. ":" .. spellID end
    return "spell:" .. spellID
end

--- Melee DPS key. npcID when readable; otherwise the mob name, because C_DamageMeter only
--- identifies sources by name (combatSpellDetails.unitName). Spells are always keyed by ID.
function Samples:MeleeKey(src)
    -- name first: that is what the meter learns under, so lookups must match it
    if src and src.name then return "melee:name:" .. src.name end
    if src and src.npcID then return "melee:npc:" .. src.npcID end
    return nil
end

--- Melee per-hit key usable in instance combat (mob names/GUIDs are secret there,
--- but zone and classification are readable).
function Samples:ZoneMeleeKey(classification)
    return "melee:zone:" .. tostring(GetRealZoneText() or "?") .. ":" .. tostring(classification or "normal")
end

--- First key in `keys` that has samples (nil-safe like ExpectedFirst).
function Samples:FirstWithData(keys)
    for i = 1, table.maxn(keys) do
        local key = keys[i]
        local e = self:Get(key)
        if e and e.n > 0 then return key, e end
    end
end

--- Like Expected(), but tries several keys in order and uses the first that has samples.
function Samples:ExpectedFirst(keys, prior)
    -- NOT ipairs: keys may contain nils (e.g. the name key when the name is secret in combat),
    -- and ipairs would stop there and never reach the zone key behind it
    for i = 1, table.maxn(keys) do
        local key = keys[i]
        local e = self:Get(key)
        if e and e.n > 0 then return self:Expected(key, prior) end
    end
    return prior, 0
end

--- Record one observed hit. amount = HP lost, factor = Mitigation factor at the time.
--- Data generation: bumped on every change, so UI caches know when to rebuild (Explorer rows).
Samples.gen = 0

function Samples:Add(key, amount, factor, meta)
    if not key or not amount or amount <= 0 then return end
    Samples.gen = Samples.gen + 1
    key = self:WriteKey(key)
    local store = ns.store.samples
    local e = store[key]
    if not e then
        e = { n = 0, ring = {}, idx = 0, landed = 0, noDamage = 0 }
        store[key] = e
        if ns.PlayerHits then ns.PlayerHits.NoteKey(key) end -- its per-person key index
    end
    if key:find("^my") or key:find("^armor:grp:") or key:find("^tick:") then
        -- our own data: remember which character learned it (the store is account-wide)
        local who = ns.Util.FullName("player")
        local _, cls = UnitClass("player")
        e.char, e.charClass = who or e.char, ns.Secret.Str(cls) or e.charClass
        if ns.Spec and ns.Spec:Name() then e.spec, e.role = ns.Spec:Name(), ns.Spec:Role() end
    end
    if meta then
        e.name = meta.name or e.name
        e.icon = meta.icon or e.icon
        e.src = meta.srcName or e.src
        e.level = meta.level or e.level
        e.kind = meta.kind or e.kind
        e.classification = meta.classification or e.classification
        e.player = meta.player or e.player -- source is a player (meter isMob=false): never shipped in the seed
        e.pet = meta.pet or e.pet -- done by the source's pet (meter isPet)
        e.zone = meta.zone or e.zone
        e.plevel = meta.plevel or e.plevel
        e.form = meta.form or e.form
        e.school = meta.school or e.school
        if meta.resist then e.resist = e.resist and math.floor(e.resist * 0.8 + meta.resist * 0.2 + 0.5) or meta.resist end
        -- armor at learning time, smoothed (gear changes slowly); lets other players' data be re-scaled
        if meta.armor then e.armor = e.armor and math.floor(e.armor * 0.8 + meta.armor * 0.2 + 0.5) or meta.armor end
    end
    -- Outlier guard: once a key has data, reject values far from its median (a crit-heavy fight,
    -- a mixed-up rank, a mob that barely got a swing in). Three rejections in a row in the same
    -- direction = real change (new gear/level/rank) -> accept and move on.
    -- first value we learn ourselves: the ring so far held starter / shared data. Keep that as a
    -- "peer" (blended in, see ComputeMean) and start a ring that is only ours.
    if not e.own and (e.seeded or e.shared) then
        if e.seeded and e.n > 0 then
            e.peers = e.peers or {}
            e.peers[Samples.STARTER] = { r = { unpack(e.ring, 1, math.min(e.n, RING)) } }
        end
        e.n, e.idx, e.ring, e.seeded, e.median = 0, 0, {}, nil, nil
    end
    local value = amount / (factor or 1)
    -- whole-fight totals vary with the fight's length (12 s vs 86 s): never outliers (Dimmer-Man's totals of
    -- 787 and 6838 were rejected against a 2400 median, 12-04). Each slot's length is in e.secs.
    local fightTotal = key:find("^%a*fight:") ~= nil
    local verdict = fightTotal and "ok" or self:CheckOutlier(e, value)
    if verdict == "reject" then
        ns.Log:Info("learn", key, "outlier rejected", math.floor(value + 0.5),
            "median=" .. math.floor(e.median + 0.5), "streak=" .. e.rejectStreak)
        return
    end
    e.idx = (e.idx % RING) + 1
    e.ring[e.idx] = math.floor(amount / (factor or 1) + 0.5)
    e.n = e.n + 1
    e.own = true -- learned here: sharing never overwrites it, and it is what we send
    e.lastSeen = time()
    meanCache[key] = nil
end

local OUTLIER_MIN_N = 4      -- need this many samples before judging
local OUTLIER_LOW, OUTLIER_HIGH = 0.5, 2.0
local OUTLIER_STREAK = 3     -- consecutive same-direction outliers = real change

local function median(e)
    local vals = {}
    for i = 1, math.min(e.n, RING) do vals[#vals + 1] = e.ring[i] end
    return ns.Util.Median(vals)
end

--- "ok" | "reject"
function Samples:CheckOutlier(e, value)
    if e.n < OUTLIER_MIN_N then return "ok" end
    e.median = median(e) or value
    local dir = (value < e.median * OUTLIER_LOW and "low") or (value > e.median * OUTLIER_HIGH and "high") or nil
    if not dir then
        e.rejectStreak, e.rejectDir = 0, nil
        return "ok"
    end
    if e.rejectDir == dir then e.rejectStreak = (e.rejectStreak or 0) + 1 else e.rejectStreak, e.rejectDir = 1, dir end
    if e.rejectStreak >= OUTLIER_STREAK then
        e.rejectStreak, e.rejectDir = 0, nil
        return "ok"
    end
    return "reject"
end

--- Cast landed but no HP loss followed (miss/absorb/immune) — feeds P(lands).
function Samples:AddNoDamage(key)
    key = key and self:WriteKey(key)
    local e = key and ns.store.samples[key]
    if e then e.noDamage = (e.noDamage or 0) + 1; meanCache[key] = nil end
end

function Samples:AddLanded(key)
    key = key and self:WriteKey(key)
    local e = key and ns.store.samples[key]
    if e then e.landed = (e.landed or 0) + 1 end
end

--- Trimmed mean of the most recent `window` samples. Returns mean, count.

function Samples:Mean(key, window)
    key = key and self:ReadKey(key)
    local e = key and ns.store.samples[key]
    if not e or e.n == 0 then return nil, 0 end
    local c = meanCache[key]
    if c and c.window == window then return c.mean, c.n end
    local mean, n = self:ComputeMean(e, window)
    meanCache[key] = { mean = mean, n = n, window = window }
    return mean, n
end

-- Data other players shared (e.peers[sender] = { r = values, t = their last seen }):
--   * their values are averaged with weights that halve every PEER_HALF_LIFE days of age
--   * together they count as at most (window - our own count) x PEER_TRUST samples: they fill in
--     while we have little data of our own and drop out once our own data fills the window
Samples.STARTER = "(starter data)"
local PEER_TRUST = 0.5
local PEER_HALF_LIFE = 14 * 86400
local STARTER_AGE = 30 * 86400

local function peerMean(e, now)
    local sum, wsum, count = 0, 0, 0
    for who, p in pairs(e.peers) do
        local age = p.t and math.max(0, now - p.t) or STARTER_AGE
        if who == Samples.STARTER then age = STARTER_AGE end
        local w = 0.5 ^ (age / PEER_HALF_LIFE)
        for _, v in ipairs(p.r) do sum = sum + w * v; wsum = wsum + w; count = count + 1 end
    end
    if wsum <= 0 then return nil, 0 end
    return sum / wsum, count
end

function Samples:ComputeMean(e, window)
    window = window or RING
    local own = e.own or not (e.seeded or e.shared) -- old entries carry no flag: ours unless marked
    local mean, n = nil, 0
    if own or not e.peers then
        local vals = {}
        local count = math.min(e.n, RING, window)
        for i = 0, count - 1 do
            local j = ((e.idx - 1 - i) % RING) + 1
            vals[#vals + 1] = e.ring[j]
        end
        table.sort(vals)
        local trim = (#vals >= 8) and math.floor(#vals * 0.1) or 0
        local sum, c = 0, 0
        for i = 1 + trim, #vals - trim do sum = sum + vals[i]; c = c + 1 end
        if c > 0 then mean, n = sum / c, #vals end
    end
    if e.peers and (not own or n < window) then
        local pm, pc = peerMean(e, time())
        if pm then
            local w = math.min(pc, window - n) * (own and PEER_TRUST or 1)
            if w > 0 then
                mean = mean and (n * mean + w * pm) / (n + w) or pm
                n = n + math.min(pc, window - n)
            end
        end
    end
    return mean or 0, n
end

--- Prior-blended expectation (unmitigated). Returns value, confidence 0..1.
function Samples:Expected(key, prior)
    local db = ns.db
    local mean, n = self:Mean(key, db.sampleWindow)
    if not mean then return prior, 0 end
    local k = db.priorWeight
    return (n * mean + k * prior) / (n + k), n / (n + k)
end

function Samples:HitChance(key)
    local e = self:Get(key)
    if not e or (e.n + (e.noDamage or 0)) < 3 then return 1 end
    return e.n / (e.n + e.noDamage)
end

function Samples:Dump()
    local keys = {}
    for k in pairs(ns.store.samples) do keys[#keys + 1] = k end
    table.sort(keys)
    ns.Log:Info("samples", #keys .. " keys")
    for _, k in ipairs(keys) do
        local e = ns.store.samples[k]
        local mean, n = self:Mean(k, ns.db.sampleWindow)
        ns.Log:Info("samples", k, e.name or "?", "src=" .. tostring(e.src), "n=" .. e.n,
            "mean=" .. (mean and math.floor(mean + 0.5) or "nil"), "window=" .. n, "noDmg=" .. tostring(e.noDamage))
    end
end

--- Forget every cached mean (after bulk changes such as merging shared data).
function Samples:ClearCache() Samples.gen = Samples.gen + 1; wipe(meanCache); if ns.PlayerHits then ns.PlayerHits.Reindex() end end

function Samples:Reset()
    wipe(ns.store.samples)
    wipe(meanCache)
    ns.Log:Info("samples", "reset")
end

-- Entries learned before surnames were stored show only the first name: give ours the full name.
-- (In Forever the "realm" part of a name is the surname; UnitName("player") leaves it out.)
ns:On("PLAYER_ENTERING_WORLD", function()
    local first = ns.Secret.Str(UnitName("player"))
    local full = ns.Util.FullName("player")
    if not first or not full or full == first or not ns.store then return end
    for _, e in pairs(ns.store.samples) do
        if e.char == first then e.char = full end
    end
end)
