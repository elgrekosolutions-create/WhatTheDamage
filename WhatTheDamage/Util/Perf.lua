-- Perf: lightweight profiler. Every event dispatch (ns:Fire), ticker (ns.Util.Ticker), background
-- job (ns.Util.Queue) and UI refresh is timed with debugprofilestop() (ms, high resolution).
--   * spikes: any single call over SPIKE_MS is remembered and logged (batched, every few seconds)
--   * summary: after each fight (and on /wtd perf) the top consumers are logged
-- Recording never logs directly (Log itself fires events), so there is no recursion.
local _, ns = ...

local Perf = {}
ns.Perf = Perf

local clock = debugprofilestop or function() return GetTime() * 1000 end
Perf.Clock = clock

local SPIKE_MS = 8          -- one call longer than this = a visible hitch candidate
local REPORT_EVERY = 5      -- seconds between spike reports
local stats = {}            -- [name] = { n, total, max }
local spikes = {}           -- pending { name, ms, combat }

function Perf:Add(name, ms)
    local s = stats[name]
    if not s then
        s = { n = 0, total = 0, max = 0 }
        stats[name] = s
    end
    s.n = s.n + 1
    s.total = s.total + ms
    if ms > s.max then s.max = ms end
    if ms > SPIKE_MS and #spikes < 50 then
        spikes[#spikes + 1] = { name = name, ms = ms, combat = InCombatLockdown() }
    end
end

--- Time a function call under `name`.
function Perf:Run(name, fn, ...)
    local t0 = clock()
    local ok, err = pcall(fn, ...)
    self:Add(name, clock() - t0)
    if not ok then error(err, 0) end
end

--- Time every function of module `mod` under "<prefix>:<name>" (UI windows: user 12-07, lag spikes while
--- using the Inspector/Explorer/options were not tracked). Nested calls are timed too, so a spike names the
--- outer call and the inner one. Only for UI modules: never wrap anything on the combat redraw path.
function Perf:WrapModule(mod, prefix)
    if not mod or mod._perfWrapped then return end
    mod._perfWrapped = true
    for name, fn in pairs(mod) do
        if type(fn) == "function" then
            local label = prefix .. ":" .. name
            local function done(t0, ok, ...) -- no table per call (rows are drawn by the hundred)
                Perf:Add(label, clock() - t0)
                if not ok then error((...), 0) end
                return ...
            end
            mod[name] = function(...) return done(clock(), pcall(fn, ...)) end
        end
    end
end

function Perf:Reset()
    wipe(stats)
    wipe(spikes)
end

local function fps()
    return GetFramerate and math.floor(GetFramerate() + 0.5) or -1
end

--- Log the top consumers by total time.
function Perf:Report(reason, top)
    local list = {}
    for name, s in pairs(stats) do list[#list + 1] = { name = name, s = s } end
    table.sort(list, function(a, b) return a.s.total > b.s.total end)
    local grand = 0
    for _, e in ipairs(list) do grand = grand + e.s.total end
    ns.Log:Info("perf", string.format("---- %s: %d ms total in %d sections, fps=%d ----",
        tostring(reason), math.floor(grand + 0.5), #list, fps()))
    for i = 1, math.min(top or 12, #list) do
        local e = list[i]
        ns.Log:Info("perf", string.format("%-28s n=%-6d total=%7.1fms avg=%6.3fms max=%6.1fms",
            e.name, e.s.n, e.s.total, e.s.total / e.s.n, e.s.max))
    end
end

local function flushSpikes()
    if #spikes == 0 then return end
    if not ns.db.devMode then wipe(spikes) return end
    local batch = spikes
    spikes = {}
    for _, sp in ipairs(batch) do
        ns.Log:Warn("perf", string.format("spike %s %.1fms%s fps=%d", sp.name, sp.ms,
            sp.combat and " (combat)" or "", fps()))
    end
end

--- Our memory in KB (nil if the API is missing). UpdateAddOnMemoryUsage scans all addons, so
--- this is only called once per idle report.
local function memoryKB()
    local update = UpdateAddOnMemoryUsage or (C_AddOns and C_AddOns.UpdateAddOnMemoryUsage)
    local get = GetAddOnMemoryUsage or (C_AddOns and C_AddOns.GetAddOnMemoryUsage)
    if not (update and get) then return nil end
    pcall(update)
    local ok, kb = pcall(get, ns.name)
    return ok and kb or nil
end

--- Steady-state cost when not fighting: one compact line per minute, then reset.
local IDLE_EVERY = 60
local lastIdleT, lastMem
local function idleReport()
    if InCombatLockdown() or not ns.db.devMode then Perf:Reset() return end
    local now = GetTime()
    local span = lastIdleT and (now - lastIdleT) or IDLE_EVERY
    lastIdleT = now
    local list, grand = {}, 0
    for name, s in pairs(stats) do
        list[#list + 1] = { name = name, total = s.total, max = s.max }
        grand = grand + s.total
    end
    table.sort(list, function(a, b) return a.total > b.total end)
    local top = {}
    for i = 1, math.min(3, #list) do
        top[#top + 1] = string.format("%s=%.1fms(max %.1f)", list[i].name, list[i].total, list[i].max)
    end
    local mem = memoryKB()
    local growth = (mem and lastMem) and (mem - lastMem) or nil
    lastMem = mem
    ns.Log:Info("perf", string.format("idle %ds: %.1fms (%.2fms/s) mem=%sKB (%s) fps=%d | %s",
        math.floor(span + 0.5), grand, grand / span,
        mem and tostring(math.floor(mem)) or "?",
        growth and string.format("%+dKB", math.floor(growth)) or "n/a",
        fps(), table.concat(top, " ")))
    Perf:Reset()
end

-- UI windows: every function timed, spikes logged like the rest (out of combat too)
ns:On("ID_LOGIN", function()
    Perf:WrapModule(ns.Inspector, "ui:inspector")
    Perf:WrapModule(ns.Explorer, "ui:explorer")
    Perf:WrapModule(ns.Options, "ui:options")
end)
ns:On("ID_LOGIN", function()
    C_Timer.NewTicker(REPORT_EVERY, flushSpikes)
    C_Timer.NewTicker(IDLE_EVERY, idleReport)
    lastIdleT = GetTime()
end)

ns:On("PLAYER_REGEN_DISABLED", function()
    Perf:Reset()
end)

-- after the fight + post-combat work (meter read at +5s, queued learning) report everything
ns:On("PLAYER_REGEN_ENABLED", function()
    C_Timer.After(12, function()
        if InCombatLockdown() or not ns.db.devMode then return end
        flushSpikes()
        Perf:Report("fight + post-combat")
    end)
end)
