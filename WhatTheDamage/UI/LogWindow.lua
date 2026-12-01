-- LogWindow: shows the log in a selectable edit box so it can be copied (Ctrl+A, Ctrl+C).
local _, ns = ...

local LogWindow = {}
ns.LogWindow = LogWindow

local SHOW_LINES = 400  -- SetText on a multi-line edit box is expensive; full log is in SavedVariables

function LogWindow:Build()
    if self.frame then return self.frame end
    local W = ns.Widgets
    local f = CreateFrame("Frame", "WhatTheDamageLogWindow", UIParent, "BasicFrameTemplateWithInset")
    f:SetSize(720, 460)
    f:SetFrameStrata("FULLSCREEN_DIALOG") -- always above the data window (DIALOG), background covers its text
    f:SetToplevel(true) -- clicking it brings it above the data window
    -- the window opened or clicked last is drawn on top (both are DIALOG strata)
    f:HookScript("OnShow", f.Raise)
    f:HookScript("OnMouseDown", f.Raise)
    -- solid backdrop: the template's inset is see-through
    local bg = f:CreateTexture(nil, "BACKGROUND", nil, -8)
    bg:SetPoint("TOPLEFT", 4, -24); bg:SetPoint("BOTTOMRIGHT", -4, 4)
    bg:SetColorTexture(0.05, 0.05, 0.07, 0.96)
    W.Movable(f, ns.db.logWindow)
    f.TitleText:SetText("WhatTheDamage? v" .. ns.version .. " (" .. tostring(ns.build) .. ") — Log")
    tinsert(UISpecialFrames, f:GetName()) -- close with Escape
    -- the template's X calls HideUIPanel, which does nothing for frames the panel manager doesn't own
    if type(f.CloseButton) == "table" then f.CloseButton:SetScript("OnClick", function() f:Hide() end) end

    local scroll = CreateFrame("ScrollFrame", nil, f, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 12, -32)
    scroll:SetPoint("BOTTOMRIGHT", -32, 40)

    local eb = CreateFrame("EditBox", nil, scroll)
    eb:SetMultiLine(true)
    eb:SetFontObject(ChatFontSmall or GameFontHighlightSmall)
    eb:SetWidth(660)
    eb:SetAutoFocus(false)
    eb:SetMaxLetters(0)
    eb:SetScript("OnEscapePressed", function() f:Hide() end)
    -- read-only: an edit box so the text can be selected and copied, but typing/pasting is undone
    eb:SetScript("OnTextChanged", function(box, userInput)
        if userInput and box.logText then box:SetText(box.logText); box:HighlightText(0, 0) end
    end)
    eb:HookScript("OnEditFocusGained", function() f:Raise() end) -- clicks on the text land on the edit box
    scroll:SetScrollChild(eb)
    f.edit, f.scroll = eb, scroll

    local x = 12
    local function btn(text, w, fn)
        local b = W.Button(f, text, w, fn)
        b:SetPoint("BOTTOMLEFT", x, 10)
        x = x + w + 6
    end
    btn("Select all", 90, function() eb:SetFocus(); eb:HighlightText() end)
    btn("Refresh", 80, function() LogWindow:Refresh() end)
    btn("Probe now", 90, function() ns.Probe:Run("manual"); LogWindow:Refresh() end)
    btn("Dump samples", 110, function() ns.Samples:Dump(); LogWindow:Refresh() end)
    btn("Meter", 70, function() ns.DamageMeter.Read(); LogWindow:Refresh() end)
    btn("Clear", 70, function() ns.Log:Clear() end)
    btn("Perf", 60, function() ns.Perf:Report("manual", 20); LogWindow:Refresh() end)
    btn("Options", 80, function() ns.Options:Open() end)

    local hint = W.Label(f, "Ctrl+C after Select all. Full log: WTF\\...\\SavedVariables\\WhatTheDamage.lua", "GameFontDisableSmall")
    hint:SetPoint("BOTTOMRIGHT", -14, 16)
    hint:SetWidth(120); hint:SetJustifyH("RIGHT")
    hint:Hide() -- too long for one line; kept in tooltip of the title instead
    f:Hide()
    self.frame = f
    return f
end

function LogWindow:Refresh()
    local f = self.frame
    if not f or not f:IsShown() then return end
    local t0 = ns.Perf.Clock()
    local lines = ns.Log:Lines()
    local first = math.max(1, #lines - SHOW_LINES + 1)
    -- header so a pasted log always says which build produced it
    local header = string.format("## WhatTheDamage v%s build %s | copied %s | lines %d-%d of %d\n",
        ns.version, tostring(ns.build), date("%Y-%m-%d %H:%M:%S"), first, #lines, #lines)
    f.edit.logText = header .. table.concat(lines, "\n", first, #lines)
    f.edit:SetText(f.edit.logText)
    C_Timer.After(0, function() f.scroll:SetVerticalScroll(f.scroll:GetVerticalScrollRange()) end)
    ns.Perf:Add("ui:logwindow", ns.Perf.Clock() - t0)
end

function LogWindow:Toggle()
    local f = self:Build()
    if f:IsShown() then f:Hide() else f:Show(); self:Refresh() end
end

-- live refresh, throttled
local pending
ns:On("ID_LOG", function()
    if pending or not LogWindow.frame or not LogWindow.frame:IsShown() then return end
    if LogWindow.frame.edit:HasFocus() then return end -- don't disturb a selection
    pending = true
    -- rebuilding the edit box text is the most expensive thing we do: at most every 3s, never in combat
    C_Timer.After(3, function()
        pending = nil
        if not InCombatLockdown() then LogWindow:Refresh() end
    end)
end)
