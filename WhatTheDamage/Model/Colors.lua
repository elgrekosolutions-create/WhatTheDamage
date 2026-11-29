-- Colors: single place that decides a segment's look. Returns r, g, b, a, icon.
-- When `icon` is non-nil the overlay draws a zoomed crop of the spell icon in the segment
-- (addons can't read pixels, so this is how we get the icon's dominant color) tinted with r,g,b,a.
--
-- Options (ns.db.colors):
--   useClassColor   casts from units with a readable class use the class color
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

--- Cast record (incoming enemy cast or outgoing friendly cast).
function Colors:ForCast(rec)
    local c = ns.db.colors
    local fixed = rec.friendly and (rec.unit == "player" and c.myCast or c.allyCast) or c.npc
    local dim = rec.unit == "player" and 1 or (rec.friendly and 0.75 or 0.7)
    if c.useClassColor and rec.src and (rec.friendly or rec.src.isPlayer) then
        local r, g, b, a = classColor(rec.src.class, fixed.a, dim)
        if r then return r, g, b, a, nil end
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
