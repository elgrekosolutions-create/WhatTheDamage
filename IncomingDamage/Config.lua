-- Config: SavedVariables setup, defaults, schema migration.
local ADDON, ns = ...

local Config = {}
ns.Config = Config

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
end

ns:On("ADDON_LOADED", function(name)
    if name ~= ADDON then return end
    IncomingDamageDB = IncomingDamageDB or {}
    IncomingDamageCharDB = IncomingDamageCharDB or {}
    local db = IncomingDamageDB

    db.profile = db.profile or {}
    ns.Util.Merge(db.profile, ns.Defaults.profile)
    db.samples = db.samples or {}   -- learned damage, account-wide (mobs are shared across chars)
    db.probes = db.probes or {}     -- secret-value probe results per context
    db.meter = db.meter or {}       -- C_DamageMeter post-combat dumps
    db.damaging = db.damaging or {} -- [spellID] = true: seen dealing damage (meter), i.e. a real DoT
    db.travel = db.travel or {}     -- [spellID] = { n, avg }: cast end -> hit delay (own spells)
    db.log = db.log or {}
    migrate(db)

    ns.db = db.profile
    ns.store = db
    ns.Log:Attach(db.log)
    ns.Log:Info("core", "==== session start: IncomingDamage v" .. ns.version .. " build " .. tostring(ns.build) .. " ====")
    ns.Log:Info("core", "loaded", ns.version, "secretAPI=" .. tostring(ns.Secret.supported),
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
