-- Range: a rough distance band to our target, from which of our own spells can reach it.
-- No API gives the distance to an enemy, but C_Spell.IsSpellInRange(id, "target") does work per
-- spell: the shortest-range spell still in range bounds the distance ("<=20", "<=30", ...).
-- The spells used are the harmful, targeted ones we have cast (remembered with their max range).
-- Whether IsSpellInRange is readable in combat in Forever is UNCONFIRMED: secret -> nil band.
local _, ns = ...

local Range = {}
ns.Range = Range

local byRange = {} -- sorted { { range, ids = {...} } }, all remembered spells per distinct max range
local loggedSecret = false

local function rebuild()
    wipe(byRange)
    local seen = {}
    for id, r in pairs(ns.store and ns.store.rangeSpells or {}) do
        local e = seen[r]
        if not e then
            e = { range = r, ids = {} }
            seen[r] = e
            byRange[#byRange + 1] = e
        end
        e.ids[#e.ids + 1] = id
    end
    for _, e in ipairs(byRange) do table.sort(e.ids) end
    table.sort(byRange, function(a, b) return a.range < b.range end)
end
ns:On("ID_READY", rebuild)

--- Remember one of our harmful targeted spells and its max range (called when we cast it).
function Range:Note(spellID)
    if not spellID or not (C_Spell and C_Spell.GetSpellInfo) or not ns.store then return end
    local store = ns.store.rangeSpells
    if not store or store[spellID] then return end
    local info = C_Spell.GetSpellInfo(spellID)
    local r = info and ns.Secret.Num(info.maxRange)
    if not r or r <= 5 then return end -- melee / self spells say nothing about distance
    store[spellID] = r
    rebuild()
end

--- Distance band to "target": the smallest known spell range it is inside ("20", "30", ...),
--- "far" when out of all of them, or nil when unknown (no spells yet, no target, or secret).
function Range:Band()
    if #byRange == 0 or not UnitExists("target") or not (C_Spell and C_Spell.IsSpellInRange) then return nil end
    local S = ns.Secret
    -- rangeSpells is account-wide: another character's spells (Hibernate on a mage) give nil, so
    -- try every spell of a range and skip ranges none of ours can answer (log 12-01: mage always nil)
    local answered = false
    for _, e in ipairs(byRange) do
        for _, id in ipairs(e.ids) do
            local v = C_Spell.IsSpellInRange(id, "target")
            if S.Is(v) then
                if not loggedSecret and ns.db.devMode then
                    loggedSecret = true
                    ns.Log:Info("range", "IsSpellInRange is secret", "combat=" .. tostring(InCombatLockdown()))
                end
                return nil
            end
            if v == true then return tostring(e.range) end
            if v == false then answered = true; break end
        end
    end
    return answered and "far" or nil
end

--- Within 10 yd of us? true / false / nil (can't tell: refused in combat). UNCONFIRMED readable on Forever.
function Range:Near(unit)
    if not CheckInteractDistance then return nil end
    local ok, v = pcall(CheckInteractDistance, unit, 3)
    if not ok then return nil end
    return ns.Secret.Bool(v)
end

--- Rough distance (yd) to use for band `band`: the middle between its range and the next shorter one.
--- "far" = 10 yd past the longest known range. nil for an unknown band.
function Range:Mid(band)
    if not band or #byRange == 0 then return nil end
    if band == "far" then return byRange[#byRange].range + 10 end -- (may be another class's range)
    local hi = tonumber(band)
    if not hi then return nil end
    local lo = 0 -- the shortest band includes melee range
    for _, e in ipairs(byRange) do
        if e.range < hi and e.range > lo then lo = e.range end
    end
    return (lo + hi) / 2
end
