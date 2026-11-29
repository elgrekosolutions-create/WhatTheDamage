-- Mitigation: multiplier on damage taken for a unit/school from tracked auras (+ armor later).
-- Samples are stored divided by this factor ("unmitigated"), predictions multiply it back.
local _, ns = ...

local Mitigation = {}
ns.Mitigation = Mitigation

local function applyList(list, school, factor)
    for _, a in ipairs(list) do
        local m = a.spellId and ns.Modifiers[a.spellId]
        if m and (not m.school or not school or bit.band(m.school, school) ~= 0) then
            local stacks = (m.perStack and a.applications and a.applications > 0) and a.applications or 1
            factor = factor * (1 + m.pct * stacks)
        end
    end
    return factor
end

function Mitigation:Factor(unit, school)
    local st = ns.Auras:Get(unit)
    local f = 1
    if st then
        f = applyList(st.helpful, school, f)
        f = applyList(st.harmful, school, f)
    end
    -- TODO: armor DR for physical once we know the Forever armor formula
    return math.max(0.05, f)
end
