-- Log: ring buffer persisted to SavedVariables (WhatTheDamageDB.log) so it can be read
-- from the WTF folder after /reload, and shown/copied in the in-game log window.
local _, ns = ...

local Log = {}
ns.Log = Log

-- Levels: 1 errors, 2 warnings, 3 info, 4 debug. Released installs keep errors + warnings + the KEEP
-- info categories below and a short log (logLevel, Options > General); devMode logs everything and keeps the long one.
-- devMode size: Developer > "Log size" (logLines, user 12-14: 3000 lines held ~10 min of a battleground)
local DEV_LINES, USER_LINES = 60000, 1000
local early = {}     -- lines produced before SavedVariables load
local store          -- table of lines once DB is ready

-- the long log only on the developer's own install (deploy.bat sets ns.devInstall): a released copy with developer
-- mode ticked keeps the old 3000 lines, so no player ends up with a huge SavedVariables file
local PUBLIC_DEV_LINES = 3000
local function maxLines()
    if ns.db and not ns.db.devMode then return USER_LINES end
    if not ns.devInstall then return PUBLIC_DEV_LINES end
    return (ns.db and tonumber(ns.db.logLines)) or DEV_LINES
end

--- is a line of this level kept? (before the profile loads: everything, the early lines are few)
local function wanted(level)
    local db = ns.db
    if not db or db.devMode then return true end
    return level <= (db.logLevel or 2)
end
Log.Wanted = wanted

local function trim(t, max)
    local keep = {}
    for i = #t - max + 1, #t do keep[#keep + 1] = t[i] end
    wipe(t)
    for i = 1, #keep do t[i] = keep[i] end
end

local function push(line)
    local t = store or early
    t[#t + 1] = line
    -- trim in batches: table.remove(t, 1) on a 3000-line table every line was a hot path
    local max = maxLines()
    if #t > max + max / 6 then trim(t, max) end
    ns:Fire("ID_LOG", line)
end

local function format(level, cat, ...)
    local parts = {}
    for i = 1, select("#", ...) do
        local v = select(i, ...)
        parts[#parts + 1] = (type(v) == "string" and not ns.Secret.Is(v)) and v or ns.Secret.Describe(v)
    end
    return string.format("%s %8.2f [%s] %-6s %s", date("%H:%M:%S"), GetTime(), level, cat, table.concat(parts, " "))
end

-- Info categories kept at the default level too, so a log from a released install can be debugged:
-- the meter's per-fight spell list, what was learned (and why not), own casts with their tooltip value, spec, sharing, pruning.
-- All are a few lines per cast/fight, not per frame.
local KEEP = { timing = true,
    learn = true, fight = true, cast = true, spec = true, share = true, prune = true, exception = true, core = true }
Log.KEEP = KEEP

function Log:Info(cat, ...)
    if wanted(3) or (KEEP[cat] and wanted(2)) then push(format("I", cat, ...)) end
end
function Log:Warn(cat, ...)  if wanted(2) then push(format("W", cat, ...)) end end
function Log:Error(cat, ...) push(format("E", cat, ...)) end
--- always kept, whatever the level (session start: tells which build a log came from)
function Log:Note(cat, ...)  push(format("I", cat, ...)) end

--- Same error repeated every tick would flood the log: report each distinct message once per session.
local seenErrors = {}
function Log:ErrorOnce(cat, msg)
    msg = ns.Secret.Describe(msg)
    if seenErrors[msg] then return end
    seenErrors[msg] = true
    push(format("E", cat, msg))
end

--- Debug lines only when enabled in options (they can be very chatty in combat).
function Log:Debug(cat, ...)
    if ns.db and ns.db.debug then push(format("D", cat, ...)) end
end

function Log:Lines()
    return store or early
end

function Log:Clear()
    if store then wipe(store) else wipe(early) end
    ns:Fire("ID_LOG", nil)
end

function Log:Attach(dbTable)
    store = dbTable
    for _, line in ipairs(early) do store[#store + 1] = line end
    wipe(early)
    if #store > maxLines() then trim(store, maxLines()) end
end
