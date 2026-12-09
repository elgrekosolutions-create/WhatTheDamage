local _, ns = ...

-- Tooltips in other client languages (user 12-09): the English parser (Priors.ParseText) reads words, so on a
-- German/French/Korean... client our spells' tooltips are read by NUMBER ORDER instead: Data/SpellText.lua
-- (generated from the client's own templates, tools/locale) says which number is the direct damage, the DoT,
-- the duration... and where each language puts it. Spells missing from it (or whose number count doesn't
-- match, e.g. another branch of a conditional text) give nothing, like an unreadable tooltip.
local T = {}
ns.SpellText = T

local ENGLISH = { enUS = true, enGB = true }
-- languages writing 1.234,5 (decimal comma); the others write 1,234.5
local DECIMAL_COMMA = { deDE = true, frFR = true, esES = true, esMX = true, ptBR = true, ruRU = true, itIT = true }

T.locale = GetLocale and GetLocale() or "enUS"
T.force = nil -- tests: read English tooltips the generated way too

function T:Active()
    return (self.force or not ENGLISH[self.locale]) and ns.SpellTextData ~= nil
end

--- The numbers of a tooltip in order (thousand separators dropped, decimal comma read).
function T.Numbers(text, locale)
    local out = {}
    -- thousands written with spaces in French/Russian (also no-break spaces)
    text = text:gsub("(%d)[ \194\160]+(%d%d%d)", "%1%2"):gsub("(%d)\226\128\175(%d%d%d)", "%1%2")
    for n in text:gmatch("%d[%d%.,]*") do
        n = n:gsub("[%.,]$", "")
        if DECIMAL_COMMA[locale] then
            n = n:gsub("%.(%d%d%d)", "%1"):gsub(",", ".")
        else
            n = n:gsub(",(%d%d%d)", "%1")
        end
        out[#out + 1] = tonumber(n)
    end
    return out
end

-- one language's tooltip numbers -> values by English slot (nil when they don't fit the template)
local function slotValues(e, text, locale)
    local order = e.L and e.L[locale]
    if order == false then return nil end
    local nums = T.Numbers(text, locale)
    if #nums ~= e.n then return nil end
    local v = {}
    for i = 1, e.n do v[order and order[i] or i] = nums[i] end
    if e.fix then for i, x in pairs(e.fix) do v[i] = x end end
    return v
end

local function fmt(x)
    if x == math.floor(x) then return tostring(math.floor(x)) end
    return tostring(x)
end

--- The ENGLISH text of our spell's tooltip with this client's live numbers in it (nil if unknown): the
--- English sentence readers (seal per hit, finisher rows, imbues, mana, item heals...) read it unchanged.
function T:English(spellID, text, locale)
    local e = ns.SpellTextData and ns.SpellTextData[spellID]
    if not (e and e.t and text) then return nil end
    local v = slotValues(e, text, locale or self.locale)
    if not v then return nil end
    return (e.t:gsub("{(%d+)}", function(k) return fmt(v[tonumber(k) + 1] or 0) end))
end

--- Parsed parts of our spell's tooltip `text` (same shape as Priors.ParseText), or nil.
function T:Parse(spellID, text, locale)
    local e = ns.SpellTextData and ns.SpellTextData[spellID]
    if not e then return nil end
    if not next(e.f) and not e.b then return nil end -- the English parser finds nothing in it either
    local v = slotValues(e, text, locale or self.locale)
    if not v then return nil end
    local r = {}
    for f, c in pairs(e.f) do
        local x = c[1]
        for j = 2, #c, 2 do x = x + c[j + 1] * (v[c[j]] or 0) end
        r[f] = x
    end
    if e.b then for k, x in pairs(e.b) do r[k] = x end end
    r.weaponBased = r.weaponBased or false
    r.ranged = r.ranged or false
    r.drain = r.drain or false
    r.ramp = r.ramp or false
    r.heal = r.heal or false
    return r
end
