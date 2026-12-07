-- MinimapButton: round icon on the minimap edge. Left-click: data explorer, Shift-click: log,
-- Right-click: options, drag: slide it around the minimap. Also published as a LibDataBroker
-- launcher, so broker displays (Titan Panel, ChocolateBar, ...) can show it too.
local _, ns = ...

local function onClick(mouse)
    if mouse == "RightButton" then ns.Options:Open()
    elseif IsShiftKeyDown() then ns.LogWindow:Toggle()
    else ns.Inspector:Toggle() end
end
ns.OnIconClick = onClick

local function tooltip(tt)
    tt:AddLine("WhatTheDamage?")
    tt:AddLine("Left-click: learned data", 1, 1, 1)
    tt:AddLine("Shift-click: log  |  Right-click: options", 1, 1, 1)
end

local RADIUS_PAD = 10

local function place(b)
    local a = math.rad(ns.db.minimap.angle or 225)
    local r = (Minimap:GetWidth() / 2) + RADIUS_PAD
    b:ClearAllPoints()
    b:SetPoint("CENTER", Minimap, "CENTER", math.cos(a) * r, math.sin(a) * r)
end

local function build()
    if not Minimap then return end
    local b = CreateFrame("Button", "WhatTheDamageMinimapButton", Minimap)
    b:SetSize(31, 31)
    b:SetFrameStrata("MEDIUM")
    b:SetFrameLevel(8)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    b:RegisterForDrag("LeftButton")
    b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetSize(20, 20)
    icon:SetPoint("CENTER", 0, 1)
    icon:SetTexture("Interface\\AddOns\\WhatTheDamage\\Media\\icon")
    -- round crop: same mask the Blizzard minimap buttons use
    local mask = b:CreateMaskTexture()
    mask:SetAllPoints(icon)
    mask:SetTexture("Interface\\CharacterFrame\\TempPortraitAlphaMask", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
    icon:AddMaskTexture(mask)
    local bg = b:CreateTexture(nil, "BACKGROUND")
    bg:SetSize(24, 24); bg:SetPoint("CENTER", 0, 1)
    bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    local border = b:CreateTexture(nil, "OVERLAY")
    border:SetSize(53, 53); border:SetPoint("TOPLEFT")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")

    b:SetScript("OnClick", function(_, mouse) onClick(mouse) end)
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT"); tooltip(GameTooltip); GameTooltip:Show()
    end)
    b:SetScript("OnLeave", GameTooltip_Hide)
    b:SetScript("OnDragStart", function(self)
        self:SetScript("OnUpdate", function()
            local mx, my = Minimap:GetCenter()
            local cx, cy = GetCursorPosition()
            local s = Minimap:GetEffectiveScale()
            ns.db.minimap.angle = math.deg(math.atan2(cy / s - my, cx / s - mx))
            place(self)
        end)
    end)
    b:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
    place(b)
    b:SetShown(ns.db.minimap.shown)
    ns.MinimapButton = b

    local LDB = LibStub and LibStub("LibDataBroker-1.1", true)
    if LDB then
        LDB:NewDataObject("WhatTheDamage", {
            type = "launcher", label = "WhatTheDamage?",
            icon = "Interface\\AddOns\\WhatTheDamage\\Media\\icon",
            OnClick = function(_, mouse) onClick(mouse) end,
            OnTooltipShow = tooltip,
        })
    end
end

ns:On("ID_LOGIN", function() C_Timer.After(0.5, build) end) -- not in the login frame (perf: login spike 12-07)

ns:On("ID_CONFIG_CHANGED", function(path)
    if path[1] == "minimap" and ns.MinimapButton then ns.MinimapButton:SetShown(ns.db.minimap.shown) end
end)
