-- Config: SavedVariables setup, defaults, schema migration.
local ADDON, ns = ...

local Config = {}
ns.Config = Config

-- Bump when adding a migration. Fresh installs start here, so migrations only touch existing installs
-- (otherwise e.g. v6 would turn devMode on for every new user).
local SCHEMA = 13

local function migrate(db)
    db.schema = db.schema or 1
    if db.schema < 2 then
        -- v2: target predictions implemented, enable for existing profiles
        if db.profile and db.profile.units then db.profile.units.target = true end
        db.schema = 2
    end
    if db.schema < 3 then
        -- v3: v0.3.0 learned melee/rate samples with a broken duration (meter reported 0-1s) -> drop them
        if db.samples then
            for k in pairs(db.samples) do
                if k:find("^melee:") or k:find("^rate:") then db.samples[k] = nil end
            end
        end
        db.schema = 3
    end
    if db.schema < 4 then
        -- v4: melee per-hit now from amountPerSecond; v0.4.0 per-hit values (fight-length based) were too low
        if db.samples then
            for k in pairs(db.samples) do
                if k:find("^melee:") then db.samples[k] = nil end
            end
        end
        db.schema = 4
    end
    if db.schema < 5 then
        -- v5: target nameplate overlay implemented
        if db.profile and db.profile.units then db.profile.units.nameplates = true end
        db.schema = 5
    end
    if db.schema < 6 then
        -- v6: developer mode split out. Existing installs are the developer's -> keep dev tools on
        if db.profile then db.profile.devMode = true end
        db.schema = 6
    end
    if db.schema < 7 then
        -- v7: party/raid frames implemented (our HoTs)
        if db.profile and db.profile.units then db.profile.units.party = true; db.profile.units.raid = true end
        db.schema = 7
    end
    if db.schema < 8 then
        -- v8: shipped starter "myheal:" values were one character's healing minus overhealing (too low, and
        -- gear-dependent like "my:"). Remove the seeded copies only; the user's own learned ones stay.
        for k, e in pairs(db.samples or {}) do
            if k:find("^myheal:") and type(e) == "table" and e.seeded then db.samples[k] = nil end
        end
        db.schema = 8
    end
    if db.schema < 9 then
        -- v9: segments now fade out fully after the hit. Move the old defaults to the new ones (0.15 -> 0.4 s
        -- fade-out, in-flight dim 0.3 -> 0.7); values the user changed stay. No learned data touched.
        local p = db.profile
        if p then
            if p.hitLinger == 0.15 then p.hitLinger = 0.4 end
            if p.flightFade == 0.3 then p.flightFade = 0.7 end
        end
        db.schema = 9
    end
    if db.schema < 10 then
        -- v10: Holy Strike ("29% weapon damage plus 15 to 20") was read as a WHOLE weapon hit + bonus, so
        -- paladin melee weapon % learned from it came out at 12-36% (autos: 64-76%). Paladins' only weapon
        -- strike, so their myweappct:melee entries are provably polluted: drop them (autos relearn quickly).
        for k, e in pairs(db.samples or {}) do
            if k:find("^myweappct:melee") and type(e) == "table" and e.charClass == "PALADIN" then db.samples[k] = nil end
        end
        db.schema = 10
    end
    if db.schema < 11 then
        -- v11: in battlegrounds the meter session is the whole match; ally:/allyheal: values were learned
        -- from its running total every fight (re-counted, divided by the match length). Provably wrong:
        -- drop them (relearned per fight from meter deltas). Enemy keys keep their data (mixed with good fights).
        for k in pairs(db.samples or {}) do
            if k:find("^ally:") or k:find("^allyheal:") then db.samples[k] = nil end
        end
        db.schema = 11
    end
    if db.schema < 12 then
        -- v12: reactive spells (Thorns, Lightning Shield...) were learned as meter total / casts = dozens of
        -- procs per "cast" (Thorns 417 on a 17 tooltip). Provably wrong; tooltips are only readable after
        -- login, so DamageMeter drops them on ID_LOGIN.
        db.cleanReactive = true
        db.schema = 12
    end
    if db.schema < 13 then
        -- v13: our own characters were calibrated as enemy players (meter listed our reflected spells as a
        -- non-mob source, log 12-06 pow:plr:Athrana Starcaller). Provably wrong: drop pow:plr:<own char>.
        for name in pairs(db.chars or {}) do
            local spaced = name:gsub("-", " ", 1)
            for k in pairs(db.samples or {}) do
                local who = k:match("^pow:plr:(.+)$")
                if who then
                    who = who:gsub("@.*$", "")
                    if who == name or who == spaced then db.samples[k] = nil end
                end
            end
        end
        db.schema = 13
    end
end

--- Shipped starter data (Data/Seed.lua): fills in keys this user hasn't learned yet. Never overwrites
--- learned entries. Re-runs only when a newer seed ships (seedVersion).
local function applySeed(db)
    local seed = ns.Seed
    if not seed or (db.seedVersion or 0) >= seed.version then return end
    local added = 0
    for k, s in pairs(seed.samples or {}) do
        if not db.samples[k] then
            local ring = {}
            for i, v in ipairs(s.ring) do ring[i] = v end
            db.samples[k] = { n = #ring, idx = #ring, ring = ring, landed = 0, noDamage = 0, seeded = true,
                name = s.name, src = s.src, kind = s.kind, icon = s.icon, level = s.level,
                classification = s.classification, zone = s.zone, plevel = s.plevel, armor = s.armor,
                school = s.school, resist = s.resist, form = s.form }
            added = added + 1
        end
    end
    for id in pairs(seed.damaging or {}) do db.damaging[id] = db.damaging[id] or true end
    for id, t in pairs(seed.travel or {}) do
        if not db.travel[id] then db.travel[id] = { n = t.n, avg = t.avg } end
    end
    for name, spells in pairs(seed.npcSpells or {}) do
        local known = db.npcSpells[name] or {}
        db.npcSpells[name] = known
        for id, amount in pairs(spells) do known[id] = known[id] or amount end
    end
    db.seedVersion = seed.version
    db.seedAdded = added
end

ns:On("ADDON_LOADED", function(name)
    if name ~= ADDON then return end
    local fresh = WhatTheDamageDB == nil
    WhatTheDamageDB = WhatTheDamageDB or {}
    WhatTheDamageCharDB = WhatTheDamageCharDB or {}
    local db = WhatTheDamageDB

    db.profile = db.profile or {}
    ns.Util.Merge(db.profile, ns.Defaults.profile)
    db.samples = db.samples or {}   -- learned damage, account-wide (mobs are shared across chars)
    db.probes = db.probes or {}     -- secret-value probe results per context
    db.meter = db.meter or {}       -- C_DamageMeter post-combat dumps
    db.damaging = db.damaging or {} -- [spellID] = true: seen dealing damage (meter), i.e. a real DoT
    db.players = db.players or {}   -- [enemy player name] = { class, level, guid, seen } (Units)
    db.allies = db.allies or {}     -- [allied player name] = { class, level, guid, seen } (Units)
    db.chars = db.chars or {}       -- [our character "Name-Surname"] = { class, level, seen } (Units)
    db.travel = db.travel or {}     -- [spellID] = { n, avg }: cast end -> hit delay (own spells)
    db.rectFix = db.rectFix or {}           -- [bar key] = { from, to }: Blizzard's late relayout (Overlay)
    db.spellLook = db.spellLook or {}       -- [spellID] = slot: per-spell shade/hue (Colors)
    db.rangeSpells = db.rangeSpells or {}   -- [own harmful spellID] = max range (yd): range bands (Range)
    db.flightExt = db.flightExt or {}       -- [missileID] = { r = recent accepted flights }: min/max bounds
    db.travelBand = db.travelBand or {}     -- [spellID][band] = { n, avg }: flight time per distance band
    db.speed = db.speed or {}               -- [spellID] = { s = {yd/s ring}, med }: projectile speed (constant per spell)
    db.channelBase = db.channelBase or {}   -- [channel spellID] = longest channel seen (s), the rank's base time
    db.channelChild = db.channelChild or {} -- [hit spellID] = channel spellID (Arcane Missiles 8419 -> 8416)
    db.npcSpells = db.npcSpells or {} -- [mob name][spellID] = tooltip damage (enemy casts seen readable)
    db.npcSeen = db.npcSeen or {}     -- [mob name] = last time() its spells were seen (Prune)
    db.log = db.log or {}
    if fresh then db.schema = SCHEMA end
    migrate(db)
    applySeed(db)

    ns.db = db.profile
    if ns.devInstall then ns.db.devMode = true end -- deployed by deploy.bat: always the developer's install
    ns.store = db
    -- one log per character (easy to debug after playing several): db.log is the current character's,
    -- the others wait in db.logs[name] = { lines, t } until that character logs in again
    local me = (ns.Util.FullName and ns.Util.FullName("player")) or ns.Secret.Str(UnitName("player"))
    if me then
        db.logs = db.logs or {}
        if db.logOwner and db.logOwner ~= me then
            db.logs[db.logOwner] = { lines = db.log, t = time() }
            db.log = db.logs[me] and db.logs[me].lines or {}
            db.logs[me] = nil
            -- keep the 12 most recently played characters' logs
            local names = {}
            for n in pairs(db.logs) do names[#names + 1] = n end
            table.sort(names, function(a, b) return (db.logs[a].t or 0) > (db.logs[b].t or 0) end)
            for i = 13, #names do db.logs[names[i]] = nil end
        end
        db.logOwner = me
    end
    ns.Log:Attach(db.log)
    ns.Log:Note("core", "==== session start: WhatTheDamage v" .. ns.version .. " build " .. tostring(ns.build)
        .. " char " .. tostring(db.logOwner) .. " ====")
    ns.Log:Note("core", "loaded", ns.version, "secretAPI=" .. tostring(ns.Secret.supported),
        "build=" .. ns.Secret.DescribeReturns(GetBuildInfo))
    ns:Fire("ID_READY")
end)

function Config:Set(path, value)
    local t = ns.db
    for i = 1, #path - 1 do t = t[path[i]] end
    t[path[#path]] = value
    ns:Fire("ID_CONFIG_CHANGED", path)
end

function Config:Get(path)
    local t = ns.db
    for i = 1, #path do t = t and t[path[i]] end
    return t
end
