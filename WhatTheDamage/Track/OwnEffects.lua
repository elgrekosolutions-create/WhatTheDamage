-- OwnEffects: the store shared by our own timed effects tracked from OUR casts (OwnDots, OwnHots), because
-- aura reads are refused in combat. Each tracker keeps its own rules for WHO an effect is on (`isOn`); the
-- store does the rest the same way for both: expiry, "effects on this unit" in a stable order, presence
-- checks, early removal, dropping entries tied to nothing when the target changes. (dedup pass 12-07)
local _, ns = ...

ns.OwnEffects = {}

-- stable segment order: oldest first (next to the HP edge), then spell ID. pairs() order changes when
-- effects come and go, which swapped segments every tick and made an overkill bar flicker (log18).
local function byApplied(a, b)
    local x, y = a.applied0 or a.applied or 0, b.applied0 or b.applied or 0
    if x ~= y then return x < y end
    return (a.spellID or 0) < (b.spellID or 0)
end

local Store = {}
Store.__index = Store

--- New store. tag = log category; isOn(e, unit, guid) = is effect `e` on `unit` (guid = its readable GUID).
function ns.OwnEffects.New(tag, isOn)
    return setmetatable({ items = {}, tag = tag, isOn = isOn }, Store)
end

function Store:Get(key) return self.items[key] end
function Store:Set(key, e) self.items[key] = e end
function Store:Empty() return next(self.items) == nil end
function Store:Pairs() return pairs(self.items) end

function Store:Prune(now)
    for key, e in pairs(self.items) do
        if e.expires <= now then self.items[key] = nil end
    end
end

--- Drop every entry for which fn(e, key) is true.
function Store:DropWhere(fn)
    for key, e in pairs(self.items) do
        if fn(e, key) then self.items[key] = nil end
    end
end

--- Active effects on `unit`, oldest first. A dead unit has none (its entries are dropped when dropDead).
function Store:On(unit, dropDead)
    local out = {}
    if not UnitExists(unit) then return out end
    local guid = ns.Secret.Str(UnitGUID(unit))
    if ns.Secret.Bool(UnitIsDeadOrGhost(unit)) then
        if dropDead then self:DropWhere(function(e) return self.isOn(e, unit, guid) end) end
        return out
    end
    self:Prune(GetTime())
    for _, e in pairs(self.items) do
        if self.isOn(e, unit, guid) then out[#out + 1] = e end
    end
    table.sort(out, byApplied)
    return out
end

--- Any live effect on `unit` that passes `filter(e)` (optional)? Cheap: decides which plates get an overlay.
function Store:Has(unit, filter)
    if next(self.items) == nil then return false end
    local guid = ns.Secret.Str(UnitGUID(unit))
    local now = GetTime()
    for _, e in pairs(self.items) do
        if e.expires > now and (not filter or filter(e)) and self.isOn(e, unit, guid) then return true end
    end
    return false
end

--- Removed early (dispel, cancel, silence): logged.
function Store:Remove(key, why)
    local e = self.items[key]
    if not e then return end
    self.items[key] = nil
    ns.Log:Info(self.tag, "removed early", e.name, e.spellID, why or "")
end
