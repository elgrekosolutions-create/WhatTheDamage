-- Overlay: draws prediction segments growing left from a health bar's fill edge.
--
-- TAINT RULE: never parent to, anchor to, or create regions on Blizzard unit frames. Anything
-- anchored to a protected frame becomes protected; moving it in combat triggers the
-- "blocked from an action only available to the Blizzard UI" popup. Instead we place our own
-- "ghost" StatusBar on UIParent at the Blizzard bar's screen rect (copied out of combat, by
-- coordinates — no anchor), and feed it the same health values.
--
-- SECRET RULE: current HP is always secret and max HP is secret for other units, so we can't
-- compute pixel widths. Each segment is itself a reverse-fill StatusBar as wide as the ghost,
-- given (0, secretMaxHP) as range and our plain `amount` as value — the client does the math.
local _, ns = ...

local Overlay = {}
ns.Overlay = Overlay

-- [unit] = GetTime() of the HP snapshot pinned segments are drawn against (providers use it to
-- report damage that landed since, as an invisible spacer)
Overlay.lockSince = {}

local attached = {}  -- [key] = { unit, ghost, source, segs = {statusbars}, text, plate }
-- key = unit for unit frames ("player", "target"), "plate:target" for the target's nameplate

-- One prediction per unit per tick, shared by every bar showing that unit (frame + nameplate).
local tickCache = {}

local TICK = 0.15      -- redraw interval in combat or while something of ours is happening
local IDLE_EVERY = 3   -- otherwise every 3rd tick (0.45 s)
local idleSkip = 0

--- Full redraw rate needed: in combat, any cast or projectile in flight, a spell or item hovered (preview), or a
--- target change / config change asked for a prompt redraw.
local wakeUntil = 0
function Overlay:Busy()
    if InCombatLockdown() or UnitAffectingCombat("player") then return true end
    if UnitCastingInfo("player") or UnitChannelInfo("player") then return true end
    if ns.Casts and ns.Casts:Busy() then return true end -- casts/projectiles: the HP pin is taken on a redraw
    if ns.AbilityTooltip and ns.AbilityTooltip:HoverState() then return true end
    return GetTime() < wakeUntil
end
--- Redraw at the full rate for a moment (target change, settings).
function Overlay:Wake(secs) wakeUntil = math.max(wakeUntil, GetTime() + (secs or 1)); idleSkip = IDLE_EVERY end

local ICON_CROP = { 0.35, 0.65, 0.35, 0.65 } -- zoomed icon center ~ its dominant color

--- Heal segment: normal (left-to-right) fill starting at the HP edge; overheal is clipped by the ghost.
local function newHealSegment(o)
    local s = CreateFrame("StatusBar", nil, o.ghost)
    s:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
    s:SetFrameLevel(o.ghost:GetFrameLevel() + 1)
    s:EnableMouse(false)
    s:Hide()
    o.healSegs[#o.healSegs + 1] = s
    Overlay:ApplyMask(o, s)
    return s
end

local function newSegment(o)
    local s = CreateFrame("StatusBar", nil, o.ghost)
    s:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
    s:SetReverseFill(true)
    s:SetFrameLevel(o.ghost:GetFrameLevel() + 1)
    s:EnableMouse(false)
    local fill = s:GetStatusBarTexture()
    -- spell-icon look: icon crop stretched over exactly the filled part
    s.iconTex = s:CreateTexture(nil, "ARTWORK", nil, 1)
    s.iconTex:SetAllPoints(fill)
    s.iconTex:SetTexCoord(unpack(ICON_CROP))
    s.iconTex:Hide()
    -- 1px separator at the segment's left (far) edge
    s.sep = s:CreateTexture(nil, "OVERLAY", nil, 2)
    s.sep:SetColorTexture(0, 0, 0, 0.85)
    s.sep:SetPoint("TOPRIGHT", fill, "TOPLEFT", 1, 0)
    s.sep:SetPoint("BOTTOMRIGHT", fill, "BOTTOMLEFT", 1, 0)
    s.sep:SetWidth(1)
    s:Hide()
    o.segs[#o.segs + 1] = s
    Overlay:ApplyMask(o, s)
    return s
end

--- Blizzard's modern unit frames clip the health bar with a (rounded) MaskTexture, and the bar
--- frame is a bit larger than what you see. Find that mask (read-only) so segments can use an
--- identical copy and never spill past the visible bar.
local function findMask(source)
    local candidates = { source.HealthBarMask, source.Mask }
    local parent = source:GetParent()
    if parent then
        candidates[#candidates + 1] = parent.HealthBarMask
        candidates[#candidates + 1] = parent.Mask
    end
    for _, m in ipairs(candidates) do
        if type(m) == "table" and m.GetObjectType and m:GetObjectType() == "MaskTexture" then return m end
    end
    for _, r in ipairs({ source:GetRegions() }) do
        if r.GetObjectType and r:GetObjectType() == "MaskTexture" then return r end
    end
end

--- Mask atlas/file + its rect relative to the bar's bottom-left, in UIParent units.
local function readMask(o, scale)
    local m = o.source and findMask(o.source)
    if not m then return nil end
    local S = ns.Secret
    local l, b = S.Num(m:GetLeft()), S.Num(m:GetBottom())
    local w, h = S.Num(m:GetWidth()), S.Num(m:GetHeight())
    local sl, sb = S.Num(o.source:GetLeft()), S.Num(o.source:GetBottom())
    if not (l and b and w and h and sl and sb) then return nil end
    return {
        atlas = m.GetAtlas and m:GetAtlas() or nil,
        file = m.GetTexture and m:GetTexture() or nil,
        dx = (l - sl) * scale, dy = (b - sb) * scale, w = w * scale, h = h * scale,
    }
end

function Overlay:ApplyMask(o, s)
    local info = o.maskInfo
    if not info or not s.CreateMaskTexture then return end
    if not s.mask then
        s.mask = s:CreateMaskTexture()
        s:GetStatusBarTexture():AddMaskTexture(s.mask)
        if s.iconTex then s.iconTex:AddMaskTexture(s.mask) end
        if s.sep then s.sep:AddMaskTexture(s.mask) end
    end
    if info.atlas then s.mask:SetAtlas(info.atlas, false) elseif info.file then s.mask:SetTexture(info.file) end
    s.mask:ClearAllPoints()
    s.mask:SetPoint("BOTTOMLEFT", o.ghost, "BOTTOMLEFT", info.dx, info.dy)
    s.mask:SetSize(info.w, info.h)
end

--- Copy the source bar's screen rect onto the ghost. Also in combat: the ghost is our own unprotected
--- frame, and Blizzard's target frame moves its health bar ~15px with the target's layout (log15: y=423 vs
--- 408); syncing only out of combat left DoT segments over the name area after a target swap mid-fight.
--- Unreadable (secret) geometry -> keep the last rect.
-- Late relayout (log24, 13:26): after a /reload Blizzard moves the player bar ~2s after load and
-- reports it (397,769 -> 400,765). After a character switch it draws the bar at the new spot but keeps
-- reporting the old one for the whole session. So: remember a move seen in the first seconds after load
-- (same size), and when a later session reports the old rect past that window, use the remembered one.
local SETTLE = 6 -- s after load in which a move counts as the relayout
local loadT
local function rectFix(o, x, y, w, h)
    local store = ns.store and ns.store.rectFix
    if not (store and o.key) then return x, y end
    loadT = loadT or GetTime()
    local sig = string.format("%d,%d %dx%d", x, y, w, h)
    local early = GetTime() - loadT < SETTLE
    if early then
        if o.firstSig and o.firstSig ~= sig and not o.fixLearned then
            local fx, fy, fw, fh = o.firstSig:match("^(-?%d+),(-?%d+) (%d+)x(%d+)$")
            if tonumber(fw) == w and tonumber(fh) == h and math.abs(x - fx) <= 8 and math.abs(y - fy) <= 8 then
                store[o.key] = { from = o.firstSig, dx = x - fx, dy = y - fy }
                o.fixLearned = true
                ns.Log:Info("overlay", "rect relayout learned", o.key, o.firstSig, "->", sig)
            end
        end
        o.firstSig = o.firstSig or sig
        return x, y
    end
    local fix = store[o.key]
    if fix and fix.from == sig and not o.fixLearned then
        if not o.fixUsed then
            o.fixUsed = true
            ns.Log:Info("overlay", "rect relayout missing", o.key, sig, string.format("-> applying %+d,%+d", fix.dx, fix.dy))
        end
        return x + fix.dx, y + fix.dy
    end
    return x, y
end

local function syncRect(o)
    if not o.source then return end
    if o.frameRef and not o.frameRef:IsVisible() then return end -- hidden layout: rect is stale
    local S = ns.Secret
    local l, b = S.Num(o.source:GetLeft()), S.Num(o.source:GetBottom())
    local w, h = S.Num(o.source:GetWidth()), S.Num(o.source:GetHeight())
    if not (l and b and w and h) or w <= 0 then return end
    -- Some layouts (e.g. Forever's target frame) have a bar FRAME taller than the visible bar.
    -- The fill texture is exactly the visible bar: take its vertical bounds and left edge.
    -- (Its right edge depends on current HP, so the width still comes from the frame.)
    local fillTex = o.source.GetStatusBarTexture and o.source:GetStatusBarTexture()
    if fillTex then
        local fb, ft, fl = S.Num(fillTex:GetBottom()), S.Num(fillTex:GetTop()), S.Num(fillTex:GetLeft())
        if fb and ft and ft > fb and ft - fb < h then
            b, h = fb, ft - fb
        end
        if fl and fl > l and fl < l + w then
            w = w - (fl - l)
            l = fl
        end
    end
    local scale = o.source:GetEffectiveScale() / UIParent:GetEffectiveScale()
    -- whole units (no half-pixel bleed) + optional manual inset
    local inset = ns.db.barInset or 0
    local function px(v) return math.floor(v + 0.5) end
    -- manual nudge per bar (Options > General > Display): last resort when Blizzard reports a rect that
    -- doesn't match what it draws (log24: player bar reported 4px higher after a character switch)
    local nudge = o.key and ns.db.nudge and ns.db.nudge[o.key]
    local nx, ny = nudge and nudge.x or 0, nudge and nudge.y or 0
    local gw, gh = px(w * scale) - 2 * inset, px(h * scale) - 2 * inset
    if gw <= 0 or gh <= 0 then return end
    local rx, ry = rectFix(o, px(l * scale), px(b * scale), px(w * scale), px(h * scale))
    local x, y = rx + inset + nx, ry + inset + ny
    o.ghost:ClearAllPoints()
    o.ghost:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", x, y)
    o.ghost:SetSize(gw, gh)
    local sig = string.format("%d,%d %dx%d", x, y, gw, gh)
    if ns.db.devMode and sig ~= o.lastRect then
        o.lastRect = sig
        ns.Log:Info("overlay", "rect", o.key or "?", sig, "scale=" .. string.format("%.2f", scale),
            "frame=" .. string.format("%.0fx%.0f", o.source:GetWidth() or 0, o.source:GetHeight() or 0),
            fillTex and "fill-bounds" or "frame-bounds", "combat=" .. tostring(InCombatLockdown() and true or false),
            "nudge=" .. nx .. "," .. ny)
        -- which reading is wrong? animations move what is drawn without changing GetLeft/GetBottom
        local chain, f = {}, o.source
        for _ = 1, 6 do
            if not f or not f.GetPoint then break end
            local anim = f.IsAnimating and S.Bool(f:IsAnimating())
            local pt, rel, rp, dx, dy = f:GetPoint(1)
            chain[#chain + 1] = string.format("%s[%s %s %s %s,%s anim=%s]", tostring(f.GetName and f:GetName() or "?"),
                tostring(pt), tostring(rel and rel.GetName and rel:GetName() or rel), tostring(rp),
                tostring(S.Num(dx)), tostring(S.Num(dy)), tostring(anim))
            f = f.GetParent and f:GetParent()
        end
        ns.Log:Info("overlay", "rect chain", o.key or "?", table.concat(chain, " < "))
    end
    local info = readMask(o, scale)
    if info then
        info.dx, info.dy = info.dx - inset, info.dy - inset -- mask positions are relative to the inset ghost
        o.maskInfo = info
        for _, seg in ipairs(o.segs) do Overlay:ApplyMask(o, seg) end
    end
end

local function syncValues(o, unit)
    if not unit or not UnitExists(unit) then return end
    if o.power then
        o.ghost:SetMinMaxValues(0, UnitPowerMax(unit, 0))
        o.ghost:SetValue(UnitPower(unit, 0))
        return
    end
    o.ghost:SetMinMaxValues(0, UnitHealthMax(unit))
    o.ghost:SetValue(UnitHealth(unit))
end

--- `source` = Blizzard bar to mirror (read-only), or nil with `ownBar` = our own StatusBar.
function Overlay:Attach(unit, source, ownBar, key, plate)
    key = key or unit
    local ghost = ownBar
    if not ghost then
        ghost = CreateFrame("StatusBar", nil, UIParent)
        ghost:SetFrameStrata("MEDIUM")
        ghost:SetFrameLevel(50)
        ghost:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
        ghost:SetStatusBarColor(0, 0, 0, 0) -- invisible fill, used only as an anchor edge
        ghost:EnableMouse(false)
    end
    ghost:SetClipsChildren(true) -- segments past the bar's left edge are cut off
    local o = { unit = unit, ghost = ghost, source = source, segs = {}, healSegs = {}, own = ownBar ~= nil and not plate, plate = plate }
    o.text = ghost:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    -- outside the frame, right of the bar: never covers the Blizzard HP text
    o.text:SetPoint("LEFT", ghost, "RIGHT", ns.db.textOffsetX, 0)
    o.text:SetTextColor(1, 0.35, 0.35)
    o.text:SetJustifyH("LEFT")
    -- net periodic HP change, INSIDE the bar at its right end (next to Blizzard's HP text)
    o.netText = ghost:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    o.netText:SetPoint("RIGHT", ghost, "RIGHT", -3, 0)
    o.netText:SetJustifyH("RIGHT")
    o.key = key
    attached[key] = o
    if not plate then syncRect(o) end
    -- pet frames can exist before they have a unit (no pet out yet): Update() fills it in later
    if not o.own and not plate and unit then syncValues(o, unit) end
    ns.Log:Info("overlay", "attached", key, plate and "nameplate" or (source and "mirroring blizzard bar" or "standalone"))
end

-- a new target: any pinned HP snapshot belongs to the old one
ns:On("PLAYER_TARGET_CHANGED", function()
    for _, o in pairs(attached) do o.locked = false; o.knownMax = nil end
    wipe(Overlay.lockSince)
end)

-- a pinned single-cast hit landed (its segment went away) while others stay pinned (Arcane Wrath
-- -> Missiles): the snapshot still holds HP from before that hit, so the rest would sit at the old
-- HP edge. The segment drops only after its hit is seen (+ hitLinger), so HP already moved: re-snapshot
-- then. Not for missiles: their landings are covered by the spacer (re-snapshotting on a missile's
-- health event would count that missile twice: it's in the HP and, by its estimated time, the spacer).

--- In-flight fade: a client-side Alpha animation (smooth, unlike our 0.15s redraw) from where the
--- flight is now down to db.flightFade at the expected landing. Restarted only when the segment on
--- this bar changes (fadeKey); bars are reused across segments, so anything else resets the alpha.
function Overlay:Fade(bar, s)
    local target = s.fadeTo or ns.db.flightFade or 1
    if not s.fadeKey or target >= 1 then
        if bar.fadeKey then
            bar.fadeKey = nil
            if bar.fadeGroup then bar.fadeGroup:Stop() end
            bar:SetAlpha(1)
        end
        return
    end
    if bar.fadeKey == s.fadeKey then return end
    bar.fadeKey = s.fadeKey
    if not bar.fadeGroup then
        bar.fadeGroup = bar:CreateAnimationGroup()
        bar.fadeAnim = bar.fadeGroup:CreateAnimation("Alpha")
        bar.fadeGroup:SetToFinalAlpha(true)
    end
    local elapsed = math.max(0, GetTime() - (s.fadeStart or GetTime()))
    local p = math.min(1, elapsed / s.fadeDur)
    -- the hit fade starts from wherever the flight fade had got to
    local start = s.fadeTo and (bar:GetAlpha() or 1) or 1
    local from = start - p * (start - target)
    bar.fadeGroup:Stop()
    bar:SetAlpha(from)
    bar.fadeAnim:SetFromAlpha(from)
    bar.fadeAnim:SetToAlpha(target)
    bar.fadeAnim:SetDuration(math.max(0.05, s.fadeDur - elapsed))
    bar.fadeGroup:Play()
end

--- devMode: a bar that showed segments and goes empty is logged at once (no 1 s throttle) with the
--- reason, and again when it comes back, so brief flickers (user 12-09, druid) can be traced.
local targetChangedT = 0
ns:On("PLAYER_TARGET_CHANGED", function() targetChangedT = GetTime(); Overlay:Wake(1) end)
local function noteDrop(o, unit, reason)
    if not o.hadSegs then return end
    o.hadSegs = false
    if not (ns.db and ns.db.devMode) or o.power then return end
    o.dropT, o.dropWhy = GetTime(), reason
    ns.Log:Info("flicker", tostring(o.key or unit), "dropped:", reason, "combat=" .. tostring(InCombatLockdown()),
        GetTime() - targetChangedT < 0.25 and "(target changed)" or "")
end

local function noteShown(o, unit)
    if o.hadSegs then return end
    o.hadSegs = true
    if o.dropT and ns.db.devMode and GetTime() - o.dropT < 2 then
        ns.Log:Info("flicker", tostring(o.key or unit), string.format("back after %d ms (was %s)",
            (GetTime() - o.dropT) * 1000, tostring(o.dropWhy)))
    end
    o.dropT = nil
end

--- devMode (user 12-14: "all predictions vanished for at least 1 frame"; the log only sees 0.15 s redraws):
--- every FRAME, each bar we drew segments on is checked for something the player could actually see. A bar
--- with drawn segments but none visible is logged on the exact frame, with why (ghost hidden, alpha, no
--- width, off the bar), the last pin/snapshot event and the time since the redraw; and again when it is back.
--- The overlay record for a key (tests, diagnostics).
function Overlay:Get(key) return attached[key] end

function Overlay:NoteEvt(o, what)
    if not ns.db.devMode then return end
    o.evt, o.evtT = what, GetTime()
end

local frameNo = 0
local function sideOf(f, fn)
    local ok, v = pcall(f[fn], f)
    return ok and ns.Secret.Num(v) or nil
end
local function barState(o, bar)
    -- why this segment can't be seen, or nil when it can (unknown geometry counts as visible)
    if not bar:IsVisible() then return "hidden" end
    if bar:GetEffectiveAlpha() < 0.05 then return string.format("alpha=%.2f", bar:GetEffectiveAlpha()) end
    local tex = bar:GetStatusBarTexture()
    local w = tex and sideOf(tex, "GetWidth")
    if w and w < 0.5 then return "width=" .. string.format("%.1f", w) end
    if not o.plate then
        local l, r = tex and sideOf(tex, "GetLeft"), tex and sideOf(tex, "GetRight")
        local gl, gr = sideOf(o.ghost, "GetLeft"), sideOf(o.ghost, "GetRight")
        if l and r and gl and gr and (r <= gl + 0.5 or l >= gr - 0.5) then
            return string.format("off bar x=%.0f-%.0f bar=%.0f-%.0f", l, r, gl, gr)
        end
    end
    return nil
end

-- repeats of a logged blank: one summary line per kind at combat end (and every 30 s)
local blankSeen = {} -- [sig] = { n, logged (n already summarized), frames (total blank frames), maxF }
local function flushBlanks()
    for sig, d in pairs(blankSeen) do
        if d.n > d.logged and d.n > 1 then
            ns.Log:Info("flicker", string.format("BLANK repeated: %d times total, %d frames blank in all, longest %d | %s",
                d.n, d.frames, d.maxF, sig))
            d.logged = d.n
        end
    end
end
ns:On("PLAYER_REGEN_ENABLED", flushBlanks)
ns:On("ID_LOGIN", function() ns.Util.Ticker("blankflush", 30, flushBlanks) end)

local watcher = CreateFrame("Frame")
local why = {}
watcher:SetScript("OnUpdate", function()
    if not (ns.db and ns.db.devMode) then return end
    frameNo = frameNo + 1
    local now = GetTime()
    for key, o in pairs(attached) do
        local n = o.drawn or 0
        if n > 0 and not o.power then
            local visible, real = 0, 0
            wipe(why)
            local ghostWhy = not o.ghost:IsVisible() and "ghost hidden"
                or (o.ghost:GetEffectiveAlpha() < 0.05 and "ghost alpha") or nil
            for i = 1, n do
                local bar = o.segs[i]
                if bar and not bar.isSpacer and not bar.fadingOut then
                    real = real + 1
                    local w = ghostWhy or barState(o, bar)
                    if not w then visible = visible + 1
                    elseif #why < 4 then why[#why + 1] = tostring(bar.segLabel) .. ":" .. w end
                end
            end
            if real > 0 and visible == 0 then
                if not o.blankFrame then
                    o.blankFrame, o.blankT = frameNo, now
                    -- same bar + same reasons + same last event = the same blank again: counted, not logged
                    o.blankSig = tostring(key) .. "|" .. table.concat(why, ", ") .. "|" .. tostring(o.evt)
                    local d = blankSeen[o.blankSig]
                    if d then
                        d.n = d.n + 1
                    else
                        blankSeen[o.blankSig] = { n = 1, logged = 0, frames = 0, maxF = 0 }
                        ns.Log:Info("flicker", tostring(key), "BLANK frame", frameNo,
                            string.format("redraw %d ms ago, pinned=%s, last %s %d ms ago |", (now - (o.drawnT or now)) * 1000,
                                tostring(o.anchorLock), tostring(o.evt), (now - (o.evtT or 0)) * 1000),
                            table.concat(why, ", "))
                    end
                end
            elseif o.blankFrame then
                local frames = frameNo - o.blankFrame
                local d = blankSeen[o.blankSig]
                if d and d.n == 1 and d.frames == 0 then
                    ns.Log:Info("flicker", tostring(key), string.format("visible again after %d frames (%d ms)",
                        frames, (now - o.blankT) * 1000))
                end
                if d then d.frames = d.frames + frames; if frames > d.maxF then d.maxF = frames end end
                o.blankFrame = nil
            end
        elseif o.blankFrame then
            o.blankFrame = nil
        end
    end
end)

local function hideAll(o, reason)
    if reason then noteDrop(o, o.unit, reason) end
    o.drawn = 0
    o.locked = false
    if o.netText then o.netText:SetText("") end
    for _, s in ipairs(o.segs) do s:Hide() end
    for _, s in ipairs(o.healSegs) do s:Hide() end
    o.text:SetText("")
end

function Overlay:Update(key)
    local o = attached[key]
    if not o then return end
    if o.frameRef then
        -- party/raid frame: whoever it shows right now (Blizzard reassigns units on roster changes)
        -- IsVisible, not IsShown: in a raid Blizzard keeps both layouts (CompactRaidFrameN and
        -- CompactRaidGroupXMemberY); the unused one's container is hidden but its frames still say
        -- "shown", with stale positions -> segments drawn in the wrong cells
        if not o.frameRef:IsVisible() then o.hiddenRef = true; o.ghost:Hide(); return hideAll(o, "frame hidden") end
        if o.hiddenRef then o.hiddenRef = false; syncRect(o) end -- layout switched: its position now
        o.ghost:Show()
        o.unit = o.frameRef.displayedUnit or o.frameRef.unit or o.defaultUnit
        if not o.unit then return hideAll(o, "no unit") end
    end
    local unit = o.unit
    if o.plate and not Overlay:SyncPlate(o) then return hideAll(o, "plate gone") end
    local group = o.plate and "nameplates" or (ns.Units:GroupOf(unit) or unit)
    if not ns.db.enabled or not ns.db.units[group] then return hideAll(o, "disabled") end
    if not UnitExists(unit) then return hideAll(o, "unit missing") end
    if not o.own then syncValues(o, unit) end

    local fill = o.ghost:GetStatusBarTexture()
    local width = ns.Secret.Num(o.ghost:GetWidth())
    if not fill or not width or width <= 0 then
        -- just (re)anchored: the size resolves next frame. Keep what is drawn for a moment instead of a blink.
        if o.lastWidthOK and GetTime() - o.lastWidthOK < 0.5 then return end
        return hideAll(o, "width " .. tostring(width))
    end
    o.lastWidthOK = GetTime()
    if o.power then return Overlay:UpdatePower(o, unit, fill, width) end
    local maxHP = UnitHealthMax(unit) -- may be secret: passed straight to the widget

    local segs = tickCache[unit]
    if not segs then
        segs = ns.Estimator:Predict(unit)
        tickCache[unit] = segs
    end
    -- Pinned segments (a hit is about to land): drawn first, anchored to a snapshot of HP taken when
    -- the first one appeared, so damage from elsewhere moving the live HP edge doesn't slide them.
    -- The snapshot is a hidden StatusBar holding UnitHealth() from that moment (secret-safe: the client
    -- keeps the value; we never read it).
    local order = o.order or {}
    o.order = order
    local n, anyLock = 0, false
    -- spacer first: damage that landed since the snapshot (moves the pinned chain to the live HP side)
    for _, s in ipairs(segs) do if s.spacer then n = n + 1; order[n] = s end end
    for _, s in ipairs(segs) do
        if s.lock and not s.heal and not s.spacer then n = n + 1; order[n] = s; anyLock = true end
    end
    local first = n + 1
    for _, s in ipairs(segs) do if not (s.lock and not s.heal) and not s.spacer then n = n + 1; order[n] = s end end
    for i = n + 1, #order do order[i] = nil end
    -- the rest: newest next to the HP edge, oldest leftmost (user 12-07). Start time = cast start / DoT
    -- applied; segments without one (next auto, mob melee, other players) count as now. Insertion sort:
    -- stable (equal times keep provider order), no closure or table per redraw.
    local now = GetTime()
    for i = first + 1, n do
        local s = order[i]
        local t = s.t or now
        local j = i - 1
        while j >= first and (order[j].t or now) < t do order[j + 1] = order[j]; j = j - 1 end
        order[j + 1] = s
    end
    -- which hits are pinned now; one that was pinned last time and is gone = it landed
    local pins, prev = o.pinsB or {}, o.pins or {}
    o.pinsB, o.pins = prev, pins
    wipe(pins)
    for _, s in ipairs(segs) do if s.pinKey and s.lock then pins[s.pinKey] = true end end
    local landed = false
    for k in pairs(prev) do if not pins[k] then landed = true; break end end
    if landed and anyLock and o.locked then
        Overlay:NoteEvt(o, "pin landed")
        o.locked = false
        Overlay.lockSince[unit] = nil -- fresh snapshot: missiles landed before it are in its HP
    end
    local anchor = fill
    if anyLock then
        local lb = o.lockBar
        if not lb then
            lb = CreateFrame("StatusBar", nil, o.ghost)
            lb:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
            lb:SetStatusBarColor(0, 0, 0, 0)
            lb:SetAllPoints(o.ghost)
            lb:EnableMouse(false)
            o.lockBar = lb
        end
        if not o.locked then
            lb:SetMinMaxValues(0, maxHP)
            lb:SetValue(UnitHealth(unit))
            o.locked = true
            Overlay:NoteEvt(o, "HP snapshot")
            if not Overlay.lockSince[unit] then Overlay.lockSince[unit] = GetTime() end
            if unit == "target" and not o.plate and ns.db.devMode then
                -- draw order at each HP snapshot (user 12-07: ran ahead with a bolt in flight + Drain Soul)
                local parts = {}
                for i = 1, n do
                    local s = order[i]
                    parts[#parts + 1] = (s.spacer and "spacer" or s.lock and "PIN " or "") .. (s.label or "?") .. "=" .. s.amount
                end
                ns.Log:Info("hit", "snapshot", table.concat(parts, " < "))
            end
        end
        anchor = lb:GetStatusBarTexture()
    else
        o.locked = false
        Overlay.lockSince[unit] = nil
    end
    -- absorb shields (Sacrifice, Power Word: Shield): damage eats the shield before HP (log 12-07: shown
    -- coming off HP). The total is secret: a hidden StatusBar holding it extends RIGHT from the HP edge and
    -- the damage chain starts at its far end, so only damage beyond the shield reaches the HP fill. The part
    -- over the shield shows the shield being used up; past the bar's right edge the ghost clips it.
    if UnitGetTotalAbsorbs and not o.healOnly then
        local absorbs = UnitGetTotalAbsorbs(unit)
        if type(absorbs) ~= "nil" then -- type() is safe on secret values
            local ab = o.absorbBar
            if not ab then
                ab = CreateFrame("StatusBar", nil, o.ghost)
                ab:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
                ab:SetStatusBarColor(0, 0, 0, 0)
                ab:EnableMouse(false)
                o.absorbBar = ab
            end
            ab:ClearAllPoints()
            ab:SetPoint("TOPLEFT", anchor, "TOPRIGHT", 0, 0)
            ab:SetPoint("BOTTOMLEFT", anchor, "BOTTOMRIGHT", 0, 0)
            ab:SetWidth(width)
            ab:SetMinMaxValues(0, maxHP)
            ab:SetValue(absorbs)
            anchor = ab:GetStatusBarTexture()
        end
    end
    -- tiny hits (raid bosses): skip segments under minSegPx. Needs a readable max HP; when it's
    -- secret, the last readable one for this bar (cleared on target change) is used, else draw all.
    local maxNum = ns.Secret.Num(maxHP)
    if maxNum and maxNum > 0 then o.knownMax = maxNum end
    if not o.plate and not o.frameRef then maxNum = maxNum or o.knownMax end -- plates/party frames swap units
    local minAmt = (ns.db.minSegPx or 0) > 0 and maxNum and maxNum * ns.db.minSegPx / width or nil
    local shown, total = 0, 0
    local healShown, healTotal, healAnchor = 0, 0, fill
    for _, s in ipairs(order) do
        local skip = s.hidden or (s.heal and o.noHeals) or (not s.heal and o.healOnly) -- see AttachGroupFrames / plates
        if skip then
            shown = shown -- (nothing: this bar doesn't draw this kind)
        elseif minAmt and not s.heal and not s.spacer and s.amount < minAmt then
            total = total + s.amount -- too narrow to see: counted in the text, not drawn
        elseif s.heal then
            -- green heal prediction: grows RIGHT from the HP edge (overheal clipped by the ghost)
            healShown = healShown + 1
            local hb = o.healSegs[healShown] or newHealSegment(o)
            hb:ClearAllPoints()
            hb:SetPoint("TOPLEFT", healAnchor, "TOPRIGHT", 0, 0)
            hb:SetPoint("BOTTOMLEFT", healAnchor, "BOTTOMRIGHT", 0, 0)
            hb:SetWidth(width)
            hb:SetMinMaxValues(0, maxHP)
            hb:SetValue(s.amount)
            hb:SetStatusBarColor(s.r, s.g, s.b, s.a * (0.6 + 0.4 * (s.confidence or 0)))
            hb:Show()
            healAnchor = hb:GetStatusBarTexture()
            healTotal = healTotal + s.amount
        else
        shown = shown + 1
        local bar = o.segs[shown] or newSegment(o)
        bar:ClearAllPoints()
        bar:SetPoint("TOPRIGHT", anchor, shown == 1 and "TOPRIGHT" or "TOPLEFT", 0, 0)
        bar:SetPoint("BOTTOMRIGHT", anchor, shown == 1 and "BOTTOMRIGHT" or "BOTTOMLEFT", 0, 0)
        bar:SetWidth(width)
        bar:SetMinMaxValues(0, maxHP)
        bar:SetValue(s.amount)
        -- low confidence (mostly prior) = more transparent
        local alpha = s.a * (0.5 + 0.5 * (s.confidence or 0))
        if s.spacer then
            -- invisible: only shifts the pinned segments by the damage already taken
            bar:SetStatusBarColor(0, 0, 0, 0)
            bar.iconTex:Hide()
        elseif s.icon then
            bar:SetStatusBarColor(0, 0, 0, 0)
            if bar.iconTexID ~= s.icon then
                bar.iconTex:SetTexture(s.icon)
                bar.iconTex:SetTexCoord(unpack(ICON_CROP))
                bar.iconTexID = s.icon
            end
            bar.iconTex:SetVertexColor(s.r, s.g, s.b, alpha)
            bar.iconTex:Show()
        else
            bar:SetStatusBarColor(s.r, s.g, s.b, alpha)
            bar.iconTex:Hide()
        end
        bar.sep:SetShown(ns.db.separators and not s.spacer)
        bar.isSpacer, bar.fadingOut, bar.segLabel = s.spacer, s.fadeTo == 0, s.label
        Overlay:Fade(bar, s)
        bar:Show()
        anchor = bar:GetStatusBarTexture()
        if not s.spacer then total = total + s.amount end
        end
    end
    for i = shown + 1, #o.segs do o.segs[i]:Hide() end
    for i = healShown + 1, #o.healSegs do o.healSegs[i]:Hide() end
    o.drawn, o.drawnT, o.anchorLock = shown, GetTime(), anyLock
    if not o.plate and not o.healOnly then Overlay:LogChange(unit, o, segs, total) end
    if shown + healShown > 0 then noteShown(o, unit)
    else noteDrop(o, unit, #segs == 0 and "prediction empty" or "all filtered (" .. #segs .. " segs)") end
    -- "+24" / "-60": HoTs + shields - DoTs (hardcasts and autos excluded); they cancel out
    -- (player/target bars only: on party/raid cells it covers the name)
    local net = ns.db.showNet and not o.plate and not o.frameRef and ns.Estimator:Net(segs) or 0
    if net >= 1 then
        o.netText:SetText("|cff40ff60+" .. ns.Util.Short(net) .. "|r")
    elseif net <= -1 then
        o.netText:SetText("|cffff5050-" .. ns.Util.Short(-net) .. "|r")
    else
        o.netText:SetText("")
    end
    if ns.db.showText and (total > 0 or healTotal > 0) and not o.plate and not o.healOnly then
        -- "-447  38/s  +120": predicted loss, sustained loss rate (DoTs + autos), predicted HoT healing
        local parts = {}
        if total > 0 then
            parts[#parts + 1] = "-" .. ns.Util.Short(total)
            local rate = ns.Estimator:Rate(segs)
            if rate >= 1 then parts[#parts + 1] = ns.Util.Short(rate) .. "/s" end
        end
        if healTotal > 0 then parts[#parts + 1] = "|cff40ff60+" .. ns.Util.Short(healTotal) .. "|r" end
        o.text:SetText(table.concat(parts, "  "))
    else
        o.text:SetText("")
    end
end

--- Our mana bar (key "power:player", Model/Mana): gains grow RIGHT from the mana edge (like heals), the
--- hovered spell's cost grows LEFT from it (like damage). Same secret-safe StatusBar trick with max mana.
function Overlay:UpdatePower(o, unit, fill, width)
    if not ns.Mana:Uses() then return hideAll(o) end
    local maxMana = UnitPowerMax(unit, 0)
    local list = ns.Mana:Predict()
    local c = ns.db.colors
    local shown, gainShown, anchor, gainAnchor = 0, 0, fill, fill
    local gainTotal, costTotal = 0, 0
    for _, s in ipairs(list) do
        if s.gain then
            gainShown = gainShown + 1
            local hb = o.healSegs[gainShown] or newHealSegment(o)
            hb:ClearAllPoints()
            hb:SetPoint("TOPLEFT", gainAnchor, "TOPRIGHT", 0, 0)
            hb:SetPoint("BOTTOMLEFT", gainAnchor, "BOTTOMRIGHT", 0, 0)
            hb:SetWidth(width)
            hb:SetMinMaxValues(0, maxMana)
            hb:SetValue(s.amount)
            local g = c.manaGain
            hb:SetStatusBarColor(g.r, g.g, g.b, g.a)
            hb:Show()
            gainAnchor = hb:GetStatusBarTexture()
            gainTotal = gainTotal + s.amount
        else
            shown = shown + 1
            local bar = o.segs[shown] or newSegment(o)
            bar:ClearAllPoints()
            bar:SetPoint("TOPRIGHT", anchor, shown == 1 and "TOPRIGHT" or "TOPLEFT", 0, 0)
            bar:SetPoint("BOTTOMRIGHT", anchor, shown == 1 and "BOTTOMRIGHT" or "BOTTOMLEFT", 0, 0)
            bar:SetWidth(width)
            bar:SetMinMaxValues(0, maxMana)
            bar:SetValue(s.amount)
            local k = c.manaCost
            bar:SetStatusBarColor(k.r, k.g, k.b, k.a)
            bar.iconTex:Hide()
            bar.sep:SetShown(ns.db.separators)
            bar:Show()
            anchor = bar:GetStatusBarTexture()
            costTotal = costTotal + s.amount
        end
    end
    for i = shown + 1, #o.segs do o.segs[i]:Hide() end
    for i = gainShown + 1, #o.healSegs do o.healSegs[i]:Hide() end
    o.netText:SetText("")
    if ns.db.showText and (gainTotal > 0 or costTotal > 0) then
        local parts = {}
        if costTotal > 0 then parts[#parts + 1] = "|cff6080ff-" .. ns.Util.Short(costTotal) .. "|r" end
        if gainTotal > 0 then parts[#parts + 1] = "|cff60c0ff+" .. ns.Util.Short(gainTotal) .. "|r" end
        o.text:SetText(table.concat(parts, "  "))
    else
        o.text:SetText("")
    end
end

--- Log what the bar shows whenever its composition changes, so a stuck or wrong segment can be
--- traced to its provider from a pasted log.
function Overlay:LogChange(unit, o, segs, total)
    if not ns.db.devMode then return end -- before building the line: released installs never log it
    local parts = {}
    for _, seg in ipairs(segs) do
        parts[#parts + 1] = string.format("%s:%s=%d", seg.kind, tostring(seg.label), seg.amount)
    end
    local sig = table.concat(parts, " | ")
    if sig == o.lastSig then return end
    -- at most one line per second per unit (debug mode logs every change)
    local now = GetTime()
    if not ns.db.debug and o.lastLogT and now - o.lastLogT < 1 then return end
    o.lastSig, o.lastLogT = sig, now
    ns.Log:Info("bar", unit, "total=" .. total, sig == "" and "(empty)" or sig)
end

--- Never let an error leave old segments frozen on screen: hide everything and log once.
function Overlay:SafeUpdate(key)
    local ok, err = pcall(self.Update, self, key)
    if not ok then
        local o = attached[key]
        if o then
            for _, s in ipairs(o.segs) do s:Hide() end
            o.text:SetText("")
        end
        ns.Log:ErrorOnce("overlay", key .. ": " .. tostring(err))
    end
end

--- Nameplate overlay: our ghost stays a child of UIParent and is ANCHORED to the plate's health bar.
--- Log 12-09: parented to the plate (SetParent) -> Blizzard's nameplate code ran tainted in combat,
--- ADDON_ACTION_BLOCKED UNKNOWN() ~15/s. Following by coordinates is impossible: nameplate geometry is
--- restricted ("Can't measure restricted regions" from GetLeft). Anchoring needs no measuring.
local function plateHealthBar(plate)
    local uf = plate and plate.UnitFrame
    if not uf then return nil end
    return uf.healthBar or uf.HealthBar or (uf.HealthBarsContainer and uf.HealthBarsContainer.healthBar)
end

local followed = {} -- [overlay] = true: plate ghosts currently anchored to a plate (for the taint log)

--- Drop the anchor too, not just hide: a hidden ghost still anchored to a plate Blizzard recycles kept
--- the plate's layout tied to our frame (user 12-09: lag when turning away from a plate we drew on).
local function detachPlate(o)
    if o.source then o.ghost:ClearAllPoints() end
    o.source = nil
    followed[o] = nil
    o.ghost:Hide()
end

function Overlay:SyncPlate(o)
    local plate = C_NamePlate and C_NamePlate.GetNamePlateForUnit and C_NamePlate.GetNamePlateForUnit(o.unit)
    local hb = plateHealthBar(plate)
    if not hb or not (hb.IsVisible and hb:IsVisible()) then
        detachPlate(o)
        return false
    end
    if hb ~= o.source then
        o.ghost:ClearAllPoints()
        o.ghost:SetAllPoints(hb)
        local strata = plate.GetFrameStrata and plate:GetFrameStrata()
        if strata then o.ghost:SetFrameStrata(strata) end
        o.source = hb
    end
    o.ghost:Show()
    followed[o] = true
    return true
end

local function newPlateGhost()
    local ghost = CreateFrame("StatusBar", nil, UIParent)
    ghost:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
    ghost:SetStatusBarColor(0, 0, 0, 0)
    ghost:EnableMouse(false)
    ghost:Hide()
    return ghost
end

local function healthBarOf(frame, contentKey)
    if not frame then return nil end
    local content = frame[contentKey]
    local candidates = {
        content and content[contentKey .. "Main"] and content[contentKey .. "Main"].HealthBarsContainer
            and content[contentKey .. "Main"].HealthBarsContainer.HealthBar,
        frame.healthbar,
        frame.HealthBar,
    }
    for _, b in ipairs(candidates) do
        if b and b.GetStatusBarTexture then return b end
    end
end

local function manaBarOf(frame)
    if not frame then return _G.PlayerFrameManaBar end
    local content = frame.PlayerFrameContent
    local main = content and content.PlayerFrameContentMain
    local candidates = {
        main and main.ManaBarArea and main.ManaBarArea.ManaBar,
        frame.manabar,
        _G.PlayerFrameManaBar,
    }
    for _, b in ipairs(candidates) do
        if b and b.GetStatusBarTexture then return b end
    end
end

local SOURCES = {
    player = { find = function() return healthBarOf(PlayerFrame, "PlayerFrameContent") or _G.PlayerFrameHealthBar end, pos = "bar" },
    target = { find = function() return healthBarOf(TargetFrame, "TargetFrameContent") or _G.TargetFrameHealthBar end, pos = "targetBar" },
}

--- Party/raid frames: Blizzard's compact frames + modern party frames. They're protected, so we
--- mirror them by coordinates (ghost), exactly like the player frame. They draw our HoTs only.
--- Pet frames: own pet frame, modern party member pet frames, compact party/raid pet frames.
--- Unlike member frames they draw the full prediction (incoming casts + melee + HoTs).
local function petFrameCandidates()
    local list = {}
    if PetFrame then list[#list + 1] = { key = "frame:Pet", frame = PetFrame, unit = "pet" } end
    if PartyFrame then
        for i = 1, 4 do
            local m = PartyFrame["MemberFrame" .. i]
            if m and m.PetFrame then
                list[#list + 1] = { key = "frame:PartyPet" .. i, frame = m.PetFrame, unit = "partypet" .. i }
            end
        end
    end
    for i = 1, 5 do
        local f = _G["CompactPartyFramePet" .. i]
        if f then list[#list + 1] = { key = "frame:CompactPartyFramePet" .. i, frame = f } end
    end
    for i = 1, 40 do
        local f = _G["CompactRaidFramePet" .. i]
        if f then list[#list + 1] = { key = "frame:CompactRaidFramePet" .. i, frame = f } end
    end
    return list
end

local function groupFrameCandidates()
    local list = {}
    for i = 1, 5 do list[#list + 1] = "CompactPartyFrameMember" .. i end
    for i = 1, 40 do list[#list + 1] = "CompactRaidFrame" .. i end
    for g = 1, 8 do for m = 1, 5 do list[#list + 1] = "CompactRaidGroup" .. g .. "Member" .. m end end
    return list
end

local function groupHealthBar(f)
    if not f then return nil end
    local hb = f.healthBar or f.HealthBar or f.healthbar
        or (f.HealthBarContainer and f.HealthBarContainer.HealthBar)
    if hb and hb.GetStatusBarTexture then return hb end
end

function Overlay:AttachGroupFrames()
    local added = 0
    for _, name in ipairs(groupFrameCandidates()) do
        local key = "frame:" .. name
        local f = _G[name]
        if f and not attached[key] then
            local hb = groupHealthBar(f)
            if hb then
                Overlay:Attach(f.displayedUnit or f.unit or "player", hb, nil, key)
                attached[key].frameRef = f
                attached[key].healOnly = true
                added = added + 1
            end
        end
    end
    -- modern party frames (PartyFrame.MemberFrame1..4)
    if PartyFrame then
        for i = 1, 4 do
            local f = PartyFrame["MemberFrame" .. i]
            local key = "frame:PartyMember" .. i
            local hb = groupHealthBar(f)
            if hb and not attached[key] then
                Overlay:Attach(f.unit or ("party" .. i), hb, nil, key)
                attached[key].frameRef = f
                attached[key].healOnly = true
                added = added + 1
            end
        end
    end
    for _, c in ipairs(petFrameCandidates()) do
        local hb = not attached[c.key] and (groupHealthBar(c.frame) or c.frame.healthbar)
        if hb and hb.GetStatusBarTexture then
            Overlay:Attach(c.frame.displayedUnit or c.frame.unit or c.unit, hb, nil, c.key)
            attached[c.key].frameRef = c.frame
            attached[c.key].petFrame = true
            attached[c.key].defaultUnit = c.unit
            added = added + 1
        end
    end
    if added > 0 then ns.Log:Info("overlay", "group frames attached:", added) end
end

--- Friendly nameplates with our HoTs get a heal-only overlay (blocked in most instances: then
--- GetNamePlateForUnit returns nothing usable and it simply stays hidden).
local function ensureFriendlyPlates()
    if not ns.db.units.nameplates then return end
    for np in pairs(ns.Units:Nameplates()) do
        local key = "plate:" .. np
        local o = attached[key]
        local hots = ns.Show("player", "hots") and ns.OwnHots:Has(np)
        -- damage of ours on this plate: our DoTs, or a cast heading to it (mouseover / focus)
        local dots = ns.OwnDots:Has(np) or ns.Casts:OwnHeadingTo(np)
        if not o and (hots or dots) then
            Overlay:Attach(np, nil, newPlateGhost(), key, true)
            o = attached[key]
        end
        -- plate tokens get reused for other mobs: what this plate draws follows what's on it now
        if o then o.healOnly = not dots end
    end
end

-- Detach at once, before Blizzard reuses the plate (the next tick would re-anchor a still-valid one).
ns:On("NAME_PLATE_UNIT_REMOVED", function(unit)
    for _, o in pairs(attached) do
        -- plate:target only when the plate going away is the one it follows: ANY other plate leaving (a mob
        -- dying or walking off screen) hid the target's plate overlay until the next redraw (log 12-14 BLANK
        -- "ghost hidden" 50-140 ms, 6 times in 15 min). Unknown plate -> detach (safe: recycled plates).
        if o.plate and o.unit == unit then
            detachPlate(o)
        elseif o.plate and o.unit == "target" and o.source then
            local gone = C_NamePlate and C_NamePlate.GetNamePlateForUnit and C_NamePlate.GetNamePlateForUnit(unit)
            local hb = gone and plateHealthBar(gone)
            if not hb or hb == o.source then detachPlate(o) end
        end
    end
end)

local function resyncAll()
    for _, o in pairs(attached) do if not o.plate then syncRect(o) end end
end

ns:On("ID_LOGIN", function()
    for unit, def in pairs(SOURCES) do
        local source = (not ns.db.standaloneBar) and def.find()
        if source then
            Overlay:Attach(unit, source)
        else
            ns.Log:Info("overlay", unit, "frame health bar not found, using standalone bar")
            Overlay:Attach(unit, nil, ns.StandaloneBar:Create(unit, ns.db[def.pos]))
        end
    end
    Overlay:Attach("target", nil, newPlateGhost(), "plate:target", true)
    -- our mana bar (Model/Mana): mirrored like the health bar; no standalone fallback
    local manaBar = manaBarOf(PlayerFrame)
    if manaBar then
        Overlay:Attach("player", manaBar, nil, "power:player")
        attached["power:player"].power = true
    else
        ns.Log:Info("overlay", "player mana bar not found: no mana prediction bar")
    end
    attached["plate:target"].noHeals = true -- HoTs on the target's plate come from its plate:nameplateN overlay
    -- group/pet frames are optional: a failure there must never stop the ticker below (log19: a pet frame
    -- without a unit errored here and no bar updated at all)
    local ok, err = pcall(Overlay.AttachGroupFrames, Overlay)
    if not ok then ns.Log:ErrorOnce("overlay", "group frames: " .. tostring(err)) end
    ns.Util.Ticker("overlay", TICK, function()
        -- out of combat with nothing of ours going on: redraw at a third of the rate (user 12-14)
        idleSkip = idleSkip + 1
        if idleSkip < IDLE_EVERY and not Overlay:Busy() then return end
        idleSkip = 0
        wipe(tickCache)
        ns.Estimator:Recycle() -- last tick's segments are no longer drawn from: back to the pool
        ensureFriendlyPlates()
        for key in pairs(attached) do Overlay:SafeUpdate(key) end
    end)
    -- Edit Mode / UI scale changes move Blizzard bars; re-copy their rects out of combat
    ns.Util.Ticker("resync", 2, resyncAll)
end)

ns:On("ID_CONFIG_CHANGED", function(path)
    Overlay:Wake(1)
    if path[1] == "barInset" then resyncAll() return end
    if path[1] ~= "textOffsetX" then return end
    for _, o in pairs(attached) do
        o.text:ClearAllPoints()
        o.text:SetPoint("LEFT", o.ghost, "RIGHT", ns.db.textOffsetX, 0)
    end
end)

ns:On("PLAYER_REGEN_ENABLED", function() ns.Util.Later("overlay:resync", resyncAll) end)
-- pet bars drawn in the wrong place (user 12-06): re-log their rect + frame chain each fight (devMode)
ns:On("PLAYER_REGEN_DISABLED", function()
    if not ns.db.devMode then return end
    for key, o in pairs(attached) do
        if o.petFrame then
            o.lastRect = nil
            ns.Log:Info("overlay", "pet bar", key, "unit=" .. tostring(o.unit), "frame=" .. tostring(o.frameRef
                and o.frameRef.GetName and o.frameRef:GetName()), "visible=" .. tostring(o.frameRef and o.frameRef:IsVisible()))
        end
    end
end)
-- target HP changed by something that isn't one of our hits: pinned segments re-anchor to the new HP
ns:On("ID_FOREIGN_HEALTH", function(unit)
    for _, o in pairs(attached) do
        if o.locked and o.unit == unit then o.locked = false; Overlay:NoteEvt(o, "foreign health") end
    end
    Overlay.lockSince[unit] = nil
end)
ns:On("GROUP_ROSTER_UPDATE", function()
    -- new compact frames may have been created; attaching only creates OUR frames (safe in combat),
    -- their position is copied out of combat by resyncAll
    if ns.Overlay then pcall(Overlay.AttachGroupFrames, Overlay) end
end)
ns:On("UI_SCALE_CHANGED", resyncAll)
-- a pet was summoned / changed: its frame may be new
ns:On("UNIT_PET", function() if ns.Overlay then pcall(Overlay.AttachGroupFrames, Overlay) end end)
-- the target frame re-lays itself out for the new target: copy its rect on the next frame
ns:On("PLAYER_TARGET_CHANGED", function()
    C_Timer.After(0, function()
        local o = attached.target
        if o then syncRect(o) end
    end)
end)

-- If a blocked action ever happens again, log exactly which call it was.
-- (our handler's own stack says nothing: log what was blocked, combat state, and count repeats per combat)
local blockedCount, blockedLogged = 0, false
local function blocked(kind)
    return function(addon, fn)
        if addon ~= ns.name then return end
        blockedCount = blockedCount + 1
        if blockedLogged then return end
        blockedLogged = true
        local plates = 0
        for _ in pairs(followed) do plates = plates + 1 end
        ns.Log:Error("taint", kind, tostring(fn), "combat=" .. tostring(InCombatLockdown() and true or false),
            "plateGhosts=" .. plates, "(repeats are counted, summary at combat end)")
    end
end
ns:On("PLAYER_REGEN_ENABLED", function()
    if blockedCount > 1 then ns.Log:Error("taint", "blocked actions this combat:", blockedCount) end
    blockedCount, blockedLogged = 0, false
end)
ns:On("ADDON_ACTION_BLOCKED", blocked("ADDON_ACTION_BLOCKED"))
ns:On("ADDON_ACTION_FORBIDDEN", blocked("ADDON_ACTION_FORBIDDEN"))
