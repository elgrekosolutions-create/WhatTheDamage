-- Preview: while the options page is open (and out of combat), the player and target bars show
-- example segments built from the CURRENT settings (colors, icons, auto-attacks, HoTs, text...),
-- so every toggle shows its effect right away. Estimator:Predict returns these instead of real data.
local _, ns = ...

local Preview = { shown = 0 }
ns.Preview = Preview

local ICON = { shadowBolt = 136197, corruption = 136118, fireball = 135812, rejuv = 136081, smite = 135924 }

--- Our movable options window (Options:Open) is open.
function Preview:WindowOpen()
    local dialog = LibStub and LibStub("AceConfigDialog-3.0", true)
    return dialog and dialog.OpenFrames and ns.Options and dialog.OpenFrames[ns.Options.WINDOW] ~= nil or false
end

--- Is the preview drawn on `unit` right now?
function Preview:Active(unit)
    return (self.shown > 0 or self:WindowOpen()) and ns.db and ns.db.preview and not InCombatLockdown()
        and (unit == "player" or unit == "target")
end

-- max HP for sizing: readable value, else a level-based guess (only the proportions matter)
local function maxHP(unit)
    local m = ns.Secret.Num(UnitHealthMax(unit))
    if m and m > 0 then return m end
    local lvl = ns.Secret.Num(UnitLevel(unit)) or 60
    return math.max(100, lvl * 70)
end

function Preview:Segments(unit)
    local out, E, C = {}, ns.Estimator, ns.Colors
    if not UnitExists(unit) then return out end
    local hp = maxHP(unit)
    local function add(frac, conf, kind, label, r, g, b, a, icon, rate)
        return E:Segment(out, hp * frac, conf, kind, label, r, g, b, a, icon, rate)
    end
    local _, myClass = UnitClass("player")
    myClass = ns.Secret.Str(myClass)
    if unit == "player" then
        local r, g, b, a, icon = C:ForCast({ friendly = false, src = {}, spellID = 686, icon = ICON.shadowBolt })
        if ns.Show("enemies", "casts") then add(0.16, 1, "cast", "Preview: enemy cast", r, g, b, a, icon) end
        r, g, b, a, icon = C:ForDot({ origin = "enemy", icon = ICON.corruption, dispelName = "Magic" })
        if ns.Show("enemies", "dots") then add(0.09, 0.6, "dot", "Preview: enemy DoT", r, g, b, a, icon, hp * 0.09 / 12) end
        if ns.Show("enemies", "autos") then
            r, g, b, a = C:ForMelee()
            add(0.06, 0.8, "melee", "Preview: auto-attack", r, g, b, a, nil, hp * 0.06 / 2)
        end
    else
        local r, g, b, a, icon = C:ForCast({ friendly = true, unit = "player", spellID = 133, icon = ICON.fireball,
            src = { class = myClass, isPlayer = true } })
        if ns.Show("player", "casts") then add(0.22, 1, "mycast", "Preview: my cast", r, g, b, a, icon) end
        if ns.Show("player", "autos") then
            r, g, b, a, icon = C:ForCast({ friendly = true, unit = "player", spellID = 6603, src = { class = myClass, isPlayer = true } })
            add(0.05, 0.8, "outgoing", "Preview: my auto-attack", r, g, b, a, icon)
        end
        if ns.Show("pet", "autos") then
            r, g, b, a, icon = C:ForCast({ friendly = true, unit = "player", spellID = 6603, src = { class = myClass, isPlayer = true } })
            add(0.04, 0.6, "outgoing", "Preview: pet attack", r, g, b, a, icon)
        end
        if ns.Show("player", "dots") then
            r, g, b, a, icon = C:ForDot({ origin = "mine", icon = ICON.corruption })
            add(0.10, 0.7, "dotmine", "Preview: my DoT", r, g, b, a, icon, hp * 0.10 / 12)
        end
        r, g, b, a, icon = C:ForCast({ friendly = true, unit = "party1", spellID = 585, icon = ICON.smite,
            src = { class = "PRIEST", isPlayer = true } })
        add(0.08, 0.5, "allycast", "Preview: ally cast", r, g, b, a, icon)
    end
    if ns.Show("player", "hots") then
        local c = ns.db.colors.hot
        local seg = add(0.12, 1, "hot", "Preview: my HoT", c.r, c.g, c.b, c.a, nil, hp * 0.12 / 12)
        if seg then seg.heal = true end
    end
    return out
end

--- Hook a options canvas frame: preview while it is shown.
function Preview:Watch(frame)
    if not frame or not frame.HookScript then return end
    frame:HookScript("OnShow", function() Preview.shown = Preview.shown + 1 end)
    frame:HookScript("OnHide", function() Preview.shown = math.max(0, Preview.shown - 1) end)
    if frame:IsShown() then Preview.shown = Preview.shown + 1 end
end
