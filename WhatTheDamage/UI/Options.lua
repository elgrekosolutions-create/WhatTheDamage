-- Options: Game Menu > Options > AddOns > WhatTheDamage?  (built with AceConfig-3.0)
--   General    — what a normal user needs: where to show, what to predict, how it looks, sharing
--   Developer  — diagnostics, saved data, bar alignment fixes, timing/model tuning, experimental switches
-- Every option is a config path into ns.db (see Config:Get/Set); the table below is pure data,
-- so the sim can check it without the Ace libraries. While a page is open, UI/Preview.lua draws
-- example segments on the player/target bars that follow the settings live.
local _, ns = ...

local Options = {}
ns.Options = Options

local WINDOW = "WhatTheDamage-Window" -- our movable options window (both pages as tabs)
Options.WINDOW = WINDOW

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

local function trim(s) return ((s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end

--- Custom chat channels we're in (world channels like General/Trade left out), as select values.
--- Channels ticked earlier but not joined now stay listed, so they can be unticked.
function Options:ChannelValues()
    local vals, server = {}, {}
    if EnumerateServerChannels then
        for _, name in ipairs({ EnumerateServerChannels() }) do server[name] = true end
    end
    local list = GetChannelList and { GetChannelList() } or {}
    for i = 1, #list, 3 do
        local name = list[i + 1]
        if type(name) == "string" and not server[name] then vals[name] = name end
    end
    for name, on in pairs(ns.db.share.channels or {}) do
        if on and not vals[name] then vals[name] = name .. " |cff888888(not joined)|r" end
    end
    return vals
end

--- Where "Send now" sends: { { kind, target }, ... } from the ticked targets.
function Options:ShareTargets()
    local s, list = ns.db.share, {}
    if s.to.group then list[#list + 1] = { "group" } end
    if s.to.guild then list[#list + 1] = { "guild" } end
    if s.to.player and trim(s.player) ~= "" then list[#list + 1] = { "whisper", trim(s.player) } end
    if s.to.channel then
        local names = {}
        for name, on in pairs(s.channels or {}) do if on then names[#names + 1] = name end end
        table.sort(names)
        for _, name in ipairs(names) do list[#list + 1] = { "channel", name } end
    end
    return list
end

local function setIn(path, key, v)
    local t = ns.Config:Get(path) or {}
    t[key] = v and true or nil
    ns.Config:Set(path, t)
end

local ROW_NAMES = { player = "Me", pet = "My pet", party = "Party", raid = "Raid",
    allies = "Other friendlies", enemies = "Enemies" }
local ROW_DESC = {
    player = "Your own casts on your target, your auto-attacks, DoTs and HoTs.",
    pet = "Your pet's attacks on your target.",
    party = "Your party members' casts and DoTs on your target.",
    raid = "Your raid members' casts and DoTs on your target.",
    allies = "Friendly players not in your group.",
    enemies = "Mobs and enemy players: their casts, auto-attacks and DoTs on you and your group, and mob heals.",
}
local COL_NAMES = { casts = "Casts", autos = "Auto-attacks", dots = "DoTs", hots = "HoTs / heals" }
local LABEL_W, CELL_W = 0.75, 0.6

--- Source x type grid of toggles (profile.show). AceConfig has no table widget: one row of fixed-width
--- cells per source, a full-width empty line ending each row. Cells not predicted yet are greyed.
local ON_DESC = {
    player = "Shown on your own health bar.",
    pet = "Shown on your pet's and groupmates' pets' bars.",
    party = "Shown on party frames.",
    raid = "Shown on raid frames.",
    allies = "Friendly players and NPCs outside your group (target bar, friendly nameplates).",
    enemies = "Your hostile target and enemy nameplates.",
}

function Options:GridGroup(title, path, done, descs, verb)
    local args = {}
    local function cell(key, w, name)
        args[key] = { type = "description", name = name or "", order = nextOrder(), width = w, fontSize = "medium" }
    end
    cell("h_", LABEL_W)
    for _, col in ipairs(ns.Config.SHOW_COLS) do cell("h" .. col, CELL_W, "|cffffd100" .. COL_NAMES[col] .. "|r") end
    cell("hbr", "full")
    for _, row in ipairs(ns.Config.SHOW_ROWS) do
        cell(row .. "_", LABEL_W, ROW_NAMES[row])
        for _, col in ipairs(ns.Config.SHOW_COLS) do
            local ok = done[row] and done[row][col]
            args[row .. col] = { type = "toggle", order = nextOrder(), width = CELL_W,
                name = ok and "" or "|cff666666n/a|r",
                desc = ok and (COL_NAMES[col] .. " " .. verb .. " " .. ROW_NAMES[row] .. ". " .. descs[row])
                    or "Not predicted yet.",
                disabled = not ok,
                get = function() local r = ns.db[path][row]; return ok and (r == nil or r[col] ~= false) or false end,
                set = function(_, v) ns.Config:Set({ path, row, col }, v and true or false) end }
        end
        cell(row .. "br", "full")
    end
    return { type = "group", inline = true, name = title, order = nextOrder(), args = args }
end

function Options:GeneralTable()
    order = 0
    local share = ns.db.share
    return {
        type = "group", name = "WhatTheDamage? " .. tostring(ns.version),
        args = {
            intro = note("Shows predicted damage and healing on health bars: enemy casts, DoTs and auto-attacks on "
                .. "you, your own casts, DoTs, auto-attacks and HoTs on your target, and in your ability tooltips."),
            window = { type = "execute", name = "Movable window", order = nextOrder(),
                desc = "Open these options in a window you can drag aside, to watch the preview on your bars.",
                hidden = function() return ns.Preview:WindowOpen() end,
                func = function() Options:Open() end },
            minimap = check("Minimap button", { "minimap", "shown" }, nil, 1.2),
            preview = check("Preview on my bars while this page is open", { "preview" },
                "Your health bar (and your target's, if you have one) shows example predictions that follow "
                    .. "these settings as you change them. Out of combat only.", "full"),
            hShow = header("Show on"),
            enabled = check("Enabled", { "enabled" }),
            player = check("My health bar (incoming damage)", { "units", "player" }),
            target = check("Target health bar (my + allies' damage)", { "units", "target" }),
            plates = check("Nameplates (target + friendly with my HoTs)", { "units", "nameplates" }),
            party = check("Party frames (my HoTs, enemy hits on them)", { "units", "party" }),
            pets = check("Pets (incoming damage + my HoTs)", { "units", "pets" }),
            raid = check("Raid frames (my HoTs)", { "units", "raid" }),
            hWhat = header("What to predict"),
            grid = Options:GridGroup("Outgoing: damage and healing FROM", "show", ns.Config.SHOW_DONE, ROW_DESC, "from"),
            gridOn = Options:GridGroup("Incoming: damage and healing ON", "showOn", ns.Config.SHOW_ON_DONE, ON_DESC, "on"),
            allyHits = check("Groupmates: also guess their next hit from earlier fights", { "showAllyHits" },
                "One hit of each groupmate's main damage ability on the mob they target, even when no cast is seen."),
            enemyAll = check("Enemy players: every one with a nameplate, not only my target / focus", { "enemyHitsAll" }),
            abilityTip = check("Preview an ability on hover", { "abilityTooltip" },
                "Hovering one of your abilities shows what one cast would do on your target's health bar"
                    .. " (on yours for heals without a friendly target)."),
            mana = check("Mana prediction on my mana bar", { "manaPrediction" },
                "Evocation / Innervate regeneration still to come, and on hover: mana potions, mana gems, Life Tap and"
                    .. " the hovered spell's mana cost."),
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
                .. "Both off: the flat cast color."),
            dotIcon = check("Spell icon for DoTs", { "colors", "dotIcon" }),
            castIcon = check("Spell icon when class unknown", { "colors", "castIcon" }),
            debuffColor = check("Debuff type color for enemy DoTs", { "colors", "useDebuffColor" }),
            hShare = header("Share learned data"),
            shareNote = note("Send what you learned to other players who use the addon. They add what they don't "
                .. "know yet; data anyone learned themselves is never overwritten. Your own spells are not sent "
                .. "(they depend on your gear). Works out of combat."),
            send = {
                type = "group", inline = true, name = "Send", order = nextOrder(),
                args = {
                    to = { type = "multiselect", name = "Send to", order = nextOrder(), width = "full",
                        values = { group = "Party / raid", guild = "Guild", player = "A player", channel = "Channels" },
                        get = function(_, k) return share.to[k] and true or false end,
                        set = function(_, k, v) setIn({ "share", "to" }, k, v) end },
                    player = { type = "input", name = "Player", order = nextOrder(), width = 1.2,
                        dialogControl = "WTD_NameInput",
                        desc = "Start typing: friends, guild and group members are suggested.",
                        hidden = function() return not share.to.player end,
                        get = function() return share.player end,
                        set = function(_, v) ns.Config:Set({ "share", "player" }, trim(v)) end },
                    channels = { type = "multiselect", name = "Channels", order = nextOrder(), width = "full",
                        desc = "Custom channels you have joined.",
                        hidden = function() return not share.to.channel end,
                        values = function() return Options:ChannelValues() end,
                        get = function(_, k) return share.channels[k] and true or false end,
                        set = function(_, k, v) setIn({ "share", "channels" }, k, v) end },
                    noChannels = { type = "description", order = nextOrder(), fontSize = "medium",
                        name = "|cff888888You haven't joined a custom channel (/join <name>).|r",
                        hidden = function() return not share.to.channel or next(Options:ChannelValues()) ~= nil end },
                    go = { type = "execute", name = "Send now", order = nextOrder(),
                        disabled = function() return #Options:ShareTargets() == 0 end,
                        func = function() ns.Share:SendMany(Options:ShareTargets()) end },
                },
            },
            receive = {
                type = "group", inline = true, name = "Receive", order = nextOrder(),
                args = {
                    accGroup = check("From party / raid", { "share", "accept", "group" }, nil, 1.2),
                    accGuild = check("From guild", { "share", "accept", "guild" }, nil, 1.2),
                    accWhisper = check("Whispers from friends, guild, group and my share partner",
                        { "share", "accept", "whisper" }),
                    accStrangers = check("Also whispers from strangers", { "share", "accept", "strangers" }),
                    accChannel = check("From custom channels (anyone in them)", { "share", "accept", "channel" }),
                },
            },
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
            devMode = check("Developer mode", { "devMode" }, "Log access, automatic API probes, bar/performance log lines."),
            logLines = { type = "range", name = "Log size (developer mode)", order = nextOrder(), width = 1.5,
                desc = "Lines the log keeps in developer mode. "
                    .. "About 18000 per hour of battleground or dungeon play; "
                    .. "100000 lines is about 20 MB of saved variables (slower /reload and logout).",
                min = 3000, max = 200000, step = 1000, bigStep = 5000,
                hidden = function() return not ns.devInstall end,
                get = function() return ns.db.logLines or 60000 end,
                set = function(_, v) ns.Config:Set({ "logLines" }, v) end },
            debug = check("Verbose debug logging", { "debug" }),
            probe = check("Auto-probe secret values on combat start", { "autoProbe" }),
            logLevel = { type = "select", name = "Log detail", order = nextOrder(), width = 1.5,
                desc = "What the addon log keeps (/wtd log). Developer mode always keeps everything.",
                values = { "Errors only", "Errors and warnings", "Everything" },
                get = function() return ns.db.logLevel or 2 end,
                set = function(_, v) ns.Config:Set({ "logLevel" }, v) end },
            hData = header("Saved data"),
            keepDays = range("Forget data not seen for (days)", { "keepDays" }, 0, 1095, 15,
                "Learned values, shared copies and remembered players unseen this long are dropped at login, "
                .. "so the saved file stays small. 0 = keep forever (the store is still capped)."),
            hNudge = header("Bar alignment"),
            nudgeNote = note("Bars are positioned automatically. These are only for when that fails."),
            nudgePX = range("Player bar: move right (px)", { "nudge", "player", "x" }, -20, 20, 1),
            nudgePY = range("Player bar: move up (px)", { "nudge", "player", "y" }, -20, 20, 1),
            nudgeTX = range("Target bar: move right (px)", { "nudge", "target", "x" }, -20, 20, 1),
            nudgeTY = range("Target bar: move up (px)", { "nudge", "target", "y" }, -20, 20, 1),
            inset = range("Shrink drawing inside the bar (px)", { "barInset" }, 0, 10, 1),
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

--- One-time move of the old single channel name into the channel multi-select.
function Options:MigrateShare()
    local share = ns.db.share
    share.to = share.to or { group = true }
    share.channels = share.channels or {}
    if share.channel and share.channel ~= "" then
        share.channels[share.channel] = true
        share.to.channel = true
        share.channel = ""
    end
end

local built = false
local function build()
    if built then return end
    built = true
    Options:MigrateShare()
    local LS = LibStub
    local reg = LS and LS("AceConfigRegistry-3.0", true)
    local dialog = LS and LS("AceConfigDialog-3.0", true)
    if not reg or not dialog then
        ns.Log:Warn("options", "Ace3 not loaded, options page unavailable")
        return
    end
    reg:RegisterOptionsTable("WhatTheDamage", function() return Options:GeneralTable() end)
    reg:RegisterOptionsTable("WhatTheDamage-Dev", function() return Options:DeveloperTable() end)
    reg:RegisterOptionsTable(WINDOW, function() return Options:WindowTable() end)
    dialog:SetDefaultSize(WINDOW, 720, 640)
    local frame, id = dialog:AddToBlizOptions("WhatTheDamage", "WhatTheDamage?")
    local devFrame, devID = dialog:AddToBlizOptions("WhatTheDamage-Dev", "Developer", "WhatTheDamage?")
    Options.devCategory = devID
    Options.categoryID = id
    Options.reg = reg
    ns.Preview:Watch(frame)
    ns.Preview:Watch(devFrame)
end

--- Both pages as tabs, for our own movable window (the game's settings panel can't be moved, so the
--- preview on the bars behind it couldn't be seen).
function Options:WindowTable()
    local g, d = self:GeneralTable(), self:DeveloperTable()
    g.name, g.order = "General", 1
    d.order = 2
    return { type = "group", name = "WhatTheDamage? " .. tostring(ns.version), childGroups = "tab",
        args = { general = g, developer = d } }
end

--- Open the options in our own draggable window (minimap right-click, /wtd options, Options buttons).
function Options:Open()
    build() -- opened before the delayed login build ran
    local dialog = LibStub and LibStub("AceConfigDialog-3.0", true)
    if dialog and self.reg then
        if dialog.OpenFrames and dialog.OpenFrames[WINDOW] then dialog:Close(WINDOW) return end
        if SettingsPanel and SettingsPanel:IsShown() then HideUIPanel(SettingsPanel) end
        dialog:Open(WINDOW)
    elseif self.categoryID and Settings and Settings.OpenToCategory then
        Settings.OpenToCategory(self.categoryID)
    end
end

-- keep the open page in sync when something else changes a setting
ns:On("ID_CONFIG_CHANGED", function()
    if Options.reg then
        Options.reg:NotifyChange("WhatTheDamage"); Options.reg:NotifyChange("WhatTheDamage-Dev")
        Options.reg:NotifyChange(WINDOW)
    end
end)

-- joining/leaving a channel changes the channel list
ns:On("CHANNEL_UI_UPDATE", function()
    if Options.reg then Options.reg:NotifyChange("WhatTheDamage"); Options.reg:NotifyChange(WINDOW) end
end)

ns:On("ID_LOGIN", function() C_Timer.After(0.5, build) end) -- not in the login frame (perf: login spike 12-07)
