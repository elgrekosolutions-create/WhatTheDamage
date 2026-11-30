-- Options: Game Menu > Options > AddOns > WhatTheDamage?  (built with AceConfig-3.0)
--   General    — what a normal user needs: where to show, how it looks
--   Developer  — tuning, diagnostics, experimental switches (only meaningful with Developer mode)
-- Every option is a config path into ns.db (see Config:Get/Set); the table below is pure data,
-- so the sim can check it without the Ace libraries.
local _, ns = ...

local Options = {}
ns.Options = Options

local order = 0
local function nextOrder() order = order + 1; return order end

local function check(name, path, desc, width)
    return { type = "toggle", name = name, desc = desc, order = nextOrder(), width = width or "full",
        get = function() return ns.Config:Get(path) and true or false end,
        set = function(_, v) ns.Config:Set(path, v and true or false) end }
end

local function range(name, path, min, max, step, desc)
    return { type = "range", name = name, desc = desc, order = nextOrder(), min = min, max = max, step = step,
        width = 1.5,
        get = function() return ns.Config:Get(path) end,
        set = function(_, v) ns.Config:Set(path, v) end }
end

local function color(name, path)
    return { type = "color", name = name, hasAlpha = true, order = nextOrder(), width = 1.2,
        get = function() local c = ns.Config:Get(path); return c.r, c.g, c.b, c.a end,
        set = function(_, r, g, b, a) ns.Config:Set(path, { r = r, g = g, b = b, a = a }) end }
end

local function header(name) return { type = "header", name = name, order = nextOrder() } end
local function note(text) return { type = "description", name = text, order = nextOrder(), fontSize = "medium" } end

function Options:GeneralTable()
    order = 0
    return {
        type = "group", name = "WhatTheDamage? " .. tostring(ns.version),
        args = {
            intro = note("Shows predicted damage on health bars: enemy casts, DoTs and auto-attacks on you, "
                .. "and your own damage on your target."),
            explore = { type = "execute", name = "Open learned data", order = nextOrder(),
                desc = "Browse everything the addon has learned: your spells, enemy players, mobs, zones.",
                func = function() ns.Explorer:Toggle() end },
            minimap = check("Minimap button", { "minimap", "shown" }, nil, 1.2),
            hShare = header("Share learned data"),
            shareNote = note("Send what you learned to other players who use the addon. They add what they don't "
                .. "know yet; data anyone learned themselves is never overwritten. Your own spells are not sent "
                .. "(they depend on your gear). Works out of combat. Also: /wtd share group | guild | whisper <name> | "
                .. "channel <name>."),
            sendGroup = { type = "execute", name = "Send to party / raid", order = nextOrder(),
                func = function() ns.Share:Send("group") end },
            sendGuild = { type = "execute", name = "Send to guild", order = nextOrder(),
                func = function() ns.Share:Send("guild") end },
            sharePlayer = { type = "input", name = "Player", order = nextOrder(), width = 1,
                get = function() return ns.db.share.player end,
                set = function(_, v) ns.Config:Set({ "share", "player" }, v) end },
            sendPlayer = { type = "execute", name = "Send to player", order = nextOrder(),
                func = function() ns.Share:Send("whisper", ns.db.share.player) end },
            shareChannel = { type = "input", name = "Channel (joined)", order = nextOrder(), width = 1,
                get = function() return ns.db.share.channel end,
                set = function(_, v) ns.Config:Set({ "share", "channel" }, v) end },
            sendChannel = { type = "execute", name = "Send to channel", order = nextOrder(),
                func = function() ns.Share:Send("channel", ns.db.share.channel) end },
            accWhisper = check("Accept whispers from friends, guild, group and my share partner", { "share", "accept", "whisper" }, nil, 2),
            accStrangers = check("Also accept whispers from strangers", { "share", "accept", "strangers" }, nil, 1.6),
            accGroup = check("Accept from party / raid", { "share", "accept", "group" }, nil, 1.2),
            accGuild = check("Accept from guild", { "share", "accept", "guild" }, nil, 1.2),
            accChannel = check("Accept from custom channels (anyone in them)", { "share", "accept", "channel" }, nil, 1.6),
            hShow = header("Show on"),
            enabled = check("Enabled", { "enabled" }),
            player = check("My health bar (incoming damage)", { "units", "player" }),
            target = check("Target health bar (my + allies' damage)", { "units", "target" }),
            plates = check("Nameplates (target + friendly with my HoTs)", { "units", "nameplates" }),
            party = check("Party frames (my HoTs)", { "units", "party" }),
            pets = check("Pets (incoming damage + my HoTs)", { "units", "pets" }),
            raid = check("Raid frames (my HoTs)", { "units", "raid" }),
            hWhat = header("What to predict"),
            melee = check("Enemy auto-attacks", { "includeMelee" }, "Next auto-attack of each mob hitting you."),
            hots = check("My HoTs (green, like heal prediction)", { "showHots" }),
            misses = check("Remove missed / resisted spells (reload)", { "detectMisses" }),
            hDisplay = header("Display"),
            text = check("Show amount next to the bar", { "showText" }, "\"-447  38/s\": predicted loss and damage per second."),
            textX = range("Amount offset right of bar (px)", { "textOffsetX" }, -200, 200, 1),
            net = check("Net HP change in the bar (HoTs + shields - DoTs)", { "showNet" },
                "One number inside the health bar: your HoTs and shields minus DoT damage still to come. "
                    .. "Casts and auto-attacks are not included."),
            minPx = range("Hide segments narrower than (px)", { "minSegPx" }, 0, 20, 1,
                "Hits too small to see on a big health bar (raid bosses) are not drawn. 0 = draw all. "
                    .. "The amount next to the bar still counts them."),
            sep = check("Thin separator between segments", { "separators" }),
            hNudge = header("Bar alignment"),
            nudgeNote = note("Only if the prediction sits a few pixels off the health bar."),
            nudgePX = range("Player bar: move right (px)", { "nudge", "player", "x" }, -20, 20, 1),
            nudgePY = range("Player bar: move up (px)", { "nudge", "player", "y" }, -20, 20, 1),
            nudgeTX = range("Target bar: move right (px)", { "nudge", "target", "x" }, -20, 20, 1),
            nudgeTY = range("Target bar: move up (px)", { "nudge", "target", "y" }, -20, 20, 1),
            hTiming = header("Hit timing"),
            timingNote = note("If a segment vanishes before the health bar moves, raise these a little."),
            linger = range("Fade out after the hit (s)", { "hitLinger" }, 0, 1, 0.05,
                "After a cast's hit is seen, its segment fades out over this long, so the health bar drops first."),
            bias = range("Projectile flight time bias (s)", { "flightBias" }, -0.5, 1, 0.05,
                "Added to every learned flight time (Arcane Missiles steps). Positive = later."),
            fade = range("In-flight segment fades to (opacity)", { "flightFade" }, 0, 1, 0.05,
                "While a spell flies, its pinned segment fades to this opacity by the time it should land. 1 = no fade."),
            travelCap = range("Wait for a hit at most (s)", { "travelTime" }, 0, 5, 0.1,
                "A finished cast stays on the bar until its hit, or this long if no hit is seen."),
            inset = range("Shrink drawing inside the bar (px)", { "barInset" }, 0, 10, 1),
            hColors = header("Colors"),
            cNpc = color("Enemy cast", { "colors", "npc" }),
            cMelee = color("Enemy auto-attack", { "colors", "melee" }),
            cDot = color("Enemy DoT", { "colors", "dot" }),
            cMy = color("My cast", { "colors", "myCast" }),
            cMyDot = color("My DoTs", { "colors", "myDot" }),
            cAlly = color("Ally cast", { "colors", "allyCast" }),
            cAllyDot = color("Ally DoTs", { "colors", "allyDot" }),
            cHot = color("My HoTs", { "colors", "hot" }),
            classColor = check("Class color for player casts", { "colors", "useClassColor" }),
            spellColor = check("Different color per spell (my and allies' casts)", { "colors", "spellColor" },
                "With class color: each spell is its own shade of it. Without: each spell gets its own color. "
                .. "Both off: the flat cast color below."),
            dotIcon = check("Spell icon for DoTs", { "colors", "dotIcon" }),
            castIcon = check("Spell icon when class unknown", { "colors", "castIcon" }),
            debuffColor = check("Debuff type color for enemy DoTs", { "colors", "useDebuffColor" }),
            hData = header("Saved data"),
            keepDays = range("Forget data not seen for (days)", { "keepDays" }, 0, 1095, 15,
                "Learned values, shared copies and remembered players unseen this long are dropped at login, "
                .. "so the saved file stays small. 0 = keep forever (the store is still capped)."),
            logLevel = { type = "select", name = "Log detail", order = nextOrder(), width = 1.5,
                desc = "What the addon log keeps (/wtd log). Developer mode always keeps everything.",
                values = { "Errors only", "Errors and warnings", "Everything" },
                get = function() return ns.db.logLevel or 2 end,
                set = function(_, v) ns.Config:Set({ "logLevel" }, v) end },
        },
    }
end

function Options:DeveloperTable()
    order = 0
    return {
        type = "group", name = "Developer",
        args = {
            intro = note("Diagnostics and model tuning. Leave these alone unless you're working on the addon. "
                .. "Shift-click the icon or /wtd log opens the log."),
            hDiag = header("Diagnostics"),
            devMode = check("Developer mode", { "devMode" }, "Log button, automatic API probes, bar/performance log lines."),
            button = check("Show log button", { "button", "shown" }),
            debug = check("Verbose debug logging", { "debug" }),
            probe = check("Auto-probe secret values on combat start", { "autoProbe" }),
            hModel = header("Model"),
            window = range("Average of last N values", { "sampleWindow" }, 1, 50, 1),
            prior = range("Prior weight (shrinkage)", { "priorWeight" }, 0, 50, 1),
            attrib = range("Cast->HP attribution window (s)", { "attributionWindow" }, 0.1, 2, 0.05),
            hExp = header("Experimental"),
            guesses = check("Show casts with no data (level guess)", { "showGuesses" }),
            assume = check("Unknown attacker: assume mobs in combat hit me", { "assumeMobsAttackMe" }),
            armor = check("Armor model for melee (Classic formula)", { "armorModel" }),
            silence = check("Drop my DoT when 2 ticks change no health (heuristic)", { "dotSilence" }),
            pvpArmor = check("Enemy player defenses: armor groups + class modifiers (my hits)", { "pvpArmor" }),
            standalone = check("Standalone bars instead of unit frames (reload)", { "standaloneBar" }),
            hTodo = header("Not implemented yet"),
            focus = check("Focus", { "units", "focus" }),
        },
    }
end

local function build()
    local LS = LibStub
    local reg = LS and LS("AceConfigRegistry-3.0", true)
    local dialog = LS and LS("AceConfigDialog-3.0", true)
    if not reg or not dialog then
        ns.Log:Warn("options", "Ace3 not loaded, options page unavailable")
        return
    end
    reg:RegisterOptionsTable("WhatTheDamage", function() return Options:GeneralTable() end)
    reg:RegisterOptionsTable("WhatTheDamage-Dev", function() return Options:DeveloperTable() end)
    local _, id = dialog:AddToBlizOptions("WhatTheDamage", "WhatTheDamage?")
    Options.devCategory = select(2, dialog:AddToBlizOptions("WhatTheDamage-Dev", "Developer", "WhatTheDamage?"))
    Options.categoryID = id
    Options.reg = reg
end

function Options:Open()
    if self.categoryID and Settings and Settings.OpenToCategory then
        Settings.OpenToCategory(self.categoryID)
    elseif LibStub and LibStub("AceConfigDialog-3.0", true) then
        LibStub("AceConfigDialog-3.0"):Open("WhatTheDamage")
    end
end

-- keep the open page in sync when something else changes a setting
ns:On("ID_CONFIG_CHANGED", function()
    if Options.reg then Options.reg:NotifyChange("WhatTheDamage"); Options.reg:NotifyChange("WhatTheDamage-Dev") end
end)

ns:On("ID_LOGIN", build)
