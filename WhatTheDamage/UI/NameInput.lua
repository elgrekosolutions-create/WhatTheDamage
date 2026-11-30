-- NameInput: AceGUI EditBox with the client's name autocomplete (friends, guild, group, recent
-- whispers), like the mail "To:" box. Used by Options as dialogControl = "WTD_NameInput".
-- AutoComplete* is Blizzard's FrameXML; guarded, so without it this is a plain edit box.
local _, ns = ...

local TYPE, VERSION = "WTD_NameInput", 1
local AceGUI = LibStub and LibStub("AceGUI-3.0", true)
if not AceGUI or (AceGUI:GetWidgetVersion(TYPE) or 0) >= VERSION then return end

local function hookAutoComplete(eb)
    if eb.wtdAuto or not AutoCompleteEditBox_SetAutoCompleteSource or not GetAutoCompleteResults then return end
    local list = AUTOCOMPLETE_LIST and (AUTOCOMPLETE_LIST.MAIL or AUTOCOMPLETE_LIST.WHISPER)
    if not list then return end
    local ok, err = pcall(AutoCompleteEditBox_SetAutoCompleteSource, eb, GetAutoCompleteResults, list.include, list.exclude)
    if not ok then
        if ns.Log then ns.Log:Warn("options", "name autocomplete unavailable:", tostring(err)) end
        return
    end
    eb.wtdAuto = true
    eb:HookScript("OnTextChanged", function(self, user) AutoCompleteEditBox_OnTextChanged(self, user) end)
    eb:HookScript("OnChar", function(self) AutoCompleteEditBox_OnChar(self) end)
    eb:HookScript("OnEditFocusLost", function(self) AutoCompleteEditBox_OnEditFocusLost(self) end)
    eb:HookScript("OnEscapePressed", function(self) AutoCompleteEditBox_OnEscapePressed(self) end)
    eb:HookScript("OnTabPressed", function(self) AutoCompleteEditBox_OnTabPressed(self) end)
    -- Enter picks the highlighted suggestion first; AceGUI's own handler then saves the text
    eb:SetScript("OnEnterPressed", (function(orig)
        return function(self, ...)
            if AutoCompleteEditBox_OnEnterPressed and AutoCompleteEditBox_OnEnterPressed(self) then return end
            if orig then orig(self, ...) end
        end
    end)(eb:GetScript("OnEnterPressed")))
end

local function Constructor()
    local w = AceGUI:Create("EditBox")
    w.type = TYPE -- released into our own pool, so the hooks stay with this widget
    pcall(hookAutoComplete, w.editbox)
    return w
end

AceGUI:RegisterWidgetType(TYPE, Constructor, VERSION)
