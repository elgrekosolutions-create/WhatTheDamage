-- Core: namespace, event bus, module registry.
-- Every other file does `local _, ns = ...` and hangs its module off ns.
-- Internal events are prefixed "ID_" and never registered with the client.
local ADDON, ns = ...

ns.name = ADDON
ns.version = (C_AddOns and C_AddOns.GetAddOnMetadata(ADDON, "Version")) or "dev"

local frame = CreateFrame("Frame")
local handlers = {}

local function onError(err)
    -- Log may not exist yet during very early load
    if ns.Log then
        ns.Log:Error("core", err, debugstack and debugstack(2, 3, 0) or "")
    else
        print("|cffff5555WhatTheDamage error:|r", err)
    end
end

--- Subscribe to a client event or an internal "ID_" event.
function ns:On(event, fn)
    local list = handlers[event]
    if not list then
        list = {}
        handlers[event] = list
        if not event:find("^ID_") then
            local ok, err = pcall(frame.RegisterEvent, frame, event)
            if not ok then
                onError("cannot register " .. event .. ": " .. tostring(err))
            end
        end
    end
    list[#list + 1] = fn
end

--- Dispatch an event to all subscribers; one failing handler never blocks others.
local clock = debugprofilestop or function() return GetTime() * 1000 end
-- cached "event:<name>" labels: building the string per dispatch would create garbage every event
local perfLabel = setmetatable({}, { __index = function(t, k) local v = "event:" .. k; t[k] = v; return v end })

function ns:Fire(event, ...)
    local list = handlers[event]
    if not list then return end
    local t0 = clock()
    for i = 1, #list do
        xpcall(list[i], onError, ...)
    end
    if ns.Perf then ns.Perf:Add(perfLabel[event], clock() - t0) end
end

frame:SetScript("OnEvent", function(_, event, ...)
    ns:Fire(event, ...)
end)

--- Small shared helpers used across modules.
ns.Util = {}

function ns.Util.Now()
    return GetTime()
end

function ns.Util.Copy(src)
    if type(src) ~= "table" then return src end
    local t = {}
    for k, v in pairs(src) do t[k] = ns.Util.Copy(v) end
    return t
end

--- Fill missing keys in dst from defaults (recursively). Never overwrites user values.
function ns.Util.Merge(dst, defaults)
    for k, v in pairs(defaults) do
        if dst[k] == nil then
            dst[k] = ns.Util.Copy(v)
        elseif type(v) == "table" and type(dst[k]) == "table" then
            ns.Util.Merge(dst[k], v)
        end
    end
    return dst
end

--- Background job queue: runs queued functions a few per frame so post-combat work (learning,
--- meter parsing, log refresh) never causes a hitch. Jobs added in combat wait until combat ends.
local jobs, jobFrame = {}, CreateFrame("Frame")
local JOBS_PER_FRAME = 3
jobFrame:Hide()
jobFrame:SetScript("OnUpdate", function(self)
    if InCombatLockdown() then return end
    for _ = 1, JOBS_PER_FRAME do
        local job = table.remove(jobs, 1)
        if not job then self:Hide(); return end
        local t0 = clock()
        xpcall(job, onError)
        if ns.Perf then ns.Perf:Add("job", clock() - t0) end
    end
end)
function ns.Util.Queue(fn)
    jobs[#jobs + 1] = fn
    jobFrame:Show()
end
function ns.Util.QueueLength() return #jobs end

--- C_Timer ticker whose every run is timed under "tick:<name>" and error-safe.
function ns.Util.Ticker(name, interval, fn)
    local label = "tick:" .. name
    return C_Timer.NewTicker(interval, function()
        local t0 = clock()
        xpcall(fn, onError)
        if ns.Perf then ns.Perf:Add(label, clock() - t0) end
    end)
end

--- One-way network latency (s): an aura is applied this long after our cast finishes client-side.
function ns.Util.Latency()
    if not GetNetStats then return 0.1 end
    local _, _, home, world = GetNetStats()
    local ms = math.max(ns.Secret.Num(home) or 0, ns.Secret.Num(world) or 0)
    return math.min(ms, 500) / 1000
end

--- Whole ticks still to come for a periodic effect applied at `applied` (ticks at applied + k*interval).
function ns.Util.RemainingTicks(applied, interval, totalTicks, now)
    local n = 0
    for k = 1, totalTicks do
        if applied + k * interval > now then n = n + 1 end
    end
    return n
end

---- Curse of Agony tick k of n as a multiple of the average tick (Classic: 1/3 at 0.5, 1/3 at 1, 1/3 at 1.5).
function ns.Util.AgonyWeight(k, n)
    if k <= n / 3 then return 0.5 elseif k <= 2 * n / 3 then return 1 end
    return 1.5
end

-- Compact whole-number text: 87, 432, 1.2k, 15k, 1.3m
function ns.Util.Short(n)
    n = math.floor((n or 0) + 0.5)
    if n < 1000 then return tostring(n) end
    if n < 10000 then return (string.format("%.1fk", n / 1000):gsub("%.0k", "k")) end
    if n < 1000000 then return string.format("%dk", math.floor(n / 1000 + 0.5)) end
    return (string.format("%.1fm", n / 1000000):gsub("%.0m", "m"))
end

--- "Name-Surname" for a player unit. In Forever the realm part of a name is the character's surname,
--- and UnitName("player") leaves it out, so ask UnitFullName first. nil if secret.
function ns.Util.FullName(unit)
    local S = ns.Secret
    local name, realm
    if UnitFullName then name, realm = UnitFullName(unit) end
    if not S.Str(name) then name, realm = UnitName(unit) end
    name, realm = S.Str(name), S.Str(realm)
    if not name then return nil end
    if (not realm or realm == "") and unit == "player" and GetNormalizedRealmName then
        realm = S.Str(GetNormalizedRealmName())
    end
    return (realm and realm ~= "") and (name .. "-" .. realm) or name
end

--- npcID from a creature GUID ("Creature-0-xxxx-xxxx-xxxx-<npcID>-xxxx"), nil for players/secret.
function ns.Util.NpcIdFromGUID(guid)
    guid = ns.Secret.Str(guid)
    if not guid then return nil end
    local kind, _, _, _, _, npcID = strsplit("-", guid)
    if kind == "Creature" or kind == "Vehicle" then
        return tonumber(npcID)
    end
end

-- Combat can drop for a moment mid-pull (a mob resets, everyone briefly out of range) and come back while the
-- meter keeps one session (log 12-06: three PLAYER_REGEN_DISABLED in 40s, meter 55s vs our 15.6s fight).
-- A re-entry within RESUME_WINDOW of the last combat end continues that fight: per-fight counters
-- (own casts, hits on us, fight start) are kept. Registered here so it runs before every module's handler.
ns.Util.RESUME_WINDOW = 5 -- = DamageMeter READ_DELAY: the previous fight's read hasn't happened yet
local lastCombatEnd
ns:On("PLAYER_REGEN_ENABLED", function() lastCombatEnd = GetTime() end)
ns:On("PLAYER_REGEN_DISABLED", function()
    ns.Util.combatResumed = lastCombatEnd ~= nil and (GetTime() - lastCombatEnd) < ns.Util.RESUME_WINDOW
end)
