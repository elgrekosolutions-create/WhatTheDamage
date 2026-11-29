-- Log: ring buffer persisted to SavedVariables (IncomingDamageDB.log) so it can be read
-- from the WTF folder after /reload, and shown/copied in the in-game log window.
local _, ns = ...

local Log = {}
ns.Log = Log

local MAX_LINES = 3000
local early = {}     -- lines produced before SavedVariables load
local store          -- table of lines once DB is ready

local function push(line)
    local t = store or early
    t[#t + 1] = line
    -- trim in batches: table.remove(t, 1) on a 3000-line table every line was a hot path
    if #t > MAX_LINES + 500 then
        local keep = {}
        for i = #t - MAX_LINES + 1, #t do keep[#keep + 1] = t[i] end
        wipe(t)
        for i = 1, #keep do t[i] = keep[i] end
    end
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

function Log:Info(cat, ...)  push(format("I", cat, ...)) end
function Log:Warn(cat, ...)  push(format("W", cat, ...)) end
function Log:Error(cat, ...) push(format("E", cat, ...)) end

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
    while #store > MAX_LINES do table.remove(store, 1) end
end
