-- Hover preview (user 12-07): hovering one of OUR abilities (action bar, spellbook) draws what one cast would do
-- as a segment on the bars of whoever it would land on: target frame + target nameplate, and for a friendly
-- target its party/raid frame too. The tooltip text is left alone.
--   harmful spell, attackable target -> damage (ns.OwnSpellEstimate direct + DoT part; Rogue finishers at our
--                                       combo points via the class hooks)
--   helpful spell -> heal (myheal: learned, tooltip as the floor) or absorb shield, on an assistable target,
--                    else on us (self-cast)
-- Hover is seen through the Spell tooltip post-call; it ends when GameTooltip hides or shows something else.
-- Drawn as an Estimator provider, so the incoming grid and every bar option apply as to other segments.
local _, ns = ...

local Tip = {}
ns.AbilityTooltip = Tip

local CACHE_TTL = 0.2 -- short: combo points change a finisher's amount
local hover = nil     -- { id } while one of our spells is hovered

local function harmful(id)
    local f = C_Spell and C_Spell.IsSpellHarmful
    return f and ns.Secret.Bool(f(id)) == true
end

local function helpful(id)
    local f = C_Spell and C_Spell.IsSpellHelpful
    return f and ns.Secret.Bool(f(id)) == true
end

--- Damage of one cast of our spell on the target: direct, dot, conf (nil when nothing is known).
function Tip:Damage(id)
    local direct, conf = ns.OwnSpellEstimate(id, "target")
    local dot = 0
    local share = 1 - ns.Priors:DirectShare(id)
    local cDot = ns.Classes:Call("DotParts", id) -- finisher DoT at our combo points (Classes/Rogue)
    if cDot then
        dot = cDot
    elseif share > 0 then
        local perCast, dconf = ns.Samples:Expected("my:" .. id, ns.Priors:ForOwnSpell(id) or 0)
        dot = (perCast or 0) * share
        conf = math.max(conf or 0, dconf or 0)
    end
    direct = direct or 0
    if direct <= 0 and dot <= 0 then return nil end
    return direct, dot, conf
end

--- Healing of one cast (direct + HoT), or the absorb: amount, conf, isShield.
function Tip:Heal(id, unit)
    -- class quirks: Swiftmend heals for the HoT it consumes on that unit (Classes/Druid)
    local c, cconf = ns.Classes:Call("HealEstimate", id, unit or "player")
    if c then return c > 0 and c or nil, cconf or 0.5 end
    local shield = ns.Priors:OwnShield(id)
    if shield then return shield, 0, true end
    local tip = (ns.Priors:DirectHeal(id) or 0) + (ns.Priors:OwnHot(id) or 0)
    local learned, conf = ns.Samples:Expected("myheal:" .. id, tip)
    -- the meter counts effective healing only (overheal lowers it): the tooltip is the floor
    local amount = math.max(learned or 0, tip)
    if amount <= 0 then return nil end
    return amount, conf
end

--- What hovering `id` would draw: { unit = "target"|"player", amount, conf, heal, shield } or false.
local function compute(id)
    local hasTarget = UnitExists("target")
    local attackable = hasTarget and ns.Secret.Bool(UnitCanAttack("player", "target")) == true
    if harmful(id) then
        if not attackable then return false end
        local direct, dot, conf = Tip:Damage(id)
        if not direct then return false end
        return { unit = "target", amount = direct + dot, conf = conf or 0 }
    end
    if helpful(id) then
        local onTarget = hasTarget and not attackable and ns.Secret.Bool(UnitCanAssist("player", "target")) == true
        local amount, conf, shield = Tip:Heal(id, onTarget and "target" or "player")
        if not amount then return false end
        return { unit = onTarget and "target" or "player", amount = amount, conf = conf or 0, heal = true,
            shield = shield }
    end
    return false
end

local lastLogged = nil
local cached = ns.Util.Memo(function(id)
    local ok, r = pcall(compute, id)
    if not ok then ns.Log:ErrorOnce("hoverpreview", tostring(r)) return false end
    if id ~= lastLogged then -- one line per hovered spell: why it draws (or not)
        lastLogged = id
        local d, dot = nil, nil
        if harmful(id) then d, dot = Tip:Damage(id) end
        ns.Log:Info("hover", "spell", ns.Util.SpellName(id) or id, "harmful=" .. tostring(harmful(id)),
            "helpful=" .. tostring(helpful(id)), "target=" .. tostring(UnitExists("target")),
            "attackable=" .. tostring(ns.Secret.Bool(UnitCanAttack("player", "target"))),
            "direct=" .. tostring(d), "dot=" .. tostring(dot),
            "draw=" .. (r and (r.unit .. ":" .. math.floor(r.amount)) or "none"))
    end
    return r
end, CACHE_TTL)
Tip.Preview = cached

--- The spell being hovered (nil when none). Tests set it with Tip:SetHover.
function Tip:Hovered() return hover and hover.id end
--- The whole hover state: { id } for a spell, { item, amount (heal), bandage, mana, name } for an item; or nil.
function Tip:HoverState()
    if not hover or not (ns.db and ns.db.abilityTooltip) then return nil end
    return hover
end
function Tip:SetHover(id) hover = id and { id = id } or nil end

-- the hovered spell lands on `unit`'s bar? target frame / its plate / a group frame showing the same unit
local function landsOn(unit, dest)
    if unit == dest then return true end
    if unit:find("^nameplate%d") then return false end -- the target's plate draws through plate:target
    if dest == "target" and (unit:find("^party%d") or unit:find("^raid%d")) then
        return ns.Secret.Bool(UnitIsUnit(unit, "target")) == true
    end
    return false
end

local lastCollect = nil -- one log line per hovered thing and unit
ns.Estimator:Register({
    name = "hoverpreview",
    Collect = function(_, unit, _, out)
        if not hover or not ns.db.enabled or not ns.db.abilityTooltip then return end
        local p, name
        if hover.item then
            if not hover.amount then return end -- mana-only item: the mana bar shows it (Model/Mana)
            p = Tip.ItemPreview(hover.amount, hover.bandage)
            name = hover.name or (hover.bandage and "Bandage" or "Potion")
        else
            p = cached(hover.id)
            name = ns.Util.SpellName(hover.id) or "Spell"
        end
        local why = not p and "no preview" or not landsOn(unit, p.unit) and "not this unit"
            or not ns.Show("player", p.heal and "hots" or "casts") and "show grid off" or nil
        local logKey = tostring(hover.id or hover.item) .. unit
        if logKey ~= lastCollect and (unit == "target" or unit == "player") then
            lastCollect = logKey
            ns.Log:Info("hover", "collect", unit, name, why or ("drawn " .. tostring(p.amount)))
        end
        if why then return end
        local r, g, b, a
        if p.heal then
            local c = ns.db.colors.hot
            r, g, b, a = c.r, c.g, c.b, c.a
        else
            local _, class = UnitClass("player")
            r, g, b, a = ns.Colors:ForCast({ unit = "player", friendly = true, spellID = hover.id,
                src = { class = ns.Secret.Str(class), isPlayer = true } })
        end
        local kind = p.heal and (p.shield and "shield" or "hot") or "outgoing"
        local seg = ns.Estimator:Segment(out, p.amount, p.conf, kind, name, r, g, b, a)
        if seg then
            seg.preview = true
            if p.heal then seg.heal = true end
        end
    end,
})

------------------------------------------------------------------ items: bandages, healing potions, healthstones

--- Health one use of an item restores, from its "Use:" text (tooltip lines, else its spell's description):
--- "Heals 66 damage over 6 sec." (bandage), "Restores 70 to 90 health." (potion), "... 100 life" (healthstone).
--- amount, isBandage | nil. Mana-only items give nil.
function Tip.ParseItemHeal(text)
    if not text then return nil end
    text = text:gsub(",", "")
    local over = tonumber(text:match("[Hh]eals (%d+) damage over"))
    if over then return over, true end
    local lo, hi = text:match("(%d+) to (%d+) health")
    if not lo then lo, hi = text:match("(%d+) to (%d+) life") end
    if lo then return (tonumber(lo) + tonumber(hi)) / 2, false end
    local n = tonumber(text:match("[Rr]estores (%d+) health") or text:match("(%d+) life"))
    if n then return n, false end
    return nil
end

local function itemUseText(data, itemID)
    for _, line in ipairs(data and data.lines or {}) do
        local t = ns.Secret.Str(line.leftText)
        if t and t:find("^Use:") then return t end
    end
    local GetItemSpell = C_Item and C_Item.GetItemSpell
    if not GetItemSpell then return nil end
    local _, rawID = GetItemSpell(itemID)
    local spellID = ns.Secret.Num(rawID)
    return spellID and C_Spell and C_Spell.GetSpellDescription and ns.Secret.Str(C_Spell.GetSpellDescription(spellID))
end

--- Preview of one use of an item: bandages on a friendly target (else us), potions always on us.
local function itemPreview(amount, bandage)
    local onTarget = bandage and UnitExists("target") and ns.Secret.Bool(UnitCanAttack("player", "target")) ~= true
        and ns.Secret.Bool(UnitCanAssist("player", "target")) == true
    return { unit = onTarget and "target" or "player", amount = amount, conf = 0, heal = true }
end
Tip.ItemPreview = itemPreview

--- Tests / tooltip hook: hovering item `itemID` whose use heals `amount` (bandage or not).
function Tip:SetItemHover(itemID, amount, bandage, mana)
    if not itemID or not (amount or mana) then hover = nil return end
    local GetName = C_Item and C_Item.GetItemNameByID
    hover = { item = itemID, amount = amount, bandage = bandage, mana = mana,
        name = GetName and ns.Secret.Str(GetName(itemID)) or nil }
end

local function onItem(tooltip, data)
    if tooltip ~= GameTooltip then return end
    local itemID = data and ns.Secret.Num(data.id)
    local text = itemID and itemUseText(data, itemID)
    local amount, bandage = Tip.ParseItemHeal(text)
    Tip:SetItemHover(itemID, amount, bandage, ns.Mana.ParseGain(text)) -- mana potions / gems: Model/Mana
end

local lastRejected = nil
local lastType = nil -- devMode log: other tooltip kinds seen
local macroSpell
local lastSlot = nil -- devMode log: action slot hovered
--- One of our spells? IsPlayerSpell misses talent-granted / override spells (log 12-08: Arcane Blast,
--- Arcane Wrath never previewed), so also: known-or-overrides, the spellbook, or a spell we have cast.
function Tip.IsOurSpell(id)
    local S = ns.Secret
    if IsPlayerSpell and S.Bool(IsPlayerSpell(id)) then return true end
    if IsSpellKnownOrOverridesKnown and S.Bool(IsSpellKnownOrOverridesKnown(id)) then return true end
    local SB = C_SpellBook
    if SB and SB.IsSpellKnownOrInSpellBook and S.Bool(SB.IsSpellKnownOrInSpellBook(id)) then return true end
    if SB and SB.IsSpellInSpellBook and S.Bool(SB.IsSpellInSpellBook(id)) then return true end
    if ns.Samples:Get("my:" .. id) or ns.Samples:Get("mychanfull:" .. id) then return true end -- learned from our casts
    return ns.Casts:OwnCastIdByName(ns.Util.SpellName(id) or "") == id
end

-- the spell a tooltip shows when its data has no readable id: GameTooltip:GetSpell() (name, id)
local function tooltipSpell(tooltip)
    if not tooltip.GetSpell then return nil end
    local ok, _, id = pcall(tooltip.GetSpell, tooltip)
    return ok and ns.Secret.Num(id) or nil
end

-- a #showtooltip macro (user 12-08: Arcane Wrath, Fire Blast... are macros): the macro's spell
-- (GetMacroSpell on the macro id), else the spell named on the tooltip's title line
macroSpell = function(data)
    local S = ns.Secret
    local mid = S.Num(data.id)
    if mid and GetMacroSpell then
        local ok, sid = pcall(GetMacroSpell, mid)
        sid = ok and S.Num(sid)
        if sid then return sid end
    end
    local first = data.lines and data.lines[1]
    local name = first and S.Str(first.leftText)
    if not name or name == "" or not (C_Spell and C_Spell.GetSpellInfo) then return nil end
    local info = C_Spell.GetSpellInfo(name)
    return info and S.Num(info.spellID) or nil
end

Tip.MacroSpell = function(data) return macroSpell(data) end

--- Spell on action slot `slot`: the spell itself, or the spell a macro there casts now (GetMacroSpell).
function Tip.ActionSpell(slot)
    if not (slot and GetActionInfo) then return nil end
    local S = ns.Secret
    local kind, id = GetActionInfo(slot)
    kind, id = S.Str(kind), S.Num(id)
    if kind == "spell" then return id end
    if kind == "macro" and GetMacroSpell then
        -- id = macro index on classic-style clients; some clients give the spell straight away
        local ok, sid = pcall(GetMacroSpell, id)
        sid = ok and S.Num(sid) or nil
        if sid then return sid end
        if id and C_Spell and C_Spell.GetSpellInfo and C_Spell.GetSpellInfo(id) then return id end
    end
    return nil
end

local function onSpell(tooltip, data)
    if tooltip ~= GameTooltip then return end
    local id = (data and ns.Secret.Num(data.id)) or tooltipSpell(tooltip)
    hover = (id and Tip.IsOurSpell(id)) and { id = id } or nil
    if id and not hover and ns.db and ns.db.devMode and id ~= lastRejected then
        lastRejected = id
        ns.Log:Info("hover", "not our spell", ns.Util.SpellName(id) or "?", id)
    end
end

ns:On("ID_LOGIN", function()
    local P = TooltipDataProcessor
    if P and P.AddTooltipPostCall and Enum and Enum.TooltipDataType and Enum.TooltipDataType.Spell then
        P.AddTooltipPostCall(Enum.TooltipDataType.Spell, onSpell)
        -- any other tooltip content (items, units) or hiding ends the hover
        if Enum.TooltipDataType.Item then
            P.AddTooltipPostCall(Enum.TooltipDataType.Item, onItem)
        end
        if Enum.TooltipDataType.Unit then
            P.AddTooltipPostCall(Enum.TooltipDataType.Unit, function(t) if t == GameTooltip then hover = nil end end)
        end
        -- every other tooltip kind (log 12-08: Arcane Wrath, Arcane Missiles, Fire Blast, Cone of Cold never
        -- reached the Spell post-call): a spell shown under another type (macro, action, override) still counts
        if P.AllTypes then
            P.AddTooltipPostCall(P.AllTypes, function(t, data)
                if t ~= GameTooltip or not data then return end
                local ty = ns.Secret.Num(data.type)
                local T = Enum.TooltipDataType
                if ty == T.Spell or ty == T.Item or ty == T.Unit then return end
                local id = tooltipSpell(t) or macroSpell(data)
                if ns.db and ns.db.devMode and ty ~= lastType then
                    lastType = ty
                    ns.Log:Info("hover", "tooltip type", tostring(ty), "data id", tostring(ns.Secret.Num(data.id)),
                        "spell", tostring(id))
                end
                if id then onSpell(t, { id = id }) end
            end)
        end
        -- action buttons: a macro slot's spell (#showtooltip macros never reach the post-calls with a spell id,
        -- user 12-08); runs after Blizzard filled the tooltip, so it wins over whatever was set above
        if GameTooltip and hooksecurefunc and GameTooltip.SetAction then
            hooksecurefunc(GameTooltip, "SetAction", function(_, slot)
                local id = Tip.ActionSpell(slot)
                if ns.db and ns.db.devMode and slot ~= lastSlot then
                    lastSlot = slot
                    local kind, aid = GetActionInfo(slot)
                    ns.Log:Info("hover", "action slot", tostring(slot), tostring(ns.Secret.Str(kind)),
                        tostring(ns.Secret.Num(aid)), "spell", tostring(id))
                end
                if id then onSpell(GameTooltip, { id = id }) end
            end)
        end
        if GameTooltip and GameTooltip.HookScript then
            GameTooltip:HookScript("OnHide", function() hover = nil; lastSlot = nil end)
        end
    else
        ns.Log:Warn("hoverpreview", "TooltipDataProcessor missing, hover preview unavailable")
    end
end)
