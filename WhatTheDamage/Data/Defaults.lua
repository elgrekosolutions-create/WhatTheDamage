-- Defaults: profile settings. Shaped for the generalized version (all unit groups),
-- even though only "player" is implemented in the first release.
local _, ns = ...

ns.Defaults = {
    schema = 7, -- (unused: Config.lua SCHEMA)
    profile = {
        enabled = true,
        devMode = false,        -- log button, auto probes, bar/perf log lines (Options > Developer)
        debug = false,          -- verbose per-event log lines
        logLevel = 2,           -- 1 errors, 2 + warnings, 3 + info (devMode always logs everything)
        keepDays = 365,         -- forget learned data not seen for this many days (0 = never; Prune)
        autoProbe = true,       -- run the secret-value probe on combat start / encounter start
        units = {
            player = true,
            target = true,      -- your + allies' casts and DoTs on your target
            focus = false,
            party = true,       -- party frames: my HoTs
            raid = true,        -- raid frames: my HoTs
            pets = true,        -- my pet + party/raid pets: incoming casts, melee, my HoTs
            nameplates = true,  -- target's predictions also on the target's nameplate
        },
        sampleWindow = 20,      -- average of the last N hits
        minSamples = 3,         -- below this, blend toward the prior
        priorWeight = 5,        -- shrinkage strength of the prior
        attributionWindow = 0.4,-- seconds between a cast landing and the HP drop
        showText = true,
        showNet = true,               -- net HP change (HoTs + shields - DoTs) inside the bar
        textOffsetX = 40,             -- px right of the health bar (clears the player frame border)
        barInset = 0,                 -- px to shrink the drawn area inside the health bar (fine-tune spill)
        travelTime = 1.5,             -- s max a finished cast waits for its hit (max-range casts land in ~1.2s)
        nudge = { player = { x = 0, y = 0 }, target = { x = 0, y = 0 } }, -- px fix for a misaligned bar
        hitLinger = 0.4,              -- s a cast segment stays after its hit is seen (the HP bar moves first)
        flightBias = 0.1,             -- s added to learned flight times (missiles step off after the HP bar)
        flightFade = 0.7,             -- alpha a pinned segment fades to over the spell's flight (1 = no fade)
        minSegPx = 3,                 -- don't draw a damage segment narrower than this (px; raid bosses)
        separators = true,            -- thin dark line between segments
        detectMisses = true,          -- UNIT_COMBAT miss/resist/immune removes the cast + DoT (reload)
        showGuesses = false,          -- casts with no learned data and no readable rank: level-based guess
        dotSilence = false,           -- drop my DoT after 2 due ticks with no target health event (heuristic)
        pvpArmor = false,             -- my physical hits on enemy players scaled by armor group, learned per group
        armorModel = true,            -- rescale melee by armor (Classic formula, unconfirmed for Forever)
        -- what to predict, by SOURCE (row) x TYPE (column); read with ns.Show(row, col) (Options grid, user 12-07).
        -- party/raid/allies = groupmates and ungrouped friendly players; pet = my pet. Cells the model can't
        -- predict yet are greyed in Options (ns.Config.SHOW_DONE).
        show = {
            player = { casts = true, autos = true, dots = true, hots = true },
            pet = { casts = true, autos = true, dots = true, hots = true },
            party = { casts = true, autos = true, dots = true, hots = true },
            raid = { casts = true, autos = true, dots = true, hots = true },
            allies = { casts = true, autos = true, dots = true, hots = true },
            enemies = { casts = true, autos = true, dots = true, hots = true },
        },
        -- ...and by RECEIVER (who takes it): ns.ShowOn(row, col), same rows/cols. A segment is drawn only when
        -- both its source cell and its receiver cell are on (Estimator:Predict filters by receiver).
        showOn = {
            player = { casts = true, autos = true, dots = true, hots = true },
            pet = { casts = true, autos = true, dots = true, hots = true },
            party = { casts = true, autos = true, dots = true, hots = true },
            raid = { casts = true, autos = true, dots = true, hots = true },
            allies = { casts = true, autos = true, dots = true, hots = true },
            enemies = { casts = true, autos = true, dots = true, hots = true },
        },
        abilityTooltip = true,        -- hovering my ability: its damage/healing drawn on the target\'s bars
        manaPrediction = true,        -- mana bar: potions/gems/Life Tap on hover, Evocation/Innervate, hovered spell's cost
        showAllyHits = false,         -- + groupmates' guessed next hit (Providers/Players; off by default, user 12-04)
        enemyHitsAll = false,         -- ...unless this is on: every enemy player with a nameplate
        exceptions = {},              -- [exception id] = "on" | "off" (default auto: detected per character, Model/Exceptions.lua)
        assumeMobsAttackMe = true,    -- when target/threat is unreadable, count in-combat hostile mobs
        standaloneBar = false,  -- force our own bar even if a player frame is found
        colors = {
            npc = { r = 0.85, g = 0.10, b = 0.10, a = 0.75 },
            dot = { r = 0.55, g = 0.20, b = 0.75, a = 0.75 },
            melee = { r = 0.95, g = 0.55, b = 0.10, a = 0.70 },
            myCast = { r = 1.00, g = 0.85, b = 0.20, a = 0.80 },   -- fallback if class color off
            allyCast = { r = 0.40, g = 0.70, b = 1.00, a = 0.70 },
            myDot = { r = 1.00, g = 0.60, b = 0.10, a = 0.75 },
            allyDot = { r = 0.30, g = 0.55, b = 0.95, a = 0.70 },
            hot = { r = 0.15, g = 0.85, b = 0.30, a = 0.65 },
            manaGain = { r = 0.45, g = 0.75, b = 1.00, a = 0.70 }, -- mana bar: predicted gain
            manaCost = { r = 0.05, g = 0.10, b = 0.35, a = 0.85 }, -- mana bar: hovered spell's cost
            useClassColor = true,   -- player attackers use their class color
            spellColor = true,      -- each of our/allies' spells its own shade (with class color) or hue
            useDebuffColor = true,  -- enemy DoTs without icon use the debuff type color
            castIcon = true,        -- casts with unknown class use their spell icon
            dotIcon = true,         -- DoTs use their spell icon (never look like a hardcast)
        },
        minimap = { shown = true, angle = 225 },  -- round button on the minimap edge
        -- data sharing: accept data other players send from these channels (custom channels: strangers)
        share = { accept = { whisper = true, strangers = false, group = true, guild = true, channel = false }, channel = "", player = "",
            to = { group = true }, channels = {} }, -- Options: send targets + custom channels (multi-select)
        preview = true,         -- example segments on your bars while the options page is open
        explorer = { point = "CENTER", x = 0, y = 0 },
        bar = { point = "CENTER", x = 0, y = -240 },          -- standalone player bar
        targetBar = { point = "CENTER", x = 0, y = -265 },    -- standalone target bar
        logWindow = { point = "CENTER", x = 0, y = 0 },
    },
}
