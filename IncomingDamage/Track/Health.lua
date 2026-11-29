-- Health: per-unit health snapshots and HP-loss deltas.
-- Fires ID_HEALTH_DELTA(unit, loss, cur, max, t) when HP drops and both readings are readable.
local _, ns = ...

local Health = {}
ns.Health = Health

local state = {}  -- [unit] = { cur, max, t, readable }

function Health:Get(unit)
    return state[unit]
end

local function read(unit)
    local S = ns.Secret
    local cur = S.Num(UnitHealth(unit))
    local max = S.Num(UnitHealthMax(unit))
    return cur, max
end

local warned = {}

local function update(unit)
    if not ns.Units:IsWatched(unit) then return end
    local cur, max = read(unit)
    local st = state[unit] or {}
    state[unit] = st
    local now = GetTime()

    st.readable = cur ~= nil
    if not cur then
        if not warned[unit] then
            warned[unit] = true
            ns.Log:Warn("health", unit, "health is secret, HP-delta learning paused for this unit",
                "combat=" .. tostring(InCombatLockdown()))
        end
        st.cur = nil
        return
    end
    warned[unit] = nil

    if st.cur and cur < st.cur then
        local loss = st.cur - cur
        ns:Fire("ID_HEALTH_DELTA", unit, loss, cur, max, now)
    end
    st.cur, st.max, st.t = cur, max, now
end

ns:On("UNIT_HEALTH", update)
ns:On("UNIT_MAXHEALTH", update)
ns:On("PLAYER_ENTERING_WORLD", function() update("player") end)
ns:On("ID_READY", function() update("player") end)
