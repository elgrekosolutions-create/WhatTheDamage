std = "lua51"
max_line_length = 140
codes = true
exclude_files = { "tools/bin/**", "**/Libs/**" }
ignore = { "212/self", "211/ADDON", "212/_.*", "211/_", "213" }

files["WhatTheDamage/**"] = {
    globals = {
        "WhatTheDamageDB", "WhatTheDamageCharDB", "SlashCmdList", "SLASH_WHATTHEDAMAGE1", "SLASH_WHATTHEDAMAGE2",
        "WhatTheDamage_OnCompartmentClick",
    },
    read_globals = {
        "CreateFrame", "UIParent", "LibStub", "Minimap", "GetSpellBonusDamage", "GetCursorPosition", "IsShiftKeyDown", "CreateScrollBoxListLinearView", "ScrollUtil", "CreateDataProvider",
        "ScrollBoxConstants", "RAID_CLASS_COLORS", "LOCALIZED_CLASS_NAMES_MALE", "GetSpellInfo", "GameTooltip", "GameTooltip_Hide", "ColorPickerFrame", "UISpecialFrames",
        "Settings", "C_TooltipInfo", "GetItemStats", "GetInventoryItemLink", "CanInspect", "NotifyInspect",
        "CheckInteractDistance", "ClearInspectPlayer", "InspectFrame", "C_Timer", "C_AddOns", "C_Spell", "TooltipDataProcessor", "UnitPower", "UnitPowerMax", "GetManaRegen", "GetComboPoints", "C_UnitAuras", "C_DamageMeter", "Enum",
        "GetTime", "time", "date", "debugstack", "strsplit", "wipe", "tinsert", "bit", "issecretvalue",
        "UnitHealth", "UnitHealthMax", "UnitName", "UnitFullName", "GetNormalizedRealmName", "UnitGUID", "UnitLevel", "UnitPowerType", "GetInventoryItemID", "UnitClassification", "UnitIsPlayer",
        "UnitClass", "GetNumGuildMembers", "GetGuildRosterInfo", "C_FriendList", "UnitInParty", "UnitInRaid", "UnitInRange", "GetRaidRosterInfo", "UNKNOWNOBJECT", "UNKNOWN", "GetNumSpecGroups", "GetSpellBaseCooldown", "C_Traits", "C_ClassTalents", "UnitStat", "UnitIsCharmed", "IsSpellKnownOrOverridesKnown", "C_SpellBook", "GetMacroSpell", "hooksecurefunc", "GetActionInfo", "UnitFactionGroup", "GetSpellCritChance", "GetCritChance", "GetWeaponEnchantInfo", "UnitCreatureType", "GetLocale", "UnitHealthMax", "UnitAttackPower", "C_Texture", "IsPlayerSpell", "GetSpecialization", "GetSpecializationInfo", "C_SpecializationInfo", "GetNumTalentTabs", "GetTalentTabInfo", "UnitCanAttack", "UnitCanAssist", "IsModifiedClick", "GetCVarBool", "UnitIsUnit", "UnitIsFriend", "UnitThreatSituation", "UnitExists", "UnitArmor", "GetDodgeChance", "GetParryChance", "GetBlockChance", "GetShieldBlock", "UnitDefense",
        "GetInventoryItemID", "GetShapeshiftFormID", "GetShapeshiftForm", "IsEquippedItemType", "GetShapeshiftFormInfo",
        "GetNumShapeshiftForms", "C_Item", "UnitResistance", "PetFrame",
        "UnitGetIncomingHeals", "UnitIsDeadOrGhost", "UnitAffectingCombat", "UnitAttackSpeed", "UnitGetTotalAbsorbs", "UnitCastingInfo", "UnitChannelInfo",
        "InCombatLockdown", "IsInGroup", "IsInRaid", "GetNumGroupMembers", "UnitIsInMyGuild", "GetCreatureDifficultyColor", "GetQuestDifficultyColor", "IsAltKeyDown", "GetSpellBonusHealing", "IsInGuild", "GetChannelName", "GetChannelList", "UnitRangedDamage", "UnitDamage", "SettingsPanel", "HideUIPanel", "EnumerateServerChannels", "AUTOCOMPLETE_LIST", "GetAutoCompleteResults", "AutoCompleteEditBox_SetAutoCompleteSource", "AutoCompleteEditBox_OnTextChanged", "AutoCompleteEditBox_OnChar", "AutoCompleteEditBox_OnEditFocusLost", "AutoCompleteEditBox_OnEscapePressed", "AutoCompleteEditBox_OnTabPressed", "AutoCompleteEditBox_OnEnterPressed", "Ambiguate", "LE_PARTY_CATEGORY_INSTANCE", "LE_PARTY_CATEGORY_HOME", "GetNetStats", "debugprofilestop", "GetFramerate", "UpdateAddOnMemoryUsage", "GetAddOnMemoryUsage", "IsInInstance", "GetRealZoneText", "GetBuildInfo",
        "RAID_CLASS_COLORS", "DebuffTypeColor", "AbbreviateNumbers", "PlayerFrame", "TargetFrame", "PartyFrame", "C_NamePlate",
        "ChatFontSmall", "GameFontHighlightSmall",
    },
}

files["tools/sim/**"] = { allow_defined_top = true, globals = { "_G" }, ignore = { "111", "112", "113", "121", "122", "131", "142", "143" } }

-- generated data file
files["WhatTheDamage/Data/Seed.lua"] = { max_line_length = false }
files["WhatTheDamage/Data/SpellRanks.lua"] = { max_line_length = false }
files["WhatTheDamage/Data/SpellSpeed.lua"] = { max_line_length = false }
files["WhatTheDamage/Data/SpellText.lua"] = { max_line_length = false }
files["WhatTheDamage/Data/SpellNames.lua"] = { max_line_length = false }
