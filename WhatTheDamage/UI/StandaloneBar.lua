-- StandaloneBar: our own movable health bar for a unit, used when no Blizzard bar is found
-- (or when forced in options). StatusBar:SetValue accepts secret values, so this works in combat.
local _, ns = ...

local Bar = {}
ns.StandaloneBar = Bar

local bars = {}

function Bar:Create(unit, posTable)
    if bars[unit] then return bars[unit] end
    local f = CreateFrame("StatusBar", nil, UIParent)
    f:SetSize(220, 18)
    f:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
    f:SetStatusBarColor(0.1, 0.8, 0.1)
    local bg = f:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(); bg:SetColorTexture(0, 0, 0, 0.6)
    ns.Widgets.Movable(f, posTable)

    local function refresh()
        f:SetShown(UnitExists(unit))
        f:SetMinMaxValues(0, UnitHealthMax(unit))
        f:SetValue(UnitHealth(unit))
    end
    f:RegisterUnitEvent("UNIT_HEALTH", unit)
    f:RegisterUnitEvent("UNIT_MAXHEALTH", unit)
    if unit == "target" then f:RegisterEvent("PLAYER_TARGET_CHANGED") end
    f:SetScript("OnEvent", refresh)
    refresh()
    bars[unit] = f
    return f
end
