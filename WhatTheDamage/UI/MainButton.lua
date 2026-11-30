-- MainButton: small draggable button. Left-click: data explorer, Shift-click: log. Right-click: options.
-- Also reachable from the addon compartment (minimap addons menu) and /wtd.
local _, ns = ...

local function build()
    local b = CreateFrame("Button", "WhatTheDamageButton", UIParent)
    b:SetSize(32, 32)
    b:SetFrameStrata("MEDIUM")
    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetAllPoints()
    icon:SetTexture("Interface\\AddOns\\WhatTheDamage\\Media\\icon")
    b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    ns.Widgets.Movable(b, ns.db.button)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    b:SetScript("OnClick", function(_, mouse)
        ns.OnIconClick(mouse)
    end)
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine("WhatTheDamage?")
        GameTooltip:AddLine("Left-click: learned data  |  Shift-click: log  |  Right-click: options  |  Drag: move", 1, 1, 1)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", GameTooltip_Hide)
    b:SetShown(ns.db.devMode and ns.db.button.shown)
    ns.MainButton = b
end

ns:On("ID_LOGIN", build)

ns:On("ID_CONFIG_CHANGED", function(path)
    if (path[1] == "button" or path[1] == "devMode") and ns.MainButton then
        ns.MainButton:SetShown(ns.db.devMode and ns.db.button.shown)
    end
end)

-- referenced by ## AddonCompartmentFunc in the .toc
function WhatTheDamage_OnCompartmentClick(_, mouse)
    ns.OnIconClick(mouse)
end
