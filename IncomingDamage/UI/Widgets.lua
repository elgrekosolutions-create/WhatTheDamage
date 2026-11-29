-- Widgets: shared UI builders so every panel uses the same look and behavior.
local _, ns = ...

local W = {}
ns.Widgets = W

function W.Label(parent, text, template)
    local fs = parent:CreateFontString(nil, "ARTWORK", template or "GameFontNormal")
    fs:SetText(text)
    return fs
end

function W.Button(parent, text, width, onClick)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(width or 100, 22)
    b:SetText(text)
    b:SetScript("OnClick", onClick)
    return b
end

--- Checkbox bound to a config path, e.g. {"units","player"}.
function W.Check(parent, label, path, tooltip)
    local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    cb:SetSize(24, 24)
    local text = W.Label(cb, label, "GameFontHighlight")
    text:SetPoint("LEFT", cb, "RIGHT", 4, 0)
    cb:SetScript("OnShow", function(self) self:SetChecked(ns.Config:Get(path) and true or false) end)
    cb:SetScript("OnClick", function(self) ns.Config:Set(path, self:GetChecked() and true or false) end)
    if tooltip then
        cb:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT"); GameTooltip:SetText(tooltip, nil, nil, nil, nil, true); GameTooltip:Show()
        end)
        cb:SetScript("OnLeave", GameTooltip_Hide)
    end
    return cb
end

--- Numeric edit box bound to a config path.
function W.Number(parent, label, path, width)
    local f = CreateFrame("Frame", nil, parent)
    f:SetSize(260, 24)
    local text = W.Label(f, label, "GameFontHighlight")
    text:SetPoint("LEFT")
    local eb = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
    eb:SetSize(width or 50, 20)
    eb:SetPoint("LEFT", text, "RIGHT", 10, 0)
    eb:SetAutoFocus(false)
    local function load() eb:SetText(tostring(ns.Config:Get(path))) end
    local function save()
        local v = tonumber(eb:GetText())
        if v then ns.Config:Set(path, v) end
        load(); eb:ClearFocus()
    end
    eb:SetScript("OnEnterPressed", save)
    eb:SetScript("OnEditFocusLost", save)
    eb:SetScript("OnEscapePressed", function() load(); eb:ClearFocus() end)
    f:SetScript("OnShow", load)
    return f
end

--- Color swatch bound to a config path holding {r,g,b,a}.
function W.Color(parent, label, path)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(20, 20)
    local tex = b:CreateTexture(nil, "ARTWORK")
    tex:SetAllPoints()
    local border = b:CreateTexture(nil, "BACKGROUND")
    border:SetPoint("TOPLEFT", -1, 1); border:SetPoint("BOTTOMRIGHT", 1, -1)
    border:SetColorTexture(1, 1, 1, 0.8)
    local text = W.Label(b, label, "GameFontHighlight")
    text:SetPoint("LEFT", b, "RIGHT", 8, 0)
    local function refresh()
        local c = ns.Config:Get(path)
        tex:SetColorTexture(c.r, c.g, c.b, c.a)
    end
    b:SetScript("OnShow", refresh)
    b:SetScript("OnClick", function()
        local c = ns.Config:Get(path)
        local function apply(r, g, bl, a)
            ns.Config:Set(path, { r = r, g = g, b = bl, a = a }); refresh()
        end
        ColorPickerFrame:SetupColorPickerAndShow({
            r = c.r, g = c.g, b = c.b, opacity = c.a, hasOpacity = true,
            swatchFunc = function()
                local r, g, bl = ColorPickerFrame:GetColorRGB()
                apply(r, g, bl, ColorPickerFrame:GetColorAlpha())
            end,
            opacityFunc = function()
                local r, g, bl = ColorPickerFrame:GetColorRGB()
                apply(r, g, bl, ColorPickerFrame:GetColorAlpha())
            end,
            cancelFunc = function() apply(c.r, c.g, c.b, c.a) end,
        })
    end)
    return b
end

--- Make a frame draggable and persist its position into a config table {point,x,y}.
function W.Movable(frame, posTable)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetClampedToScreen(true)
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local point, _, _, x, y = self:GetPoint()
        posTable.point, posTable.x, posTable.y = point, x, y
    end)
    frame:ClearAllPoints()
    frame:SetPoint(posTable.point, UIParent, posTable.point, posTable.x, posTable.y)
end
