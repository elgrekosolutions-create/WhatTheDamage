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

--- Run fn once, soon (a queued job, out of combat), however many times this is called before it runs.
--- For re-detections fired by bursts of events (combat end, SPELLS_CHANGED x10 on login/level-up): one
--- run instead of one per event, and not all in the same frame as everything else (user 12-07).
local laterPending = {}
function ns.Util.Later(key, fn)
    if laterPending[key] then return end
    laterPending[key] = true
    ns.Util.Queue(function() laterPending[key] = nil; fn() end)
end

--- Memoize `fn` for `ttl` seconds per key (default key: the first argument). Caches nil/false results too.
--- Returns the wrapped function and a clear(key?) function (no key = clear all). For values that change
--- rarely (gear, tooltips, spell info, talent data): recomputing them per event or redraw is the lag we avoid.
--- fn may return (value, true) to NOT cache that result (a miss worth retrying, e.g. data not loaded yet).
local NIL = {}
function ns.Util.Memo(fn, ttl, keyFn)
    local store = {}
    local function wrapped(...)
        local key = keyFn and keyFn(...) or (...)
        if key == nil then return fn(...) end
        local e, now = store[key], GetTime()
        if e and now - e.t < ttl then
            if e.v == NIL then return nil end
            return e.v
        end
        local v, nocache = fn(...)
        if nocache then return v end
        if e then e.v, e.t = (v == nil) and NIL or v, now
        else store[key] = { v = (v == nil) and NIL or v, t = now } end
        return v
    end
    local function clear(key) if key == nil then wipe(store) else store[key] = nil end end
    return wrapped, clear
end

--- Run `fn` as a coroutine spread over frames: inside it call ns.Util.Yield() in loops, and it pauses
--- whenever this frame's budget (ASYNC_BUDGET_MS, shared by all tasks) is used up, resuming next frame.
--- WoW Lua has no threads: this is how long work avoids freezing the game. inCombat = also run in combat
--- (default: waits until combat ends, like Queue). Eventual correctness is fine; a hitch is not.
local ASYNC_BUDGET_MS = 3
local tasks, asyncFrame, frameStart = {}, CreateFrame("Frame"), 0
asyncFrame:Hide()
function ns.Util.Yield()
    if coroutine.running() and clock() - frameStart > ASYNC_BUDGET_MS then coroutine.yield() end
end
asyncFrame:SetScript("OnUpdate", function(self)
    frameStart = clock()
    local i = 1
    while tasks[i] do
        local t = tasks[i]
        if clock() - frameStart > ASYNC_BUDGET_MS then break end
        if t.inCombat or not InCombatLockdown() then
            local ok, err = coroutine.resume(t.co)
            if ns.Perf then ns.Perf:Add("async", clock() - frameStart) end
            if not ok then onError(err) end
            if coroutine.status(t.co) == "dead" then table.remove(tasks, i) else i = i + 1 end
        else
            i = i + 1
        end
    end
    if #tasks == 0 then self:Hide() end
end)
function ns.Util.Async(fn, inCombat)
    tasks[#tasks + 1] = { co = coroutine.create(fn), inCombat = inCombat }
    asyncFrame:Show()
end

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
--- Shared small helpers (were copied in several files; dedup pass 12-07).
--- Spell name by ID (readable, else nil). Names never change: memoized 10 min, no table per call.
ns.Util.SpellName = ns.Util.Memo(function(id)
    id = tonumber(id)
    if not id then return nil end
    local n
    if C_Spell and C_Spell.GetSpellName then n = C_Spell.GetSpellName(id)
    elseif GetSpellInfo then n = (GetSpellInfo(id)) end
    return ns.Secret.Str(n)
end, 600)

--- ENGLISH spell name by ID, whatever the client language (user 12-09): class code compares English names
--- (Data/SpellNames.lua, generated from the client tables, tools/locale/names.py). English clients: SpellName.
local ENGLISH_CLIENT = not GetLocale or GetLocale() == "enUS" or GetLocale() == "enGB"
function ns.Util.EnName(id)
    id = tonumber(id)
    if not id then return nil end
    if not ENGLISH_CLIENT and ns.EnglishNames and ns.EnglishNames[id] then return ns.EnglishNames[id] end
    return ns.Util.SpellName(id)
end
--- Spell IDs with this English name (other client languages: name lookups like GetSpellInfo("Swiftmend") fail).
local byEnName
function ns.Util.EnIds(name)
    if not byEnName then
        byEnName = {}
        for id, n in pairs(ns.EnglishNames or {}) do
            local k = n:lower()
            byEnName[k] = byEnName[k] or {}
            table.insert(byEnName[k], id)
        end
    end
    return name and byEnName[name:lower()] or nil
end
ns.Util._SetEnglishClient = function(v) ENGLISH_CLIENT = v end -- tests

--- "Name-Surname" -> "Name" (Forever: the realm part is the character's surname).
function ns.Util.BaseName(n) return n and (n:match("^([^%-]+)") or n) end

--- Median of a list of numbers (the list is not changed), nil when empty.
function ns.Util.Median(t)
    local c = {}
    for i = 1, #t do c[i] = t[i] end
    table.sort(c)
    local n = #c
    if n == 0 then return nil end
    return n % 2 == 1 and c[(n + 1) / 2] or (c[n / 2] + c[n / 2 + 1]) / 2
end

--- Localized class name for a class token ("DRUID" -> "Druid"), else the token.
function ns.Util.ClassName(token)
    return (LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[token]) or token
end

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
