-- Options: Game Menu > Options > AddOns > WhatTheDamage?
--   General    — what a normal user needs: where to show, how it looks
--   Developer  — tuning, diagnostics, experimental switches (only meaningful with Developer mode)
local _, ns = ...

local Options = {}
ns.Options = Options

--- Small layout helper: a canvas panel with a left column (`place`) and a right column (`right`).
local function newPage(name, titleText, subtitle)
    local W = ns.Widgets
    local panel = CreateFrame("Frame")
    panel.name = name
    local title = W.Label(panel, titleText, "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -16)
    if subtitle then
        local sub = W.Label(panel, subtitle, "GameFontHighlightSmall")
        sub:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -6)
        sub:SetWidth(620)
        sub:SetJustifyH("LEFT")
    end
    local page = { panel = panel, y = -62, ry = -62 }
    function page.place(widget, x)
        widget:SetPoint("TOPLEFT", x or 16, page.y)
        page.y = page.y - 28
        return widget
    end
    function page.header(text)
        page.y = page.y - 8
        page.place(W.Label(panel, text, "GameFontNormal"))
    end
    function page.right(widget, dx)
        widget:SetPoint("TOPLEFT", 380 + (dx or 0), page.ry)
        page.ry = page.ry - 28
        return widget
    end
    function page.rightHeader(text)
        page.ry = page.ry - 8
        page.right(W.Label(panel, text, "GameFontNormal"))
    end
    return page
end

local function buildGeneral()
    local W = ns.Widgets
    local p = newPage("WhatTheDamage?", "WhatTheDamage? " .. ns.version,
        "Shows predicted damage on health bars: enemy casts, DoTs and auto-attacks on you, and your own damage on your target.")
    local panel = p.panel

    p.header("Show on")
    p.place(W.Check(panel, "Enabled", { "enabled" }))
    p.place(W.Check(panel, "My health bar (incoming damage)", { "units", "player" }))
    p.place(W.Check(panel, "Target health bar (my + allies' damage)", { "units", "target" }))
    p.place(W.Check(panel, "Nameplates (target + friendly with my HoTs)", { "units", "nameplates" }))
    p.place(W.Check(panel, "Party frames (my HoTs)", { "units", "party" }))
    p.place(W.Check(panel, "Pets (incoming damage + my HoTs)", { "units", "pets" }))
    p.place(W.Check(panel, "Raid frames (my HoTs)", { "units", "raid" }))

    p.header("What to predict")
    p.place(W.Check(panel, "Enemy auto-attacks", { "includeMelee" },
        "Next auto-attack of each mob hitting you."))
    p.place(W.Check(panel, "My HoTs (green, like heal prediction)", { "showHots" }))
    p.place(W.Check(panel, "Remove missed / resisted spells (reload)", { "detectMisses" }))

    p.header("Display")
    p.place(W.Check(panel, "Show amount next to the bar", { "showText" }, "\"-447  38/s\": predicted loss and damage per second."))
    p.place(W.Number(panel, "Amount offset right of bar (px)", { "textOffsetX" }))
    p.place(W.Check(panel, "Net HP change in the bar (HoTs + shields - DoTs)", { "showNet" },
        "One number inside the health bar: your HoTs and shields minus DoT damage still to come. Casts and auto-attacks are not included."))
    p.place(W.Check(panel, "Thin separator between segments", { "separators" }))
    p.place(W.Number(panel, "Shrink drawing inside the bar (px)", { "barInset" }))

    p.rightHeader("Colors")
    p.right(W.Color(panel, "Enemy cast", { "colors", "npc" }))
    p.right(W.Color(panel, "Enemy auto-attack", { "colors", "melee" }))
    p.right(W.Color(panel, "Enemy DoT", { "colors", "dot" }))
    p.right(W.Color(panel, "My cast", { "colors", "myCast" }))
    p.right(W.Color(panel, "My DoTs", { "colors", "myDot" }))
    p.right(W.Color(panel, "Ally cast", { "colors", "allyCast" }))
    p.right(W.Color(panel, "Ally DoTs", { "colors", "allyDot" }))
    p.right(W.Color(panel, "My HoTs", { "colors", "hot" }))
    p.right(W.Check(panel, "Class color for player casts", { "colors", "useClassColor" }), -4)
    p.right(W.Check(panel, "Spell icon for DoTs", { "colors", "dotIcon" }), -4)
    p.right(W.Check(panel, "Spell icon when class unknown", { "colors", "castIcon" }), -4)
    p.right(W.Check(panel, "Debuff type color for enemy DoTs", { "colors", "useDebuffColor" }), -4)

    return panel
end

local function buildDeveloper()
    local W = ns.Widgets
    local p = newPage("Developer", "Developer",
        "Diagnostics and model tuning. Leave these alone unless you're working on the addon. /wtd log opens the log.")
    local panel = p.panel

    p.header("Diagnostics")
    p.place(W.Check(panel, "Developer mode", { "devMode" },
        "Log button, automatic API probes, bar/performance log lines."))
    p.place(W.Check(panel, "Show log button", { "button", "shown" }))
    p.place(W.Check(panel, "Verbose debug logging", { "debug" }))
    p.place(W.Check(panel, "Auto-probe secret values on combat start", { "autoProbe" }))

    p.header("Model")
    p.place(W.Number(panel, "Average of last N values", { "sampleWindow" }))
    p.place(W.Number(panel, "Prior weight (shrinkage)", { "priorWeight" }))
    p.place(W.Number(panel, "Finished cast kept until hit, max (s)", { "travelTime" }))
    p.place(W.Number(panel, "Cast->HP attribution window (s)", { "attributionWindow" }))

    p.rightHeader("Experimental")
    p.right(W.Check(panel, "Show casts with no data (level guess)", { "showGuesses" }), -4)
    p.right(W.Check(panel, "Unknown attacker: assume mobs in combat hit me", { "assumeMobsAttackMe" }), -4)
    p.right(W.Check(panel, "Armor model for melee (Classic formula)", { "armorModel" }), -4)
    p.right(W.Check(panel, "Standalone bars instead of unit frames (reload)", { "standaloneBar" }), -4)
    p.rightHeader("Not implemented yet")
    p.right(W.Check(panel, "Focus", { "units", "focus" }), -4)

    return panel
end

local function build()
    local general = buildGeneral()
    local cat = Settings.RegisterCanvasLayoutCategory(general, general.name)
    Settings.RegisterAddOnCategory(cat)
    Options.category = cat
    local dev = buildDeveloper()
    if Settings.RegisterCanvasLayoutSubcategory then
        Options.devCategory = Settings.RegisterCanvasLayoutSubcategory(cat, dev, dev.name)
    end
end

function Options:Open()
    if self.category then Settings.OpenToCategory(self.category:GetID()) end
end

ns:On("ID_LOGIN", build)
