-- Colors: single place that decides a segment's look. Returns r, g, b, a, icon.
-- When `icon` is non-nil the overlay draws a zoomed crop of the spell icon in the segment
-- (addons can't read pixels, so this is how we get the icon's dominant color) tinted with r,g,b,a.
--
-- Options (ns.db.colors):
--   useClassColor   casts from units with a readable class use the class color
--   spellColor      each spell gets its own look, the same every time (from its spell ID):
--                   with class color = a lighter/darker shade of it; alone = its own hue.
--                   Neither on = the flat color (myCast / allyCast).
--   castIcon        casts whose class is unknown use their spell icon
--   dotIcon         DoTs use their spell icon (so a DoT never looks like a hardcast)
--   useDebuffColor  enemy DoTs without an icon use the debuff type color (magic/curse/...)
local _, ns = ...

local Colors = {}
ns.Colors = Colors

local function cfg(c) return c.r, c.g, c.b, c.a end

local function classColor(class, alpha, dim)
    local cc = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
    if not cc then return nil end
    dim = dim or 0.75
    return cc.r * dim, cc.g * dim, cc.b * dim, alpha
end

-- Each spell gets a slot the first time it is drawn, saved in WhatTheDamageDB.spellLook[spellID],
-- so the same spell always looks the same and the first spells never share a look.
local function slotOf(id)
    local look = ns.store and ns.store.spellLook
    if not look then return 0 end
    local i = look[id]
    if not i then
        i = 0
        for _ in pairs(look) do i = i + 1 end
        look[id] = i
    end
    return i
end

local function hsv(h, s, v)
    local i = math.floor(h * 6)
    local f = h * 6 - i
    local p, q, t = v * (1 - s), v * (1 - f * s), v * (1 - (1 - f) * s)
    i = i % 6
    if i == 0 then return v, t, p elseif i == 1 then return q, v, p elseif i == 2 then return p, v, t
    elseif i == 3 then return p, q, v elseif i == 4 then return t, p, v end
    return v, p, q
end

-- Shades of the class color: <0 = darker (x(1+k)), >0 = lighter (blend toward white). Order
-- alternates so neighbouring slots differ a lot.
local SHADES = { 0, -0.45, 0.5, -0.25, 0.25, -0.6, 0.7 }
local function shade(r, g, b, id)
    local k = SHADES[slotOf(id) % #SHADES + 1]
    if k < 0 then return r * (1 + k), g * (1 + k), b * (1 + k) end
    return r + (1 - r) * k, g + (1 - g) * k, b + (1 - b) * k
end

--- Own hue for this spell (no class color): golden-ratio steps, so any run of slots is spread out.
local function spellHue(id)
    return hsv((slotOf(id) * 0.618034) % 1, 0.65, 0.95)
end

--- Cast record (incoming enemy cast or outgoing friendly cast).
function Colors:ForCast(rec)
    local c = ns.db.colors
    local fixed = rec.friendly and (rec.unit == "player" and c.myCast or c.allyCast) or c.npc
    local dim = rec.unit == "player" and 1 or (rec.friendly and 0.75 or 0.7)
    local perSpell = c.spellColor and rec.friendly and rec.spellID
    if c.useClassColor and rec.src and (rec.friendly or rec.src.isPlayer) then
        local r, g, b, a = classColor(rec.src.class, fixed.a, dim)
        if r then
            if perSpell then r, g, b = shade(r, g, b, rec.spellID) end
            return r, g, b, a, nil
        end
    end
    if perSpell then
        local r, g, b = spellHue(rec.spellID)
        return r * dim, g * dim, b * dim, fixed.a, nil
    end
    if c.castIcon and rec.icon then return 1, 1, 1, fixed.a, rec.icon end
    return fixed.r, fixed.g, fixed.b, fixed.a, nil
end

function Colors:ForMelee()
    local r, g, b, a = cfg(ns.db.colors.melee)
    return r, g, b, a, nil
end

--- DoT: aura copy (Track/Auras) or own-dot record (Track/OwnDots); needs .origin and .icon.
function Colors:ForDot(dot)
    local c = ns.db.colors
    local fixed = dot.origin == "mine" and c.myDot or (dot.origin == "ally" and c.allyDot or c.dot)
    if c.dotIcon and dot.icon then return 1, 1, 1, fixed.a, dot.icon end
    if dot.origin == "mine" then return fixed.r, fixed.g, fixed.b, fixed.a, nil end
    if dot.origin == "ally" then
        if c.useClassColor and dot.sourceUnit then
            local _, class = UnitClass(dot.sourceUnit)
            local r, g, b, a = classColor(ns.Secret.Str(class), fixed.a)
            if r then return r, g, b, a, nil end
        end
        return fixed.r, fixed.g, fixed.b, fixed.a, nil
    end
    if c.useDebuffColor and dot.dispelName and DebuffTypeColor and DebuffTypeColor[dot.dispelName] then
        local d = DebuffTypeColor[dot.dispelName]
        return d.r, d.g, d.b, fixed.a, nil
    end
    return fixed.r, fixed.g, fixed.b, fixed.a, nil
end
