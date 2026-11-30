-- Ticks: learn our HoTs / DoTs per TICK, so one partly overhealed (or overkilled) cast doesn't drag the
-- average down. UNIT_COMBAT reports each heal / hit on a unit with its amount. The amount is secret in
-- combat (log: "amount= <secret>"), but readable out of combat, which is exactly when topping-off HoTs
-- overheal the most. A HEAL (our HoT) or WOUND (our DoT) is taken as one of our ticks when:
--   * it lands within TICK_WINDOW of a tick time of exactly one of our HoTs/DoTs on that unit
--     (applied + k x interval), so other healers' heals and our direct hits don't match
--   * the amount is readable
--   * HoT: the unit is still below max health right after it (a capped tick may have overhealed)
--   * DoT: the unit is still alive (the killing tick may have overkilled)
-- Learned as "tick:<spellID>" = per tick; providers use per tick x ticks as the cast total.
local _, ns = ...

local Ticks = {}
ns.Ticks = Ticks

local TICK_WINDOW = 0.25

--- The one entry in `list` with a tick due near `now`, or nil (none or ambiguous).
local function dueTick(list, now)
    local found
    for _, x in ipairs(list) do
        local interval = x.interval or 3
        local ticks = math.max(1, math.floor((x.over or 0) / interval + 0.5))
        local k = math.floor((now - x.applied) / interval + 0.5)
        if k >= 1 and k <= ticks and math.abs(x.applied + k * interval - now) <= TICK_WINDOW then
            if found then return nil end
            found = x
        end
    end
    return found
end
Ticks.DueTick = dueTick

local function learn(spellID, amount, kind, name)
    ns.Samples:Add("tick:" .. spellID, amount, 1, { name = name, kind = kind })
    if ns.db.debug then ns.Log:Info("learn", "tick:" .. spellID, tostring(name), "perTick=" .. amount) end
end

function Ticks:OnCombat(unit, action, amount)
    local S = ns.Secret
    action, amount = S.Str(action), S.Num(amount)
    if not action or not amount or amount <= 0 then return end
    local now = GetTime()
    if action == "HEAL" then
        local h = dueTick(ns.OwnHots:On(unit), now)
        if not h or h.shield then return end
        local hp, max = S.Num(UnitHealth(unit)), S.Num(UnitHealthMax(unit))
        if not hp or not max or hp >= max then return end -- capped: this tick may have overhealed
        -- someone else's heal landing on our tick time: far above what our tooltip says a tick does
        local hot, over = ns.Priors:OwnHot(h.spellID)
        local ticks = over and math.max(1, math.floor(over / (h.interval or 3) + 0.5))
        if hot and ticks and amount > 2 * hot / ticks then return end
        learn(h.spellID, amount, "hottick", h.name)
    elseif action == "WOUND" then
        local d = dueTick(ns.OwnDots:On(unit), now)
        if not d then return end
        local hp = S.Num(UnitHealth(unit))
        if not hp or hp <= 0 then return end -- killing tick: may include overkill
        learn(d.spellID, amount, "dottick", d.name)
    end
end

--- Learned per-tick value of our `spellID`: mean, n (nil when none).
function Ticks:PerTick(spellID)
    local key = "tick:" .. spellID
    local e = ns.store.samples[key]
    if not e or e.n == 0 then return nil, 0 end
    return ns.Samples:Mean(key, ns.db.sampleWindow)
end

local UNITS = { player = true, target = true, focus = true, pet = true,
    party1 = true, party2 = true, party3 = true, party4 = true }

ns:On("ID_LOGIN", function()
    local f = CreateFrame("Frame")
    -- RegisterUnitEvent takes at most two units and each call replaces the last: register once, filter
    local ok, err = pcall(f.RegisterEvent, f, "UNIT_COMBAT")
    if not ok then
        ns.Log:Warn("ticks", "UNIT_COMBAT not available:", err)
        return
    end
    f:SetScript("OnEvent", function(_, _, unit, action, _, amount)
        if not UNITS[unit] then return end
        local okc, e = pcall(Ticks.OnCombat, Ticks, unit, action, amount)
        if not okc then ns.Log:Error("ticks", e) end
    end)
end)
