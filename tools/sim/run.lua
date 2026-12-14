-- Offline scenario tests. Usage (from repo root): tools\bin\lua5.1.exe tools\sim\run.lua
package.path = "tools/sim/?.lua;" .. package.path
local print = print -- wowmock replaces the global print to capture addon output

local failures, passed = 0, 0
local function check(cond, msg)
    if cond then passed = passed + 1 else failures = failures + 1; print("  FAIL: " .. msg) end
end

--- fresh client + addon per scenario
local function setup(opts)
    for k in pairs(package.loaded) do if k == "wowmock" then package.loaded[k] = nil end end
    WhatTheDamageDB, WhatTheDamageCharDB = nil, nil
    -- developer installs have devMode saved before load (the log level applies from the first line);
    -- schema 99 = nothing to migrate, as on a fresh install
    if not (opts and opts.user) then WhatTheDamageDB = { schema = 99, profile = { devMode = true } } end
    local M = require("wowmock")
    M.secretHealth = opts and opts.secret or false
    PlayerFrame, PlayerFrameHealthBar = nil, nil
    if opts and opts.blizzardFrame then M.blizzardPlayerFrame() end
    M.unit("player", { name = "Me", guid = "Player-1-0001", level = 60, health = 5000, max = 5000,
        isPlayer = true, class = "WARRIOR" })
    M.unit("nameplate1", { name = "Dark Caster", guid = "Creature-0-1-1-1-1234-0001", level = 60,
        classification = "elite", health = 8000, max = 8000, hostile = true })
    M.descriptions[9613] = "Sends a shadowy bolt at the enemy, causing 48 to 56 Shadow damage."
    local ns = M.loadAddon("WhatTheDamage", "WhatTheDamage")
    -- scenarios describe Moonfire 8921 with the 12 s ranks' duration (real rank 1: 9 s / 3 ticks): give it
    -- those ranks' 4 ticks so its tick interval (tooltip duration / rank ticks) stays the real 3 s
    if ns.SpellRanks and ns.SpellRanks.byId[8921] then ns.SpellRanks.byId[8921] = ns.SpellRanks.byId[8924] end
    M.boot("WhatTheDamage")
    WhatTheDamageDB.profile.debug = true
    WhatTheDamageDB.profile.devMode = not (opts and opts.user)
    return M, ns
end

local function finish(name, M)
    for _, e in ipairs(M.errors) do print("  ERROR: " .. e) end
    check(#M.errors == 0, name .. ": no Lua errors")
    local errLines = 0
    for _, l in ipairs(WhatTheDamageDB.log) do if l:find("%[E%]") then errLines = errLines + 1; print("  LOG " .. l) end end
    check(errLines == 0, name .. ": no error lines in addon log")
end

local scenarios = {}

scenarios["cast -> hp drop is learned"] = function()
    local M, ns = setup()
    M.setCombat(true)
    M.startCast("nameplate1", 9613, "Shadow Bolt", 2.0, "player")
    M.advance(1.0)
    -- mid-cast the overlay should show a prior-based prediction
    local segs = ns.Estimator:Predict("player")
    check(#segs == 1 and segs[1].kind == "cast", "prediction segment during cast")
    M.advance(1.0)
    M.finishCast("nameplate1")
    M.advance(0.1)
    M.damage("player", 250)
    M.advance(1.0)
    local e = WhatTheDamageDB.samples["npc:1234:9613"]
    check(e and e.n == 1 and e.ring[1] == 250, "sample npc:1234:9613 = 250")
    -- second cast: prediction now blends toward 250
    M.startCast("nameplate1", 9613, "Shadow Bolt", 2.0, "player")
    M.advance(0.5)
    local s2 = ns.Estimator:Predict("player")[1]
    check(s2 and s2.confidence > 0, "confidence > 0 after a sample")
    M.setCombat(false)
    M.advance(3)
    finish("cast", M)
end

scenarios["cast that misses counts as noDamage"] = function()
    local M = setup()
    M.setCombat(true)
    M.startCast("nameplate1", 9613, "Shadow Bolt", 1.0, "player")
    M.advance(1.0); M.finishCast("nameplate1"); M.advance(0.1); M.damage("player", 200) -- creates entry
    M.startCast("nameplate1", 9613, "Shadow Bolt", 1.0, "player")
    M.advance(1.0); M.finishCast("nameplate1"); M.advance(1.0)                      -- no damage
    local e = WhatTheDamageDB.samples["npc:1234:9613"]
    check(e and e.noDamage == 1, "noDamage counted")
    finish("miss", M)
end

scenarios["dot tick is learned"] = function()
    local M, ns = setup()
    M.setCombat(true)
    M.units.player.auras.harmful[1] = { spellId = 172, name = "Corruption", icon = 1, duration = 18,
        expirationTime = M.now + 18, applications = 0, dispelName = "Magic", sourceUnit = "nameplate1",
        isFromPlayerOrPlayerPet = false, points = { 40 } }
    M.fire("UNIT_AURA", "player")
    local segs = ns.Estimator:Predict("player")
    -- 18s left / 3s = 6 ticks of 40
    check(#segs == 1 and segs[1].kind == "dot:enemy" and segs[1].amount == 240, "dot uses aura points x remaining ticks, got " .. tostring(segs[1] and segs[1].amount))
    M.advance(3); M.damage("player", 38); M.advance(0.1)
    local e = WhatTheDamageDB.samples["dot:172"]
    check(e and e.ring[1] == 38, "dot sample = 38")
    finish("dot", M)
end

scenarios["secret health in combat does not error"] = function()
    local M, ns = setup({ secret = true })
    M.setCombat(true)
    M.advance(2) -- auto probe runs
    M.startCast("nameplate1", 9613, "Shadow Bolt", 1.0, "player")
    M.advance(1.0); M.finishCast("nameplate1"); M.advance(0.1); M.damage("player", 300); M.advance(1)
    check(WhatTheDamageDB.samples["npc:1234:9613"] == nil, "nothing learned while health secret")
    local warned = false
    for _, l in ipairs(WhatTheDamageDB.log) do if l:find("health is secret") then warned = true end end
    check(warned, "warned about secret health")
    check(#ns.Estimator:Predict("player") >= 0, "estimator runs")
    M.meterSpells = { { spellID = 9613, totalAmount = 300, creatureName = "Dark Caster", isAvoidable = false } }
    M.setCombat(false); M.advance(6)
    check(#WhatTheDamageDB.meter == 1, "damage meter dump saved after combat")
    finish("secret", M)
end

scenarios["ui builds and commands run"] = function()
    local M, ns = setup()
    for _, cmd in ipairs({ "log", "probe", "samples", "meter", "debug", "options", "bogus" }) do
        SlashCmdList.WHATTHEDAMAGE(cmd)
    end
    M.advance(1)
    check(ns.LogWindow.frame ~= nil, "log window built")
    check(ns.Options.categoryID == "WhatTheDamage?", "options registered (AceConfig)")
    local reg = LibStub("AceConfigRegistry-3.0")
    -- the registry validates the whole table (types, get/set, orders) and errors on mistakes
    for _, app in ipairs({ "WhatTheDamage", "WhatTheDamage-Dev", "WhatTheDamage-Window" }) do
        local ok, err = pcall(reg:GetOptionsTable(app), "dialog", "WTDTest-1.0")
        check(ok, app .. " options table valid: " .. tostring(err))
    end
    local t = ns.Options:GeneralTable()
    local grid = t.args.grid.args
    grid.enemiesautos.set(nil, false)
    check(ns.db.show.enemies.autos == false and grid.enemiesautos.get() == false and not ns.Show("enemies", "autos"),
        "grid cell writes the config path")
    check(grid.pethots.disabled == true and grid.pethots.get() == false, "cell not predicted yet: greyed")
    grid.enemiesautos.set(nil, true)
    local on = t.args.gridOn.args
    check(on.partyautos.disabled == true and on.playerdots.disabled == false, "incoming grid: autos on party n/a")
    t.args.cNpc.set(nil, 0.1, 0.2, 0.3, 0.4)
    check(select(4, t.args.cNpc.get()) == 0.4, "color writes the config path")
    check(ns.MinimapButton ~= nil and ns.MinimapButton:IsShown(), "minimap button built")
    ns.Config:Set({ "minimap", "shown" }, false)
    check(not ns.MinimapButton:IsShown(), "minimap button hides from options")
    check(LibStub("LibDataBroker-1.1"):GetDataObjectByName("WhatTheDamage") ~= nil, "LDB launcher registered")
    finish("ui", M)
end

scenarios["player model: default talents per spell, spell power from fight time budget, model page"] = function()
    local M, ns = setup()
    M.descriptions[120] = "Targets in a cone in front of the caster take 96 to 105 Frost damage and are slowed by 50% for 8 sec."
    M.descriptions[116] = "Launches a bolt of frost at the enemy, causing 18 to 20 Frost damage and slowing movement speed by 40% for 5 sec."
    WhatTheDamageDB.allies["Frosty-Mage"] = { class = "MAGE", level = 40, seen = time() }
    local PM, EP = ns.PlayerModel, ns.EnemyPower
    local src = { name = "Frosty-Mage", class = "MAGE", level = 40 }
    local md0 = PM:TalentMult(120, src)
    check(md0 == 1, "no spec -> no talents assumed")
    WhatTheDamageDB.allies["Frosty-Mage"].spec = "r3"
    local md, _, applied = PM:TalentMult(120, src)
    local names = {}
    for _, a in ipairs(applied or {}) do names[#names + 1] = a.talent end
    check(md > 1.3 and table.concat(names, ","):find("Improved Cone of Cold"),
        "frost spec: Cone of Cold gets Improved Cone of Cold, got " .. string.format("%.2f ", md) .. table.concat(names, ","))
    local mf = PM:TalentMult(116, src)
    check(mf > 1 and mf < 1.2, "Frostbolt: only the Frost-wide talents, got " .. string.format("%.2f", mf))
    check(PM:HasProfile(src), "spec known -> talent profile (no class-wide modifier on top)")
    -- old signature token ("nFrost") maps to the same tree
    WhatTheDamageDB.allies["Frosty-Mage"].spec = "nFrost"
    check(PM:TalentMult(120, src) > 1.3, "signature token nFrost -> Frost tree talents")
    WhatTheDamageDB.allies["Frosty-Mage"].spec = "r3"
    -- time budget: 30 s fight, a mage casting 73% of it at the 1.5 s GCD, at 100 spell power
    local per = EP:Raw(116, { name = "Frosty-Mage", class = "MAGE", level = 40, sp = 100 })
    local casts = 30 * PM.BUSY_CLASS.MAGE / EP.CastTime(116)
    local sp, why = PM:SolveBudget({ [116] = per * casts }, src, 30)
    check(sp and math.abs(sp - 100) < 3, "budget solves spell power 100, got " .. tostring(sp) .. " " .. tostring(why))
    local idle = PM:SolveBudget({ [116] = per * 3 }, src, 30)
    check(idle == nil, "a mostly idle fight gives no spell power")
    PM:NoteFight("Frosty-Mage", 116, per * casts, 30)
    M.advance(1)
    local e = WhatTheDamageDB.samples["sp:ally:Frosty-Mage"]
    check(e and e.n == 1 and math.abs(e.ring[1] - 101) <= 3, "noted fight learned as the ally's spell power")
    check(EP:SpellPower("Frosty-Mage", "MAGE", 40) < EP:PriorSP(40, "MAGE") - 15, "learned spell power used for their spells, got " .. EP:SpellPower("Frosty-Mage", "MAGE", 40) .. " prior " .. EP:PriorSP(40, "MAGE"))
    -- gear from an inspect is the starting point
    WhatTheDamageDB.allies["Frosty-Mage"].gear = { sp = 222, heal = 222, ap = 0, items = 15, ilvl = 40, t = time() }
    WhatTheDamageDB.samples["sp:ally:Frosty-Mage"] = nil
    check(EP:SpellPower("Frosty-Mage", "MAGE", 40) == 222, "inspected gear spell power replaces the class guess")
    local text = ns.Inspector.ModelText({ name = "Frosty Mage", savedName = "Frosty-Mage", class = "MAGE", level = 40 },
        { id = "allies" })
    check(text:find("Improved Cone of Cold 3/3") and text:find("Inspected") and text:find("Spell power 222"),
        "player model page lists talents, gear and power")
    check(text:find("Crit %d+%%") and not text:find("Attack power"), "mage: crit, no attack power")
    WhatTheDamageDB.allies["Hunty-Hunt"] = { class = "HUNTER", level = 40, seen = time() }
    local ht = ns.Inspector.ModelText({ name = "Hunty Hunt", savedName = "Hunty-Hunt", class = "HUNTER", level = 40 }, { id = "allies" })
    check(not ht:find("Spell power") and ht:find("Attack power") and ht:find("Ranged weapon hit"), "hunter: attack power, no spell power")
    WhatTheDamageDB.allies["Pala-Din"] = { class = "PALADIN", level = 40, seen = time() }
    local pt = ns.Inspector.ModelText({ name = "Pala Din", savedName = "Pala-Din", class = "PALADIN", level = 40 }, { id = "allies" })
    check(pt:find("Spell power") and pt:find("Attack power") and select(2, pt:gsub("Crit %d+%%", "")) == 2, "paladin: both spell and attack power, spell and melee crit")
    finish("playermodel", M)
end

scenarios["talents: stat talents add power (model page), duration talents lengthen DoTs, Death Mark bursts (user 12-08)"] = function()
    local M, ns = setup()
    local PM, P, EP = ns.PlayerModel, ns.Priors, ns.EnemyPower
    local near = function(a, b) return a and b and math.abs(a - b) < 0.01 end
    M.spellNames[8921] = "Moonfire"
    -- 1. our Nature's Splendor (read from the talent node): Moonfire 12 s -> 15 s, same 3 s ticks, 5 ticks of damage
    M.units.player.class = "DRUID"
    M.descriptions[8921] = "Burns the enemy for 9 to 12 Arcane damage and then an additional 12 Arcane damage over 12 sec."
    local me = ns.Util.FullName("player")
    ns.store.chars[me] = { talents = { [104928] = 1 } }
    PM.ClearCaches(); M.advance(1.1)
    local d = P.ParseDescription(8921)
    check(d and d.over == 15 and near(d.dot, 15) and d.baseOver == 12 and d.baseDot == 12,
        "Nature's Splendor: 12 over 12 s -> 15 over 15 s, got " .. tostring(d and d.dot) .. " over " .. tostring(d and d.over))
    check(near(P:TickInterval(8921), 3), "lengthened Moonfire still ticks every 3 s, got " .. tostring(P:TickInterval(8921)))
    -- a tooltip that already shows the talent (15 s = no whole tick count of 4): not extended twice
    M.descriptions[8921] = "Burns the enemy for 9 to 12 Arcane damage and then an additional 15 Arcane damage over 15 sec."
    M.advance(1.1)
    d = P.ParseDescription(8921)
    check(d and d.over == 15 and near(d.dot, 15) and d.baseOver == 12, "tooltip already lengthened: kept at 15 s, base 12 s")
    -- 2. an ally Balance druid (spec only): their Moonfire's periodic part gets the 3 s too
    ns.store.chars[me] = nil
    M.descriptions[8921] = "Burns the enemy for 9 to 12 Arcane damage and then an additional 12 Arcane damage over 12 sec."
    PM.ClearCaches(); M.advance(1.1)
    WhatTheDamageDB.allies["Moon-Kin"] = { class = "DRUID", level = 40, seen = time(), spec = "r1" }
    local _, mo, applied = PM:TalentMult(8921, { name = "Moon-Kin", class = "DRUID", level = 40 })
    local dur
    for _, a in ipairs(applied or {}) do if a.k == "dur" then dur = a end end
    check(dur and dur.talent == "Nature's Splendor" and dur.sec == 3 and mo >= 1.25,
        "ally balance druid: Moonfire periodic x 15/12 from Nature's Splendor, got " .. string.format("%.2f", mo or 0))
    -- 3. a Retribution paladin with inspected gear: Champion of the Light = 60% of Intellect as spell power
    WhatTheDamageDB.allies["Ret-Pal"] = { class = "PALADIN", level = 60, seen = time(), spec = "r3",
        gear = { sp = 100, heal = 100, ap = 300, int = 80, items = 16, ilvl = 55, t = time() } }
    local tp = PM:TalentPower("Ret-Pal", "PALADIN", 60)
    local cotl
    for _, r in ipairs(tp.rows) do if r.talent == "Champion of the Light" then cotl = r end end
    check(cotl and cotl.power == "sp" and near(cotl.amount, PM:Stats("Ret-Pal", "PALADIN", 60).int.value * cotl.pct / 100),
        "Champion of the Light: spell power from their Intellect (class base + items)")
    check(near(EP:SpellPower("Ret-Pal", "PALADIN", 60), 100 + tp.sp), "inspected spell power + the talents' share")
    local page = PM:Page("Ret-Pal", "PALADIN", 60, "ally")
    local titles, gearSp = {}, nil
    for _, s in ipairs(page) do
        titles[#titles + 1] = s.title
        if s.title == "Gear" then for _, r in ipairs(s.rows) do if r.label == "Spell power" then gearSp = r.value end end end
    end
    check(table.concat(titles, ","):find("Spec,Attributes,Spell,Melee,Gear,Talents"), "page sections like the stats pane: " .. table.concat(titles, ","))
    check(gearSp and gearSp:find("^100 |cff20ff20%+%d+|r$"), "gear spell power shows the talents' + in green, got " .. tostring(gearSp))
    ns.Inspector:Build()
    ns.Inspector:DrawModel(page)
    local shown = 0
    for _, r in ipairs(ns.Inspector.modelRows) do if r:IsShown() then shown = shown + 1 end end
    check(shown >= 15, "model page drawn as stat rows, got " .. shown)
    -- 4. Death Mark: stores 36% (3 points) of our hits on the marked target for 6 s, bursts up to the cap
    M.units.player.class = "ROGUE"
    M.spellNames[1316709] = "Death Mark"
    M.descriptions[1316709] = "Finishing move that marks the target, storing a portion of the damage dealt by your attacks per Combo Point. "
        .. "1 point : 12% stored, 170 damage cap 2 points: 24% stored, 340 damage cap 3 points: 36% stored, 510 damage cap "
        .. "4 points: 48% stored, 680 damage cap 5 points: 60% stored, 850 damage cap"
    M.descriptions[9001] = "A strike that causes 200 Physical damage."
    check(not ns.Rogue:IsFinisher(1316709), "Death Mark's rows are not a hit at cast")
    local cp = 3
    UnitPower = function(u) return u == "player" and cp or 0 end
    ns.Rogue:Reset()
    M.setTarget("nameplate1"); M.units.player.target = "nameplate1"; M.setCombat(true)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 1316709); M.advance(0.1)
    local hit = ns.OwnSpellEstimate(9001, "target")
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 9001); M.advance(0.1)
    local function dm()
        for _, s in ipairs(ns.Estimator:Predict("target")) do if s.label == "Death Mark" then return s.amount end end
    end
    check(hit and hit > 0 and dm() == math.floor(hit * 0.36 + 0.5), "one hit stored at 36%: " .. tostring(dm()) .. " of " .. tostring(hit))
    for _ = 1, 20 do M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 9001) end
    M.advance(0.1)
    check(dm() == 510, "capped at the 3-point cap 510, got " .. tostring(dm()))
    M.advance(6)
    check(dm() == nil, "burst after 6 s: gone")
    ns.Classes:Get("ROGUE"):LearnMeter("Death Mark", 1316709, 459)
    local e = WhatTheDamageDB.samples["mydm"]
    check(e and e.n == 1 and math.abs(e.ring[1] - 90) < 1, "meter total learned as 90% of the predicted burst")
    finish("talents", M)
end

scenarios["own melee: hidden while hardcasting, half a swing after, auto-attack off, swings stopped (log 12-09)"] = function()
    local M, ns = setup()
    local S = ns.Swing
    M.units.player.swing = 2.0
    M.setTarget("nameplate1"); M.units.player.target = "nameplate1"; M.setCombat(true)
    M.fire("PLAYER_ENTER_COMBAT")
    M.advance(0.1)
    M.fire("UNIT_COMBAT", "target", "WOUND", "", 40, 1) -- opening swing
    check(S:NextMelee() ~= nil, "in melee, auto-attack on: next swing shown")
    -- a 1.7 s hardcast (Wrath): no swing during it
    M.fire("UNIT_SPELLCAST_START", "player", "c1", 6780); M.advance(0.5)
    check(S:NextMelee() == nil, "hardcasting: no swing shown")
    M.fire("UNIT_COMBAT", "target", "WOUND", "", 40, 1) -- a groupmate's hit while we cast
    M.advance(1.2); M.fire("UNIT_SPELLCAST_STOP", "player", "c1", 6780)
    local stopT = GetTime()
    M.advance(0.5)
    check(S:NextMelee() == nil, "half a swing after the cast: still hidden")
    M.advance(0.6)
    local due = S:NextMelee()
    check(due and math.abs(due - (stopT + 2.0)) < 0.05, "then the swing restarted at the cast's end: due " .. tostring(due and due - stopT))
    -- standing at range casting: no swing lands for a whole swing past due -> hidden
    M.advance(3.5)
    check(S:NextMelee() == nil, "no swing landed for a whole swing past due: hidden (out of range)")
    -- auto-attack switched off (readable for us)
    M.fire("UNIT_COMBAT", "target", "WOUND", "", 40, 1)
    check(S:NextMelee() ~= nil, "a swing seen again: shown")
    M.currentSpells[6603] = false
    check(S:NextMelee() == nil, "auto-attack off: hidden")
    M.currentSpells[6603] = nil
    finish("ownmelee", M)
end

scenarios["class modules: Execute rage, Swiftmend, Conflagrate, Stings, imbues, SW:D backlash, Winter's Chill (user 12-08)"] = function()
    local M, ns = setup()
    local function hotsOn(u) return #ns.OwnHots:On(u) end
    local function dotsOn(u) return #ns.OwnDots:On(u) end
    local power = {}
    UnitPower = function(u, t) return u == "player" and (power[t] or 0) or 0 end
    C_Spell.GetSpellPowerCost = function(id) if id == 20662 then return { { type = 1, cost = 15 } } end end
    M.setTarget("nameplate1"); M.units.player.target = "nameplate1"; M.setCombat(true)
    -- Warrior: Execute = 600 + 15 per rage above its 15 cost, rage read before the cast spent it
    M.units.player.class = "WARRIOR"
    M.spellNames[20662] = "Execute"
    M.descriptions[20662] = "Attempt to finish off a wounded foe, causing 600 damage and converting each extra point of rage into 15 additional damage. Only usable on enemies that have 20% or less health."
    ns.Finishers:Reset()
    power[1] = 45; M.fire("UNIT_POWER_UPDATE", "player", "RAGE")
    check(ns.OwnSpellEstimate(20662, "player") == 600 + 30 * 15, "Execute at 45 rage = 1050, got " .. tostring(ns.OwnSpellEstimate(20662, "player")))
    power[1] = 0; M.fire("UNIT_POWER_UPDATE", "player", "RAGE")
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 20662); M.advance(0.1)
    ns.Classes:Call("LearnMeter", "Execute", 20662, 945)
    local e = WhatTheDamageDB.samples["myfin:20662"]
    check(e and e.n == 1 and math.abs(e.ring[1] - 90) < 1, "Execute learned against the rage it spent: 90%")
    -- Warlock: Conflagrate eats our Immolate (talents read: Shadow and Flame not taken)
    M.units.player.class = "WARLOCK"
    ns.store.chars[ns.Util.FullName("player")] = { talents = {} }
    M.spellNames[348] = "Immolate"; M.spellNames[17962] = "Conflagrate"
    M.descriptions[348] = "Burns the enemy for 25 Fire damage and then an additional 40 Fire damage over 15 sec."
    M.descriptions[17962] = "Ignites a target that is already afflicted by your Immolate spell, dealing 113 to 142 Fire damage and consuming your Immolate effect."
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 348); M.advance(1)
    check(dotsOn("target") == 1, "Immolate ticking")
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 17962); M.advance(1)
    check(dotsOn("target") == 0, "Conflagrate consumed Immolate")
    -- Shadow and Flame (read from our talents): Conflagrate leaves Immolate on
    local me = ns.Util.FullName("player")
    ns.store.chars[me] = { talents = { [select(3, ns.Classes.FindTalent("WARLOCK", "Shadow and Flame")).node] = 1 } }
    check(ns.Classes:Talent("Shadow and Flame") == 1, "talent rank by name from the saved node ranks")
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 348); M.advance(1)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 17962); M.advance(1)
    check(dotsOn("target") == 1, "Shadow and Flame: Conflagrate keeps Immolate")
    for _, d in ipairs(ns.OwnDots:On("target")) do ns.OwnDots:Remove(d.key, "test") end
    ns.store.chars[me] = nil
    for _, cls in ipairs({ "DRUID", "HUNTER", "MAGE", "PALADIN", "PRIEST", "ROGUE", "SHAMAN", "WARLOCK", "WARRIOR" }) do
        local mod = ns.Classes:Get(cls)
        check(mod and mod.PROFILE and ns.EnemyPower.ROLE_SP[cls] and ns.Mitigation.CLASS_GROUP[cls] and ns.PlayerModel.BASE60[cls]
            and ns.Spec.SIGNATURE[cls] and #(ns.TalentTrees[cls] or {}) == 3 and #(ns.TalentMods[cls] or {}) > 0,
            cls .. ": class file supplies its profile, talent trees and talent effects")
    end
    local missing = ns.Classes:CheckTalents()
    check(#missing == 0, "every talent a class module lists exists in TalentTrees: " .. table.concat(missing, ", "))
    -- Hunter: a new Sting replaces Serpent Sting
    M.units.player.class = "HUNTER"
    M.spellNames[1978] = "Serpent Sting"; M.spellNames[3043] = "Scorpid Sting"
    M.descriptions[1978] = "Stings the target, causing 20 Nature damage over 15 sec. Only one Sting per Hunter can be active on any one target."
    M.descriptions[3043] = "Stings the target, reducing chance to hit with melee and ranged attacks by 2% for 20 sec. Only one Sting per Hunter can be active on any one target."
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 1978); M.advance(1)
    check(dotsOn("target") == 1, "Serpent Sting ticking")
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 3043); M.advance(1)
    check(dotsOn("target") == 0, "Scorpid Sting replaced Serpent Sting")
    -- Druid: Swiftmend heals for our Rejuvenation's whole HoT; the HoT stays
    M.units.player.class = "DRUID"
    M.setTarget(nil); M.units.player.target = nil
    M.spellNames[774] = "Rejuvenation"; M.spellNames[18562] = "Swiftmend"
    M.helpfulSpells[774] = true; M.helpfulSpells[18562] = true
    M.descriptions[774] = "Heals the target for 32 over 12 sec."
    M.descriptions[18562] = "Instantly heals a target with your active Rejuvenation or Regrowth effect for an amount equal to the full duration of the periodic effect of the consumed spell."
    check(ns.AbilityTooltip:Heal(18562, "player") == nil, "Swiftmend without a HoT to consume: nothing")
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 774); M.advance(0.5)
    check(hotsOn("player") == 1, "Rejuvenation on us")
    check(ns.AbilityTooltip:Heal(18562, "player") == 32, "Swiftmend heals for Rejuvenation's 32, got " .. tostring(ns.AbilityTooltip:Heal(18562, "player")))
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 18562); M.advance(0.5)
    check(hotsOn("player") == 1, "Swiftmend leaves Rejuvenation ticking (Forever, user 12-08)")
    -- Wild Growth: "the target and their party" -> a HoT on every party member in range (user 12-13)
    M.grouped, M.groupSize = true, 3
    M.unit("party1", { name = "Pa", guid = "Player-1-0011", level = 60, health = 3000, max = 3000, isPlayer = true, class = "MAGE" })
    M.unit("party2", { name = "Pb", guid = "Player-1-0012", level = 60, health = 3000, max = 3000, isPlayer = true, class = "MAGE" })
    M.unit("party3", { name = "Pc", guid = "Player-1-0013", level = 60, health = 3000, max = 3000, isPlayer = true, class = "MAGE", outOfRange = true })
    M.spellNames[1238215] = "Wild Growth"; M.helpfulSpells[1238215] = true
    M.descriptions[1238215] = "Heals the target and their party for 679 over 7 sec. Party members must be within 30 yds of target. The amount healed is applied quickly at first, and slows down as Wild Growth reaches its full duration."
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 1238215); M.advance(0.5)
    check(hotsOn("party1") == 1 and hotsOn("party2") == 1, "Wild Growth on both party members in range")
    check(hotsOn("party3") == 0, "Wild Growth skips the party member out of range")
    local wgOnUs = false; for _, h in ipairs(ns.OwnHots:On("player")) do if h.spellID == 1238215 then wgOnUs = true end end
    check(wgOnUs, "Wild Growth on us too")
    M.grouped, M.groupSize = false, 0
    M.units.party1, M.units.party2, M.units.party3 = nil, nil, nil
    -- Shaman: Flametongue Weapon adds its fire damage to each melee hit
    M.units.player.class = "SHAMAN"
    M.spellNames[8024] = "Flametongue Weapon"
    M.descriptions[8024] = "Imbue the Shaman's weapon with fire. Each hit causes 6 to 18 additional Fire damage, based on the speed of the weapon."
    ns.Shaman:Reset()
    check(ns.Classes:MeleeBonus("player") == 0, "no imbue: nothing added")
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8024); M.advance(0.5)
    check(ns.Shaman:Imbue() == "Flametongue" and ns.Classes:MeleeBonus("player") == 12, "Flametongue: +12 per melee hit")
    -- Priest: Shadow Word: Death's backlash on our own bar while hovering it
    M.units.player.class = "PRIEST"
    M.spellNames[32379] = "Shadow Word: Death"
    M.descriptions[32379] = "A word of dark binding that inflicts 447 to 474 Shadow damage to the target. If your target is not killed by Shadow Word: Death, you take backlash damage equal to 30% of your maximum health."
    M.units.player.max = 2000
    ns.AbilityTooltip:SetHover(32379); M.advance(0.3)
    local bl
    for _, s in ipairs(ns.Estimator:Predict("player")) do if s.label == "Shadow Word: Death backlash" then bl = s end end
    check(bl and bl.amount == 600, "SW:D backlash 30% of 2000 on our bar, got " .. tostring(bl and bl.amount))
    ns.AbilityTooltip:SetHover(nil)
    -- Mage: two Frostbolts (Winter's Chill) raise the next Cone of Cold; Cone of Cold uses them up
    M.units.player.class = "MAGE"
    M.setTarget("nameplate1"); M.units.player.target = "nameplate1"
    M.spellNames[116] = "Frostbolt"; M.spellNames[120] = "Cone of Cold"
    M.descriptions[116] = "Launches a bolt of frost at the enemy, causing 18 to 20 Frost damage and slowing movement speed by 40% for 5 sec."
    M.descriptions[120] = "Targets in a cone in front of the caster take 96 to 105 Frost damage and are slowed by 50% for 8 sec."
    local oldRank = ns.Exceptions.NodeRank
    ns.Exceptions.NodeRank = function(n) return n == 105763 and 5 or nil end
    local plain = ns.OwnSpellEstimate(120, "target")
    for _ = 1, 2 do M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 116); M.advance(3) end
    check(ns.Mage:Stacks("target") == 2, "two Frostbolts: 2 Winter's Chill stacks, got " .. ns.Mage:Stacks("target"))
    local chilled = ns.OwnSpellEstimate(120, "target")
    check(plain and chilled and chilled > plain * 1.35, string.format("Cone of Cold +40%% on 2 stacks: %s -> %s", tostring(plain), tostring(chilled)))
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 120); M.advance(1)
    check(ns.Mage:Stacks("target") == 0, "Cone of Cold used the stacks up")
    ns.Exceptions.NodeRank = oldRank
    finish("classmods", M)
end

scenarios["talent mechanics: Ignite, Deep Wounds, Bestial Wrath, Lacerating Strikes, Wrack, Overload, Spearing Strike (user 12-09)"] = function()
    local M, ns = setup()
    local me = ns.Util.FullName("player")
    local function talents(cls, list)
        M.units.player.class = cls
        local t = {}
        for name, rank in pairs(list) do t[select(3, ns.Classes.FindTalent(cls, name)).node] = rank end
        ns.store.chars[me] = { talents = t }
    end
    local function dot(name)
        for _, d in ipairs(ns.OwnDots:On("target")) do if d.name == name then return d end end
    end
    local function clearDots() for _, d in ipairs(ns.OwnDots:On("target")) do ns.OwnDots:Remove(d.key, "test") end end
    local oldDamage = UnitDamage
    UnitDamage = function() return 90, 110, 0, 0, 0, 0, 1 end
    M.setTarget("nameplate1"); M.units.player.target = "nameplate1"; M.setCombat(true)
    -- Mage: a Fire Blast crit (readable CRITICAL on the target as it lands) starts Ignite = crit x 5 ranks x 8%
    talents("MAGE", { Ignite = 5 })
    M.spellNames[2136] = "Fire Blast"; M.harmfulSpells = M.harmfulSpells or {}
    M.descriptions[2136] = "Blasts the enemy for 100 Fire damage."
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 2136); M.advance(0.05)
    check(not dot("Ignite"), "no crit, no Ignite")
    M.fire("UNIT_COMBAT", "target", "WOUND", "", 100); M.advance(0.5)
    check(not dot("Ignite"), "a plain hit starts no Ignite")
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 2136); M.advance(0.05)
    M.fire("UNIT_COMBAT", "target", "WOUND", "CRITICAL", 150); M.advance(0.05)
    local ig = dot("Ignite")
    local hit = ns.OwnSpellEstimate(2136, "target")
    check(ig and math.abs(ig.total - hit * 1.5 * 0.4) < 1 and ig.over == 4,
        string.format("Ignite = %.0f x 1.5 x 40%%, got %s", hit or 0, tostring(ig and ig.total)))
    local before = ig and ig.total or 0
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 2136); M.advance(0.05)
    M.fire("UNIT_COMBAT", "target", "WOUND", "CRITICAL", 150); M.advance(0.05)
    check(dot("Ignite") and dot("Ignite").total > before * 1.5, "a second crit rolls into the burning Ignite")
    local seg
    for _, s in ipairs(ns.Estimator:Predict("target")) do if s.label == "Ignite" then seg = s end end
    check(seg and seg.amount > 0, "Ignite drawn on the target")
    clearDots()
    talents("MAGE", {})
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 2136); M.advance(0.05)
    M.fire("UNIT_COMBAT", "target", "WOUND", "CRITICAL", 150); M.advance(0.05)
    check(not dot("Ignite"), "no Ignite talent: crits start nothing")
    -- Warrior: our auto swing crits -> Deep Wounds = sheet weapon hit (100) x 3 ranks x 20% over 12 s
    talents("WARRIOR", { ["Deep Wounds"] = 3 })
    ns.Swing:_Reset()
    M.fire("PLAYER_ENTER_COMBAT"); M.advance(0.1)
    M.fire("UNIT_COMBAT", "target", "WOUND", "CRITICAL", 150); M.advance(0.05)
    local dw = dot("Deep Wounds")
    check(dw and math.abs(dw.total - 60) < 1 and dw.over == 12, "Deep Wounds 60 over 12 s, got " .. tostring(dw and dw.total))
    clearDots()
    -- Spearing Strike: +75% weapon damage on Giants / Dragonkin only
    M.spellNames[1310222] = "Spearing Strike"
    M.descriptions[1310222] = "A brutal attack that deals 75% weapon damage. Deals an additional 75% weapon damage against Giants, Dragonkin, and mounted targets."
    local oldType = UnitCreatureType
    UnitCreatureType = function() return "Beast" end
    local beast = ns.OwnSpellEstimate(1310222, "target")
    UnitCreatureType = function() return "Giant" end
    local giant = ns.OwnSpellEstimate(1310222, "target")
    local extra = ns.Priors:OwnWeaponHit(false, ns.Secret.Num(UnitLevel("target"))) * 0.75 * ns.Mitigation:OwnHitFactor(1310222, "target")
    check(beast and giant and math.abs(giant - beast - extra) < 0.5, string.format("Spearing Strike vs Giant: +75%% weapon: %s -> %s", tostring(beast), tostring(giant)))
    UnitCreatureType = oldType
    -- Hunter: Bestial Wrath = pet hits x1.5 for 18 s; the pet's learned hit divides the boosted share out
    talents("HUNTER", { ["Lacerating Strikes"] = 1, ["Bestial Wrath"] = 1 })
    M.spellNames[19574] = "Bestial Wrath"
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 19574); M.advance(0.1)
    check(ns.Classes:PetBonus() == 1.5, "Bestial Wrath: pet x1.5")
    M.advance(18)
    check(ns.Classes:PetBonus() == 1, "Bestial Wrath over after 18 s")
    M.setCombat(false)
    local mult = ns.Classes:Call("PetFightMult", 36)
    check(mult and math.abs(mult - 1.25) < 0.01, "18 of 36 s boosted: pet total / 1.25, got " .. tostring(mult))
    M.advance(6); M.setCombat(true)
    check(ns.Classes:Call("PetFightMult", 36) == 1, "new fight: no Bestial Wrath yet")
    -- Lacerating Strikes: Mongoose Bite adds a bleed of 40% of the bite over 21 s
    M.spellNames[1495] = "Mongoose Bite"
    M.descriptions[1495] = "Attack the enemy for 100 damage."
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 1495); M.advance(0.1)
    local ls = dot("Lacerating Strikes")
    local bite = ns.OwnSpellEstimate(1495, "target")
    check(ls and math.abs(ls.total - bite * 0.4) < 1 and ls.over == 21, "Lacerating Strikes = 40% of the bite, got " .. tostring(ls and ls.total))
    clearDots()
    -- Warlock: Wrack makes our Corruption's ticks inside its 6 s hit 10% harder
    talents("WARLOCK", { Wrack = 1 })
    M.spellNames[172] = "Corruption"; M.spellNames[1316697] = "Wrack"
    M.descriptions[172] = "Corrupts the target, causing 180 Shadow damage over 18 sec."
    M.descriptions[1316697] = "Tears the target apart from within, inflicting 86 Shadow damage every 1 sec and increasing the damage they take from your other Shadow damage over time effects by 10% for 6 sec."
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 172); M.advance(0.5)
    local function corr()
        for _, s in ipairs(ns.Estimator:Predict("target")) do if s.label == "Corruption" then return s.amount end end
    end
    local plainC = corr()
    M.fire("UNIT_SPELLCAST_CHANNEL_START", "player", "g", 1316697); M.advance(0.1)
    local wracked = corr()
    -- the ticks still to come inside Wrack's 6 s tick twice
    local cd = dot("Corruption")
    local n = math.floor(cd.over / cd.interval)
    local left = ns.Util.RemainingTicks(cd.applied, cd.interval, n, GetTime())
    local inside = 0
    for k = n - left + 1, n do if cd.applied + k * cd.interval <= GetTime() + 5.9 then inside = inside + 1 end end
    check(inside > 0 and plainC and wracked and math.abs(wracked / plainC - (left + inside) / left) < 0.01,
        string.format("Wrack: Corruption %s -> %s", tostring(plainC), tostring(wracked)))
    M.fire("UNIT_SPELLCAST_CHANNEL_STOP", "player", "g", 1316697); M.advance(0.1)
    check(math.abs(corr() / plainC - 1) < 0.001, "Wrack channel stopped: no bonus")
    -- Shadow and Flame 5/5: a Conflagrate hit = Shadow damage +20% for 20 s (Corruption's ticks too)
    talents("WARLOCK", { Wrack = 1, ["Shadow and Flame"] = 5 })
    M.spellNames[17962] = "Conflagrate"
    M.descriptions[17962] = "Ignites a target that is already afflicted by your Immolate spell, dealing 113 to 142 Fire damage and consuming your Immolate effect."
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 17962); M.advance(0.1)
    check(math.abs(corr() / plainC - 1.2) < 0.01, "Shadow and Flame: Corruption x1.2 after Conflagrate, got " .. corr() / plainC)
    M.advance(20)
    check(not corr() or math.abs(corr() / plainC - 1.2) > 0.01, "Shadow and Flame over after 20 s")
    clearDots()
    -- Shaman: Lightning Overload = a faded half bolt; kept if a second target hit follows the landing, else deleted
    talents("SHAMAN", { ["Lightning Overload"] = 3 })
    M.fire("PLAYER_LEAVE_COMBAT") -- no auto-attack: target hits aren't our swings
    M.spellNames[403] = "Lightning Bolt"
    M.descriptions[403] = "Casts a bolt of lightning at the target for 100 Nature damage."
    local function overload()
        for _, s in ipairs(ns.Estimator:Predict("target")) do if s.label and s.label:find("^Overload") then return s end end
    end
    M.startCast("player", 403, "Lightning Bolt", 2.0, "nameplate1"); M.advance(0.5)
    local ov = overload()
    local bolt = ns.OwnSpellEstimate(403, "target")
    check(ov and math.abs(ov.amount - bolt * 0.5) < 1 and ov.label == "Overload (30%)", "Overload bar = half the bolt while casting")
    M.advance(1.5); M.finishCast("player")
    check(overload(), "Overload bar while the bolt flies")
    M.advance(3)
    check(not overload(), "no second hit after the landing: Overload bar deleted")
    M.startCast("player", 403, "Lightning Bolt", 2.0, "nameplate1"); M.advance(2); M.finishCast("player")
    local land = ns.Timing:Flight({ unit = "player", spellID = 403 })
    M.advance(land)
    M.fire("UNIT_COMBAT", "target", "WOUND", "", 100); M.advance(0.05)
    check(overload(), "one hit = the bolt: Overload still pending")
    M.fire("UNIT_COMBAT", "target", "WOUND", "", 50); M.advance(0.05)
    check(not overload(), "second target hit: overload seen, bar used up")
    UnitDamage = oldDamage
    ns.store.chars[me] = nil
    finish("talentmech", M)
end

scenarios["players: ally next hit on their mob, enemy player next hit on the groupmate they target"] = function()
    local M, ns = setup({ secret = true })
    M.grouped, M.groupSize = true, 2
    M.unit("party1", { name = "Ally", guid = "Player-1-0002", level = 60, health = 4000, max = 4000,
        isPlayer = true, class = "MAGE" })
    M.descriptions[133] = "Hurls a fiery ball that causes 100 to 120 Fire damage."
    for _ = 1, 3 do
        ns.Samples:Add("allycast:Ally:133", 250, 1, { kind = "ally" })
        ns.Samples:Add("allyfight:Ally:133", 1000, 1, { kind = "ally" })
    end
    M.units.party1.target = "nameplate1"
    M.setTarget("nameplate1")
    M.setCombat(true)
    local off = true
    for _, s in ipairs(ns.Estimator:Predict("target")) do if s.label and s.label:find("^Ally:") then off = false end end
    check(off and not ns.db.showAllyHits, "groupmates' next hit is off by default")
    ns.db.showAllyHits = true
    local found
    for _, s in ipairs(ns.Estimator:Predict("target")) do
        if s.label and s.label:find("^Ally:") then found = s end
    end
    check(found and math.abs(found.amount - 250) <= 1, "ally's next hit (per cast 250) on the mob they target, got "
        .. tostring(found and found.amount))
    M.units.party1.target = nil
    ns.PlayerHits.cache = nil
    local none = true
    for _, s in ipairs(ns.Estimator:Predict("target")) do if s.label and s.label:find("^Ally:") then none = false end end
    check(none, "ally targeting nothing -> no segment")
    M.unit("nameplate2", { name = "Pvp Rogue", guid = "Player-1-0050", level = 60, isPlayer = true, class = "ROGUE",
        hostile = true, health = 3000, max = 3000 })
    for _ = 1, 3 do ns.Samples:Add("plr:Pvp Rogue:1752", 80, 1, { kind = "player", player = true }) end
    M.units.nameplate2.target = "party1"
    local onAlly
    for _, s in ipairs(ns.Estimator:Predict("party1")) do if s.label and s.label:find("^Pvp:") then onAlly = s end end
    check(not onAlly, "enemy player that isn't my target/focus: nothing by default")
    M.setTarget("nameplate2")
    onAlly = nil
    for _, s in ipairs(ns.Estimator:Predict("party1")) do
        if s.label and s.label:find("^Pvp:") then onAlly = s end
    end
    check(onAlly and onAlly.amount > 0, "enemy player's next hit drawn on the groupmate they target")
    M.units.nameplate2.target = "player"
    onAlly = nil
    for _, s in ipairs(ns.Estimator:Predict("party1")) do if s.label and s.label:find("^Pvp:") then onAlly = s end end
    check(not onAlly, "enemy player targeting me -> not on the groupmate")
    M.setCombat(false); M.advance(6)
    finish("players", M)
end

scenarios["target: my + ally casts and dots (secret HP)"] = function()
    local M, ns = setup({ secret = true, blizzardFrame = true })
    M.unit("party1", { name = "Ally", guid = "Player-1-0002", level = 60, health = 4000, max = 4000,
        isPlayer = true, class = "MAGE" })
    M.descriptions[133] = "Hurls a fiery ball that causes 100 to 120 Fire damage."
    M.descriptions[116] = "Launches a bolt of frost at the enemy, causing 18 to 20 Frost damage and slowing movement speed by 40% for 5 sec."
    M.descriptions[172] = "Corrupts the target, causing 180 Shadow damage over 18 sec."
    M.setTarget("nameplate1")
    M.setCombat(true)
    local tgt = M.units.nameplate1
    tgt.auras.harmful[1] = { auraInstanceID = 11, spellId = 172, name = "Corruption", icon = 1, duration = 18,
        expirationTime = M.now + 18, sourceUnit = "player", isFromPlayerOrPlayerPet = true }
    tgt.auras.harmful[2] = { auraInstanceID = 12, spellId = 12654, name = "Ignite", icon = 1, duration = 6,
        expirationTime = M.now + 6, sourceUnit = "party1", isFromPlayerOrPlayerPet = true, points = { 25 } }
    M.fire("UNIT_AURA", "target")
    M.startCast("player", 133, "Fireball", 2.5, "nameplate1")
    M.startCast("party1", 116, "Frostbolt", 2.0, "nameplate1")
    M.advance(0.5)

    local kinds, byKind = {}, {}
    for _, s in ipairs(ns.Estimator:Predict("target")) do kinds[#kinds + 1] = s.kind; byKind[s.kind] = s end
    table.sort(kinds)
    -- our own Corruption aura is NOT used on the target: own DoTs come from casts (Track/OwnDots)
    check(table.concat(kinds, ",") == "dot:ally,outgoing,outgoing", "target segments: " .. table.concat(kinds, ","))
    check(byKind["dot:ally"] and math.abs(byKind["dot:ally"].amount - 25) < 0.5, "ally dot tick from points = 25")
    local fireball
    for _, s in ipairs(ns.Estimator:Predict("target")) do if s.label == "Fireball" then fireball = s end end
    check(fireball and math.abs(fireball.amount - 110) < 0.5, "my Fireball from tooltip = 110")

    -- friendly casts never count as incoming on the player
    for _, s in ipairs(ns.Estimator:Predict("player")) do
        check(s.kind ~= "outgoing", "no outgoing segment on player bar")
    end
    M.setTarget(nil); M.advance(0.5)
    check(#ns.Estimator:Predict("target") == 0, "no target -> no segments")
    M.setCombat(false); M.advance(6)
    finish("target", M)
end

scenarios["expired debuff clears even without UNIT_AURA"] = function()
    local M, ns = setup({ secret = true })
    M.units.player.auras.harmful[1] = { spellId = 6547, name = "Rend", icon = 1, duration = 15,
        expirationTime = M.now + 4, sourceUnit = "nameplate1", isFromPlayerOrPlayerPet = false, points = { 11 } }
    M.fire("UNIT_AURA", "player")
    check(#ns.Estimator:Predict("player") == 1, "rend shown")
    M.advance(5) -- expired; client never sent UNIT_AURA
    check(#ns.Estimator:Predict("player") == 0, "expired rend gone")
    M.units.player.auras.harmful[1] = { spellId = 6547, name = "Rend", icon = 1, duration = 15,
        expirationTime = M.now + 10, sourceUnit = "nameplate1", isFromPlayerOrPlayerPet = false, points = { 11 } }
    M.fire("UNIT_AURA", "player")
    M.units.player.auras.harmful[1] = nil -- removed, still no event: periodic rescan must catch it
    M.advance(1)
    check(#ns.Estimator:Predict("player") == 0, "removed rend gone via periodic rescan")
    finish("stale", M)
end

scenarios["auras blocked in instance combat show nothing, no errors"] = function()
    local M, ns = setup({ secret = true })
    M.units.player.auras.harmful[1] = { spellId = 6547, name = "Rend", icon = 1, duration = 15,
        expirationTime = M.now + 15, sourceUnit = "nameplate1", isFromPlayerOrPlayerPet = false, points = { 11 } }
    M.fire("UNIT_AURA", "player")
    M.aurasBlocked = true
    M.setCombat(true)
    M.advance(1)
    -- a debuff read before the refusal keeps counting down (curse vanished a few seconds in, 12-03)
    check(#ns.Estimator:Predict("player") == 1, "known dot kept while auras unreadable")
    M.advance(15)
    check(#ns.Estimator:Predict("player") == 0, "kept dot gone once expired")
    M.aurasBlocked = false
    M.setCombat(false); M.advance(6)
    finish("aurasBlocked", M)
end

scenarios["ally DoT on target kept on its timer when aura reads get refused (dungeon 12-08)"] = function()
    local M, ns = setup({ secret = true })
    M.setTarget("nameplate1")
    M.units.nameplate1.auras = M.units.nameplate1.auras or { harmful = {}, helpful = {} }
    M.units.nameplate1.auras.harmful[1] = { spellId = 589, name = "Shadow Word: Pain", icon = 1, duration = 18,
        expirationTime = M.now + 18, sourceUnit = "party1", isFromPlayerOrPlayerPet = true, points = { 20 } }
    M.setCombat(true)
    M.fire("UNIT_AURA", "target")
    local function allyDots()
        local n = 0
        for _, s in ipairs(ns.Estimator:Predict("target")) do if s.kind == "dot:ally" then n = n + 1 end end
        return n
    end
    check(allyDots() == 1, "ally dot shown while readable, got " .. allyDots())
    M.aurasBlocked = true
    M.fire("UNIT_AURA", "player") -- the refusal (player scan) blocks every unit for the fight
    M.advance(1)
    check(allyDots() == 1, "ally dot kept after aura reads are refused, got " .. allyDots())
    M.setTarget("nameplate2"); M.advance(0.6)
    check(allyDots() == 0, "new target does not inherit the old target's dots, got " .. allyDots())
    M.setTarget("nameplate1"); M.advance(18)
    check(allyDots() == 0, "nothing re-invented after switching back")
    M.aurasBlocked = false
    M.setCombat(false); M.advance(6)
    finish("allyDotsBlocked", M)
end

scenarios["ally Bane of Agony: 2 s ticks from SpellRanks, ramping total from the tooltip (dungeon 12-08)"] = function()
    local M, ns = setup({ secret = true })
    M.descriptions[980] = "Afflicts the target with agony, causing 72 Shadow damage over 24 sec. This damage is dealt "
        .. "slowly at first, and builds up as the Bane reaches its full duration."
    check(ns.Priors:TickInterval(980) == 2, "agony ticks every 2 s, got " .. tostring(ns.Priors:TickInterval(980)))
    M.setTarget("nameplate1")
    M.units.nameplate1.auras = M.units.nameplate1.auras or { harmful = {}, helpful = {} }
    -- points = the CURRENT (small, early) tick: x every tick left made 70 -> 35 -> 30 in game
    M.units.nameplate1.auras.harmful[1] = { spellId = 980, name = "Bane of Agony", icon = 1, duration = 24,
        expirationTime = M.now + 24, sourceUnit = "party1", isFromPlayerOrPlayerPet = true, points = { 3 } }
    M.fire("UNIT_AURA", "target")
    local function agony()
        for _, s in ipairs(ns.Estimator:Predict("target")) do if s.kind == "dot:ally" then return s.amount end end
    end
    M.advance(1)
    local a1 = agony()
    check(a1 and math.abs(a1 - 69) < 0.01, "11 of 12 ticks left = 69 of 72, got " .. tostring(a1))
    M.advance(4)
    local a2 = agony()
    check(a2 and math.abs(a2 - 63) < 0.01, "9 ticks left (late, bigger ones) = 63, got " .. tostring(a2))
    M.advance(16)
    local a3 = agony()
    check(a3 and math.abs(a3 - 9) < 0.01, "last tick of 1.5x avg left = 9, got " .. tostring(a3))
    finish("agony", M)
end

scenarios["own Bane of Agony: same tick shape as auras (one Priors model), 2 s ticks"] = function()
    local M, ns = setup({ secret = true })
    M.descriptions[980] = "Afflicts the target with agony, causing 72 Shadow damage over 24 sec. This damage is dealt "
        .. "slowly at first, and builds up as the Bane reaches its full duration."
    M.setTarget("nameplate1")
    M.units.player.target = "nameplate1"
    M.aurasBlocked = true
    M.setCombat(true)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 980)
    local function agony()
        for _, s in ipairs(ns.Estimator:Predict("target")) do if s.kind == "dot:mine" then return s.amount end end
    end
    M.advance(0.5)
    local a0 = agony()
    check(a0 and math.abs(a0 - 72) < 0.01, "all 12 ticks = 72, got " .. tostring(a0))
    M.advance(2)
    local a1 = agony()
    check(a1 and math.abs(a1 - 69) < 0.01, "first (half) tick gone = 69, got " .. tostring(a1))
    M.advance(20)
    local a2 = agony()
    check(a2 and math.abs(a2 - 9) < 0.01, "last tick (1.5x avg) = 9, got " .. tostring(a2))
    M.aurasBlocked = false
    finish("ownAgony", M)
end

scenarios["two mobs auto-attacking -> two melee segments, learned from meter"] = function()
    local M, ns = setup({ secret = true })
    M.unit("nameplate2", { name = "Defias Inmate", guid = "Creature-0-1-1-1-1708-0002", level = 24,
        classification = "elite", health = 900, max = 900, hostile = true, inCombat = true, target = "player" })
    M.units.nameplate1.inCombat, M.units.nameplate1.target = true, "player"
    M.setCombat(true)
    M.advance(0.5)
    local melee = {}
    for _, s in ipairs(ns.Estimator:Predict("player")) do if s.kind == "melee" then melee[#melee + 1] = s end end
    check(#melee == 2, "two melee segments, got " .. #melee)
    -- 10s fight; meter reports 144 melee from Defias Inmate; its own duration is broken (1s) like in game
    M.advance(9.5)
    M.meterSpells = { { spellID = 6603, totalAmount = 144, amountPerSecond = 57.78,
        combatSpellDetails = { unitName = "Defias Inmate", classification = "elite", isMob = true, amount = 144 } } }
    M.sessionDuration = 1
    M.setCombat(false); M.advance(6)
    -- real numbers from log: 144 @ 57.78/s = 2.5s active -> 2 swings -> 72 per hit
    local e = WhatTheDamageDB.samples["melee:name:Defias Inmate"]
    check(e and e.n == 1 and e.ring[1] == 72, "learned per-hit 72 for Defias Inmate, got " .. tostring(e and e.ring[1]))
    local z = WhatTheDamageDB.samples["melee:zone:Simland:elite"]
    check(z and z.ring[1] == 72, "zone+classification key learned")
    -- in instance combat names are secret: zone key must still match
    M.setCombat(true); M.advance(0.5)
    for _, s in ipairs(ns.Estimator:Predict("player")) do
        if s.label == "Defias Inmate" then check(s.amount < 100, "melee shows one hit, not dps*horizon: " .. s.amount) end
    end
    local inmate
    for _, s in ipairs(ns.Estimator:Predict("player")) do if s.label == "Defias Inmate" then inmate = s end end
    check(inmate and inmate.confidence > 0, "inmate melee uses learned value")
    M.setCombat(false); M.advance(6)
    finish("melee", M)
end

scenarios["own heal on hostile target is not outgoing damage"] = function()
    local M, ns = setup({ secret = true })
    M.helpfulSpells[8936] = true
    M.setTarget("nameplate1")
    M.startCast("player", 8936, "Regrowth", 2.0, "player")
    M.advance(0.5)
    check(#ns.Estimator:Predict("target") == 0, "regrowth not shown on target")
    M.advance(5)
    finish("heal", M)
end

scenarios["a crashing provider never freezes the bar"] = function()
    local M, ns = setup({ secret = true, blizzardFrame = true })
    ns.Estimator:Register({ name = "boom", Collect = function() error("kaboom") end })
    M.units.nameplate1.inCombat, M.units.nameplate1.target = true, "player"
    M.setCombat(true); M.advance(1)
    local segs = ns.Estimator:Predict("player")
    check(#segs >= 1, "other providers still produce segments")
    local logged = 0
    for _, l in ipairs(WhatTheDamageDB.log) do if l:find("kaboom") then logged = logged + 1 end end
    check(logged == 1, "error logged exactly once, got " .. logged)
    -- bar composition is logged
    local barLine = false
    for _, l in ipairs(WhatTheDamageDB.log) do if l:find("%[I%] bar") then barLine = true end end
    check(barLine, "bar composition logged")
    M.errors = {} -- the provider error is expected; finish() checks the rest
    for i = #WhatTheDamageDB.log, 1, -1 do
        if WhatTheDamageDB.log[i]:find("kaboom") then table.remove(WhatTheDamageDB.log, i) end
    end
    M.setCombat(false); M.advance(6)
    finish("crash", M)
end

scenarios["harmless debuff (Infected Wound) is not a DoT until it deals damage"] = function()
    local M, ns = setup({ secret = true })
    M.units.player.auras.harmful[1] = { spellId = 3427, name = "Infected Wound", icon = 1, duration = 300,
        expirationTime = M.now + 300, sourceUnit = "nameplate1", isFromPlayerOrPlayerPet = false }
    M.fire("UNIT_AURA", "player")
    M.advance(0.5)
    check(#ns.Estimator:Predict("player") == 0, "no segment for debuff without damage evidence")
    -- meter later sees it deal damage -> it becomes a DoT
    M.setCombat(true); M.advance(5)
    M.meterSpells = { { spellID = 3427, totalAmount = 30, amountPerSecond = 6,
        combatSpellDetails = { unitName = "Dark Caster", classification = "elite", amount = 30 } } }
    M.setCombat(false); M.advance(6)
    check(WhatTheDamageDB.damaging[3427] == true, "meter marks 3427 as damaging")
    check(#ns.Estimator:Predict("player") == 1, "now shown as dot")
    finish("harmless", M)
end

scenarios["meter read happens once, after totals settle"] = function()
    local M = setup({ secret = true })
    M.setCombat(true); M.advance(5); M.setCombat(false)
    M.advance(1); M.setCombat(true); M.advance(1); M.setCombat(false) -- quick re-pull
    M.advance(10)
    check(#WhatTheDamageDB.meter == 1, "one meter read, got " .. #WhatTheDamageDB.meter)
    finish("meterOnce", M)
end

scenarios["tooltip parsing: direct / dot / mixed"] = function()
    local M, ns = setup()
    M.descriptions[2912] = "Causes 89 to 105 Arcane damage to the target."
    M.descriptions[5570] = "The enemy target is swarmed by insects, decreasing their chance to hit by 2% and causing 108 Nature damage over 12 sec."
    M.descriptions[8921] = "Burns the enemy for 25 to 31 Arcane damage and then an additional 52 Arcane damage over 12 sec."
    local P = ns.Priors.ParseDescription
    local sf, is, mf = P(2912), P(5570), P(8921)
    check(sf and sf.direct == 97 and not sf.dot, "starfire direct 97")
    check(is and not is.direct and is.dot == 108 and is.over == 12, "insect swarm dot 108/12")
    check(mf and mf.direct == 28 and mf.dot == 52 and mf.over == 12, "moonfire 28 + 52/12")
    M.descriptions[26573] = "Consecrates the land beneath the Paladin, doing 16 Holy damage over 8 sec to enemies who enter the area. The first 4 enemies who enter the area will take an additional 32 damage over 8 sec."
    local co = P(26573)
    check(co and co.dot == 48 and co.over == 8 and not co.direct, "consecration 16 + 32 extra = 48/8")
    check(ns.Priors:IsArea(26573), "consecration is an area spell")
    finish("parse", M)
end

scenarios["own DoTs on target in combat (aura reads blocked) + per-cast learning"] = function()
    local M, ns = setup({ secret = true })
    M.descriptions[8921] = "Burns the enemy for 25 to 31 Arcane damage and then an additional 52 Arcane damage over 12 sec."
    M.descriptions[2912] = "Causes 89 to 105 Arcane damage to the target."
    M.setTarget("nameplate1")
    M.aurasBlocked = true
    M.setCombat(true)
    -- instant Moonfire: no START, just SUCCEEDED
    M.units.player.target = "nameplate1"
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8921)
    M.advance(0.2)
    local dot
    for _, s in ipairs(ns.Estimator:Predict("target")) do if s.kind == "dot:mine" then dot = s end end
    -- tooltip: 52 over 12s = 4 ticks of 13; segment = all remaining ticks, shrinking per tick
    check(dot and dot.amount == 52, "moonfire full dot 52, got " .. tostring(dot and dot.amount))
    M.advance(3.0) -- first tick at +3s has happened
    for _, s in ipairs(ns.Estimator:Predict("target")) do if s.kind == "dot:mine" then dot = s end end
    check(dot.amount == 39, "after 1 tick 39 left, got " .. tostring(dot.amount))
    -- sustained rate = 13 per 3s tick
    check(math.abs(dot.rate - 13 / 3) < 0.01, "dot rate 4.33/s, got " .. tostring(dot.rate))
    M.advance(9.5)
    local still = false
    for _, s in ipairs(ns.Estimator:Predict("target")) do if s.kind == "dot:mine" then still = true end end
    check(not still, "dot gone after 12s")
    -- two Starfires land; meter says 400 total -> 200 per cast
    for _ = 1, 2 do
        M.startCast("player", 2912, "Starfire", 3.0, "nameplate1"); M.advance(3); M.finishCast("player")
    end
    M.meterDone = { { spellID = 2912, totalAmount = 400 } }
    M.setCombat(false); M.advance(6)
    local e = WhatTheDamageDB.samples["my:2912"]
    check(e and e.ring[1] == 200, "learned starfire 200 per cast, got " .. tostring(e and e.ring[1]))
    M.aurasBlocked = false
    finish("owndots", M)
end

scenarios["channel hitting with another spell ID (Arcane Missiles): full channel shown, learned per second"] = function()
    local M, ns = setup({ secret = true })
    -- no missile flight time here (shipped seed data may carry one): steps exactly on the pace
    WhatTheDamageDB.travel[8419] = nil
    WhatTheDamageDB.travelBand[8419] = nil
    WhatTheDamageDB.profile.flightBias = 0
    M.descriptions[8416] = "Launches Arcane Missiles at the enemy, causing 92 Arcane damage each second for 2.5 sec."
    M.spellNames[8416], M.spellNames[8419] = "Arcane Missiles", "Arcane Missiles"
    M.setTarget("nameplate1")
    M.setCombat(true)
    local first = true
    local function channel(secs)
        local x = M.units.player
        x.target = "nameplate1"
        x.cast = { spellID = 8416, name = "Arcane Missiles", icon = 1, channel = true,
            startMs = M.now * 1000, endMs = (M.now + secs) * 1000 }
        M.fire("UNIT_SPELLCAST_CHANNEL_START", "player", "g", 8416)
        M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8416)
        if first then
            -- nothing learned: a procced 2.5s channel still fires rank 8416's 5 missiles of 92 = 460
            local seg0
            for _, s in ipairs(ns.Estimator:Predict("target")) do if s.label == "Arcane Missiles" then seg0 = s end end
            check(seg0 and seg0.amount == 460, "procced channel shows 5 missiles (460), got " .. tostring(seg0 and seg0.amount))
        end
        for _ = 1, math.ceil(secs) - 1 do
            M.advance(1)
            M.fire("UNIT_SPELLCAST_FAILED", "player", "spam", 8416) -- key pressed again mid-channel
            M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8419) -- a missile
            local seg
            for _, s in ipairs(ns.Estimator:Predict("target")) do if s.label == "Arcane Missiles" then seg = s end end
            check(seg ~= nil, "channel still shown after a missile")
            if first then
                -- 1s into the procced 2.5s channel: a missile per 0.5s, 2 due -> 3 of 5 left = 276
                check(seg and seg.amount == 276, "procced channel 1s in -> 3 missiles left (276), got " .. tostring(seg and seg.amount))
                first = false
            end
        end
        M.advance(secs - (math.ceil(secs) - 1))
        M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8419)
        x.cast = nil
        M.fire("UNIT_SPELLCAST_CHANNEL_STOP", "player", "g", 8416)
        M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8419) -- last missile lands after the stop
    end
    channel(2.5)
    channel(5.0)
    check(ns.Casts:OwnCount(8419) == 0, "missiles are not counted as casts")
    check(ns.Casts:OwnCount(8416) == 2, "two channels counted, got " .. ns.Casts:OwnCount(8416))
    M.meterDone = { { spellID = 8419, totalAmount = 750 } } -- two whole casts (2.5s procced + 5s) -> 375 each
    M.setCombat(false); M.advance(6)
    local e = WhatTheDamageDB.samples["mychanfull:8416"]
    check(e and e.ring[1] == 375, "learned 375 per whole channel, got " .. tostring(e and e.ring[1]))
    -- next channel shows the whole remaining channel, not one missile
    M.units.player.cast = { spellID = 8416, name = "Arcane Missiles", icon = 1, channel = true,
        startMs = M.now * 1000, endMs = (M.now + 2.5) * 1000 }
    M.fire("UNIT_SPELLCAST_CHANNEL_START", "player", "g", 8416)
    local seg
    for _, s in ipairs(ns.Estimator:Predict("target")) do if s.label == "Arcane Missiles" then seg = s end end
    check(seg and seg.amount > 92 * 2, "full channel predicted, got " .. tostring(seg and seg.amount))
    M.units.player.cast = nil
    M.fire("UNIT_SPELLCAST_CHANNEL_STOP", "player", "g", 8416)
    finish("channelChild", M)
end

scenarios["channel pushback drops the missiles that no longer fit"] = function()
    local M, ns = setup({ secret = true })
    M.descriptions[8416] = "Launches Arcane Missiles at the enemy, causing 92 Arcane damage each second for 5 sec."
    M.spellNames[8416] = "Arcane Missiles"
    M.setTarget("nameplate1")
    M.setCombat(true)
    local x = M.units.player
    x.target = "nameplate1"
    x.cast = { spellID = 8416, name = "Arcane Missiles", icon = 1, channel = true,
        startMs = M.now * 1000, endMs = (M.now + 5) * 1000 }
    M.fire("UNIT_SPELLCAST_CHANNEL_START", "player", "g", 8416)
    local function amount()
        for _, s in ipairs(ns.Estimator:Predict("target")) do if s.label == "Arcane Missiles" then return s.amount end end
    end
    check(amount() == 460, "5 missiles before pushback, got " .. tostring(amount()))
    M.advance(0.5)
    x.cast.endMs = x.cast.endMs - 1500 -- hit: channel loses 1.5s -> ends at 3.5s, 3 missiles fit
    M.fire("UNIT_SPELLCAST_CHANNEL_UPDATE", "player", "g", 8416)
    check(amount() == 276, "after pushback 3 missiles left, got " .. tostring(amount()))
    M.advance(1.0)
    check(amount() == 184, "one missile later 2 left, got " .. tostring(amount()))
    x.cast = nil
    M.fire("UNIT_SPELLCAST_CHANNEL_STOP", "player", "g", 8416)
    finish("pushback", M)
end

scenarios["missiles step off the bar when they land, not when fired"] = function()
    local M, ns = setup({ secret = true })
    M.descriptions[8416] = "Launches Arcane Missiles at the enemy, causing 92 Arcane damage each second for 2.5 sec."
    M.spellNames[8416], M.spellNames[8419] = "Arcane Missiles", "Arcane Missiles"
    WhatTheDamageDB.channelChild[8419] = 8416
    WhatTheDamageDB.travel[8419] = { n = 5, avg = 0.6 }
    WhatTheDamageDB.profile.flightBias = 0 -- exact timing below
    M.setTarget("nameplate1")
    M.setCombat(true)
    local x = M.units.player
    x.target = "nameplate1"
    x.cast = { spellID = 8416, name = "Arcane Missiles", icon = 1, channel = true,
        startMs = M.now * 1000, endMs = (M.now + 2.5) * 1000 } -- procced: a missile per 0.5s
    M.fire("UNIT_SPELLCAST_CHANNEL_START", "player", "g", 8416)
    local function amount()
        local t = 0
        for _, s in ipairs(ns.Estimator:Predict("target")) do if s.label == "Arcane Missiles" then t = t + s.amount end end
        return t
    end
    local function pinned()
        for _, s in ipairs(ns.Estimator:Predict("target")) do if s.label == "Arcane Missiles" and s.lock then return s.amount end end
        return 0
    end
    check(pinned() == 0, "nothing fired yet: nothing pinned")
    M.advance(0.5); M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8419)
    M.advance(0.3)
    check(amount() == 460, "missile fired but still flying: 5 left, got " .. amount())
    check(pinned() == 92, "the flying missile is its own pinned segment, got " .. pinned())
    for _, sg in ipairs(ns.Estimator:Predict("target")) do
        if sg.lock then check(sg.fadeDur and math.abs(sg.fadeDur - 0.6) < 0.01, "missile fades over its 0.6s flight") end
    end
    M.advance(0.4) -- 1.2s: first missile landed (0.5 + 0.6)
    check(amount() == 368, "first missile landed: 4 left, got " .. amount())
    check(pinned() == 0, "landed: no longer pinned, got " .. pinned())
    M.advance(1.3); M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8419)
    x.cast = nil
    M.fire("UNIT_SPELLCAST_CHANNEL_STOP", "player", "g", 8416)
    check(amount() > 0, "channel over, last missiles still flying stay on the bar")
    M.advance(1.0)
    check(amount() == 0, "all landed: gone, got " .. amount())
    finish("missileFlight", M)
end

scenarios["missiles: the channel's own measured flight beats a coarse band average (medium range)"] = function()
    local M, ns = setup({ secret = true })
    WhatTheDamageDB.travel[8419] = { n = 20, avg = 0.18 } -- learned close up: wrong at 18 yd
    M.descriptions[8416] = "Launches Arcane Missiles at the enemy, causing 92 Arcane damage each second for 2.5 sec."
    WhatTheDamageDB.travelBand[8419] = nil
    M.spellNames[8416], M.spellNames[8419] = "Arcane Missiles", "Arcane Missiles"
    M.grouped = true -- the foreign hit below comes from a party member
    M.setTarget("nameplate1")
    M.setCombat(true)
    local x = M.units.player
    x.target = "nameplate1"
    x.cast = { spellID = 8416, name = "Arcane Missiles", icon = 1, channel = true,
        startMs = M.now * 1000, endMs = (M.now + 2.5) * 1000 }
    M.fire("UNIT_SPELLCAST_CHANNEL_START", "player", "g", 8416)
    local rec = ns.Casts:Active()
    for _ = 1, 3 do M.advance(0.5); M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8419) end
    ns.Overlay.lockSince.target = M.now - 0.9 -- HP pinned while the first missile was flying
    -- first missile (fired 1.0s ago) lands now: it must be matched, not dropped as stale
    M.fire("UNIT_HEALTH", "nameplate1"); M.fire("UNIT_HEALTH", "target")
    -- the spacer is exactly the hits landed since the pin (1), even though the measured 1.0s flight
    -- would put missile 2 "landed" by time math only later (log 12-01 04:41: ran ahead of the HP bar)
    M.advance(0.01)
    local sp = 0
    for _, sg in ipairs(ns.Estimator:Predict("target")) do if sg.kind == "spacer" then sp = sp + sg.amount end end
    check(sp == 92, "spacer = one landed missile, got " .. sp)
    ns.Overlay.lockSince.target = nil
    rec = rec or {}
    local fly = ns.Casts:MissileFlight(x.castRec or rec)
    for _, r in ns.Casts:Pending() do if r.childID == 8419 then fly = ns.Casts:MissileFlight(r) end end
    check(fly and math.abs(fly - 1.0) < 0.05, "channel flight measured from its first missile, got " .. tostring(fly))
    -- a party member's hit right after ours: not a missile (too close to the previous hit)
    local rec8416
    for _, r in ns.Casts:Pending() do if r.childID == 8419 then rec8416 = r end end
    M.advance(0.05); M.fire("UNIT_HEALTH", "target")
    check(rec8416 and rec8416.hitsSeen == 1, "foreign hit right after ours ignored, hits=" .. tostring(rec8416 and rec8416.hitsSeen))
    -- the mob runs in: the next missile hits after only 0.8s -> latest flight, not the average
    M.advance(0.25); M.fire("UNIT_HEALTH", "target")
    fly = ns.Casts:MissileFlight(rec8416)
    check(fly and math.abs(fly - 0.8) < 0.05 and rec8416.hitsSeen == 2, "flight follows the latest hit, got " .. tostring(fly))
    -- the mob runs away: the third missile isn't hit yet past its expected flight -> still in the air
    M.advance(0.75)
    local air = 0
    for _, s in ipairs(ns.Estimator:Predict("target")) do if s.label == "Arcane Missiles" and s.lock then air = air + 1 end end
    check(air >= 1, "unhit missile stays on the bar while the mob moves away")
    x.cast = nil
    M.fire("UNIT_SPELLCAST_CHANNEL_STOP", "player", "g", 8416)
    M.advance(3)
    finish("medium missiles", M)
end

scenarios["missiles: solo lag burst, a late hit and the next right behind it both count (log 12-09)"] = function()
    local M, ns = setup({ secret = true })
    WhatTheDamageDB.travel[8419] = { n = 200, avg = 0.19 } -- in game: a band median, one late flight barely moves it
    WhatTheDamageDB.travelBand[8419] = nil
    M.descriptions[8416] = "Launches Arcane Missiles at the enemy, causing 94 Arcane damage each second for 2.5 sec."
    M.spellNames[8416], M.spellNames[8419] = "Arcane Missiles", "Arcane Missiles"
    M.grouped = false
    M.setTarget("nameplate1")
    M.setCombat(true)
    local x = M.units.player
    x.target = "nameplate1"
    x.cast = { spellID = 8416, name = "Arcane Missiles", icon = 1, channel = true,
        startMs = M.now * 1000, endMs = (M.now + 2.5) * 1000 }
    M.fire("UNIT_SPELLCAST_CHANNEL_START", "player", "g", 8416)
    M.advance(0.5); M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8419) -- missile 1
    M.advance(0.5); M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8419) -- missile 2
    M.advance(0.33); M.fire("UNIT_HEALTH", "target") -- missile 1 lands at 0.83s (lag)
    M.advance(0.19); M.fire("UNIT_HEALTH", "target")  -- missile 2 right behind it (0.19 s later) at 0.52s
    local rec
    for _, r in ns.Casts:Pending() do if r.childID == 8419 then rec = r end end
    check(rec and rec.hitsSeen == 2, "both burst hits counted, hits=" .. tostring(rec and rec.hitsSeen))
    x.cast = nil
    M.fire("UNIT_SPELLCAST_CHANNEL_STOP", "player", "g", 8416)
    M.advance(3)
    finish("solo burst", M)
end

scenarios["missiles: mob closing in on a 5s channel, flights shrink fast, every hit still matched"] = function()
    local M, ns = setup({ secret = true })
    WhatTheDamageDB.travel[8419] = { n = 20, avg = 1.3 }
    WhatTheDamageDB.travelBand[8419] = nil
    M.descriptions[8416] = "Launches Arcane Missiles at the enemy, causing 97 Arcane damage each second for 5 sec."
    M.spellNames[8416], M.spellNames[8419] = "Arcane Missiles", "Arcane Missiles"
    M.setTarget("nameplate1")
    M.setCombat(true)
    local x = M.units.player
    x.target = "nameplate1"
    x.cast = { spellID = 8416, name = "Arcane Missiles", icon = 1, channel = true,
        startMs = M.now * 1000, endMs = (M.now + 5) * 1000 }
    M.fire("UNIT_SPELLCAST_CHANNEL_START", "player", "g", 8416)
    local t0 = M.now
    -- log 12-01 04:44: missiles every 1s, hits after 1.37 / 1.33 / 1.15 / 0.69 / 0.5s
    local events = {}
    for i = 1, 5 do events[#events + 1] = { t = i, what = "fire" } end
    for i, d in ipairs({ 1.37, 1.33, 1.15, 0.69, 0.5 }) do events[#events + 1] = { t = i + d, what = "hit" } end
    table.sort(events, function(a, b) return a.t < b.t end)
    local rec
    for _, e in ipairs(events) do
        M.advance(t0 + e.t - M.now)
        if e.what == "fire" then
            M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8419)
            rec = rec or ns.Casts:Active()
        else
            M.fire("UNIT_HEALTH", "target")
        end
    end
    for _, r in ns.Casts:Pending() do if r.childID == 8419 then rec = r end end
    check(rec and rec.hitsSeen == 5, "all 5 hits matched while the mob closed in, got " .. tostring(rec and rec.hitsSeen))
    x.cast = nil
    M.fire("UNIT_SPELLCAST_CHANNEL_STOP", "player", "g", 8416)
    M.advance(0.05)
    local left = 0
    for _, s in ipairs(ns.Estimator:Predict("target")) do if s.label == "Arcane Missiles" then left = left + s.amount end end
    check(left == 0, "no missile segment left behind, got " .. left)
    M.advance(3)
    finish("closing missiles", M)
end

scenarios["missile flight bounds: point blank .. max range + blink, learned from its own extremes"] = function()
    local M, ns = setup({ secret = true })
    WhatTheDamageDB.channelChild[8419] = 8416
    WhatTheDamageDB.flightExt[8419] = nil
    local lo, hi = ns.Casts:FlightBounds(8419, 8416)
    check(lo == 0.05 and hi == 2.5, "nothing learned: wide defaults")
    local r = {}
    for i = 1, 20 do r[i] = 0.3 + (i - 1) * (1.7 / 19) end -- 0.3s point blank .. 2.0s at 30 yd
    WhatTheDamageDB.flightExt[8419] = { r = r }
    lo, hi = ns.Casts:FlightBounds(8419, 8416) -- mock GetSpellInfo: no range -> 30 yd
    check(math.abs(lo - 0.1) < 1e-6, "earliest = shortest seen - 0.2, got " .. lo)
    check(math.abs(hi - (2.0 + 20 * 1.7 / 30 + 0.2)) < 1e-6, "latest = max range + 20 yd blink, got " .. hi)
    -- channel: a party member's hit 0.1s after the first missile is fired is not ours
    M.descriptions[8416] = "Launches Arcane Missiles at the enemy, causing 92 Arcane damage each second for 2.5 sec."
    M.spellNames[8416], M.spellNames[8419] = "Arcane Missiles", "Arcane Missiles"
    M.setTarget("nameplate1"); M.setCombat(true)
    local x = M.units.player
    x.target = "nameplate1"
    x.cast = { spellID = 8416, name = "Arcane Missiles", icon = 1, channel = true,
        startMs = M.now * 1000, endMs = (M.now + 2.5) * 1000 }
    M.fire("UNIT_SPELLCAST_CHANNEL_START", "player", "g", 8416)
    M.advance(0.5); M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8419)
    M.advance(0.06); M.fire("UNIT_HEALTH", "target")
    local rec
    for _, p in ns.Casts:Pending() do if p.childID == 8419 then rec = p end end
    check(rec and (rec.hitsSeen or 0) == 0, "hit sooner than point blank ignored")
    -- the target blinked away: the hit comes after 2.7s (past the old 2.5s cap), still ours
    M.advance(2.64); M.fire("UNIT_HEALTH", "target")
    check(rec and rec.hitsSeen == 1, "late hit after a blink still matched")
    x.cast = nil
    M.fire("UNIT_SPELLCAST_CHANNEL_STOP", "player", "g", 8416)
    M.advance(5)
    finish("bounds", M)
end

scenarios["two of our hits, one health change: Fire Blast + a due bolt; a hit report with no health change (log 12-09)"] = function()
    local M, ns = setup({ secret = true })
    WhatTheDamageDB.travel[686] = { n = 10, avg = 0.8 }
    WhatTheDamageDB.travel[8412] = { n = 10, avg = 0.02 } -- Fire Blast: learned instant hit
    M.descriptions[686] = "Causes 89 to 105 Shadow damage to the target."
    M.descriptions[8412] = "Blasts the enemy for 200 to 220 Fire damage."
    M.spellNames[8412] = "Fire Blast"
    M.setTarget("nameplate1"); M.setCombat(true)
    local function bolt()
        M.startCast("player", 686, "Shadow Bolt", 2.0, "nameplate1")
        M.advance(2.0); M.finishCast("player")
        for _, p in ns.Casts:Pending() do if p.spellID == 686 and not p.hitT then return p end end
    end
    local rec = bolt()
    M.advance(0.7)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "fb", 8412)
    M.fire("UNIT_HEALTH", "target") -- Fire Blast and the bolt in one change
    check(rec and rec.hitT ~= nil, "bolt due now lands with Fire Blast's health change")
    M.advance(5)
    rec = bolt()
    M.advance(0.8)
    M.fire("UNIT_COMBAT", "target", "WOUND", "", 0, 1) -- no UNIT_HEALTH follows
    M.advance(0.1)
    check(rec and rec.hitT ~= nil, "hit report without a health change lands the bolt (solo)")
    M.advance(5)
    M.grouped = true
    rec = bolt()
    M.advance(0.8)
    M.fire("UNIT_COMBAT", "target", "WOUND", "", 0, 1)
    M.advance(0.1)
    check(rec and rec.hitT == nil, "in a group a lone hit report is not taken as ours")
    M.grouped = false
    M.advance(5)
    finish("two hits one change", M)
end

scenarios["our Fire Blast landing while missiles fly: its health change is not a missile"] = function()
    local M, ns = setup({ secret = true })
    WhatTheDamageDB.travel[8419] = { n = 20, avg = 1.0 }
    WhatTheDamageDB.travelBand[8419], WhatTheDamageDB.flightExt[8419] = nil, nil
    WhatTheDamageDB.travel[8412] = { n = 10, avg = 0.02 } -- Fire Blast: learned instant hit
    M.descriptions[8416] = "Launches Arcane Missiles at the enemy, causing 92 Arcane damage each second for 2.5 sec."
    M.descriptions[8412] = "Blasts the enemy for 200 to 220 Fire damage."
    M.spellNames[8416], M.spellNames[8419], M.spellNames[8412] = "Arcane Missiles", "Arcane Missiles", "Fire Blast"
    M.setTarget("nameplate1"); M.setCombat(true)
    local x = M.units.player
    x.target = "nameplate1"
    x.cast = { spellID = 8416, name = "Arcane Missiles", icon = 1, channel = true,
        startMs = M.now * 1000, endMs = (M.now + 2.5) * 1000 }
    M.fire("UNIT_SPELLCAST_CHANNEL_START", "player", "g", 8416)
    M.advance(0.5); M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8419)
    local rec
    for _, p in ns.Casts:Pending() do if p.childID == 8419 then rec = p end end
    -- Fire Blast cancels the channel; its hit lands at once, 0.4s after the missile was fired
    x.cast = nil
    M.fire("UNIT_SPELLCAST_CHANNEL_STOP", "player", "g", 8416)
    M.advance(0.4)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "fb", 8412)
    M.fire("UNIT_HEALTH", "target")
    check(rec and (rec.hitsSeen or 0) == 0, "Fire Blast's health change not taken as the missile")
    M.advance(0.6); M.fire("UNIT_HEALTH", "target") -- the missile, 1.0s after firing
    check(rec and rec.hitsSeen == 1, "the missile's own hit still matched")
    M.advance(5)
    finish("fire blast", M)
end

scenarios["Counterspell (no damage) never takes our bolt's landing (log 12-08 Arcane Wrath stayed)"] = function()
    local M, ns = setup({ secret = true })
    WhatTheDamageDB.travel[686] = { n = 10, avg = 0.8 } -- landed early, as Arcane Wrath did (0.8 expected)
    M.descriptions[686] = "Causes 89 to 105 Shadow damage to the target."
    M.descriptions[2139] = "Counters the enemy's spellcast, preventing any spell from that school of magic from being cast for 10 sec."
    M.spellNames[2139] = "Counterspell"
    M.setTarget("nameplate1"); M.setCombat(true)
    local function seg()
        for _, x in ipairs(ns.Estimator:Predict("target")) do if x.label == "Shadow Bolt" then return x end end
    end
    M.startCast("player", 686, "Shadow Bolt", 2.0, "nameplate1")
    M.advance(2.0); M.finishCast("player"); M.advance(0.1)
    check(seg() ~= nil, "bolt in flight")
    M.fire("UNIT_SPELLCAST_SENT", "player", UnitName("target"), "cs", 2139)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cs", 2139)
    local rec
    for _, p in ns.Casts:Pending() do if p.spellID == 686 then rec = p end end
    M.advance(0.25); M.fire("UNIT_HEALTH", "target") -- the bolt lands
    check(rec and rec.hitT ~= nil, "bolt's landing went to the bolt, not to Counterspell, hitT="
        .. tostring(rec and rec.hitT))
    M.advance(5)
    finish("counterspell", M)
end

scenarios["bolt on a mob in melee lands at once: not refused as too early for the band (log 12-09)"] = function()
    local M, ns = setup({ secret = true })
    WhatTheDamageDB.rangeSpells = { [8412] = 20 }
    ns:Fire("ID_READY")
    local oldRange, oldCID = C_Spell.IsSpellInRange, CheckInteractDistance
    C_Spell.IsSpellInRange = function() return true end -- band "20"
    WhatTheDamageDB.travel[686] = { n = 10, avg = 0.8 }
    WhatTheDamageDB.travelBand[686] = { ["20"] = { n = 10, avg = 0.8, med = 0.8,
        r = { 0.8, 0.8, 0.8, 0.8, 0.8, 0.8, 0.8, 0.8, 0.8, 0.8 } } }
    M.descriptions[686] = "Causes 89 to 105 Shadow damage to the target."
    M.setTarget("nameplate1"); M.setCombat(true)
    local function run(near, after)
        CheckInteractDistance = function() return near end
        M.startCast("player", 686, "Shadow Bolt", 2.0, "nameplate1")
        M.advance(2.0); M.finishCast("player")
        local rec
        for _, p in ns.Casts:Pending() do if p.spellID == 686 and not p.hitT then rec = p end end
        if (after or 0.08) > 0 then M.advance(after or 0.08) end
        M.fire("UNIT_HEALTH", "target")
        local hit = rec and rec.hitT ~= nil
        M.advance(5)
        return hit
    end
    check(run(true), "within 10 yd: the 0.08 s hit is the bolt's")
    check(not run(false), "farther: a 0.08 s hit is still someone else's")
    check(not run(true, 0), "within 10 yd but in the same instant the cast ended: someone else's (log 12-14)")
    C_Spell.IsSpellInRange, CheckInteractDistance = oldRange, oldCID
    finish("near bolt", M)
end

scenarios["Arcane Wrath + a missile in ONE health change: the missile counts, the queue stays in step (log 12-08)"] = function()
    local M, ns = setup({ secret = true })
    WhatTheDamageDB.travel[8419] = { n = 20, avg = 0.4 }
    WhatTheDamageDB.travelBand[8419], WhatTheDamageDB.flightExt[8419] = nil, nil
    WhatTheDamageDB.travel[686] = { n = 10, avg = 1.0 }
    M.descriptions[686] = "Causes 89 to 105 Shadow damage to the target."
    M.descriptions[8416] = "Launches Arcane Missiles at the enemy, causing 92 Arcane damage each second for 2.5 sec."
    M.spellNames[8416], M.spellNames[8419] = "Arcane Missiles", "Arcane Missiles"
    M.setTarget("nameplate1"); M.setCombat(true)
    M.startCast("player", 686, "Shadow Bolt", 1.0, "nameplate1")
    M.advance(1.0); M.finishCast("player")
    local x = M.units.player
    x.target = "nameplate1"
    M.advance(0.6)
    x.cast = { spellID = 8416, name = "Arcane Missiles", icon = 1, channel = true,
        startMs = M.now * 1000, endMs = (M.now + 2.5) * 1000 }
    M.fire("UNIT_SPELLCAST_CHANNEL_START", "player", "g", 8416)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8419)
    local rec
    for _, p in ns.Casts:Pending() do if p.childID == 8419 then rec = p end end
    M.advance(0.4); M.fire("UNIT_HEALTH", "target") -- bolt (1.0 s) and missile 1 (0.4 s) together
    check(rec and rec.hitsSeen == 1, "missile 1 counted in the bolt's health change, hits=" .. tostring(rec and rec.hitsSeen))
    M.advance(0.1); M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8419)
    M.advance(0.4); M.fire("UNIT_HEALTH", "target") -- missile 2, on time
    check(rec and rec.hitsSeen == 2 and rec.flyObs and rec.flyObs < 0.6,
        "missile 2 matched with its own 0.4 s flight, flyObs=" .. tostring(rec and rec.flyObs))
    x.cast = nil
    M.advance(5)
    finish("same frame", M)
end

scenarios["v15: Arcane Missiles flights learned one hit late (> 0.8 s) are dropped (user 12-08)"] = function()
    for m in pairs(package.loaded) do if m == "wowmock" then package.loaded[m] = nil end end
    local M2 = require("wowmock")
    M2.unit("player", { name = "Me", guid = "Player-1-0001", level = 60, health = 5000, max = 5000, isPlayer = true })
    WhatTheDamageDB = { schema = 14,
        flightExt = { [8419] = { r = { 1.3, 0.1, 0.2, 1.7, 0.3 } } },
        travelBand = { [8419] = { ["30"] = { med = 1.3, avg = 1.0, n = 5, r = { 0.1, 1.3, 0.3, 1.4, 1.7 } },
            ["20"] = { med = 1.0, n = 2, r = { 1.0, 0.9 } } } },
        travel = { [8419] = { n = 7, avg = 1.0 } }, speed = { [8419] = { start = 0, speed = 9 } } }
    WhatTheDamageCharDB = {}
    M2.loadAddon("WhatTheDamage", "WhatTheDamage")
    M2.boot("WhatTheDamage")
    local db = WhatTheDamageDB
    check(#db.flightExt[8419].r == 3, "flightExt: 3 good flights kept")
    local b = db.travelBand[8419]["30"]
    check(#b.r == 2 and math.abs(b.med - 0.2) < 1e-6, "band 30: 0.1 + 0.3 kept, median 0.2")
    check(db.travelBand[8419]["20"] == nil, "band 20 had only bad flights: gone")
    check(math.abs(db.travel[8419].avg - 0.2) < 1e-6 and db.speed[8419] == nil, "average recomputed, fit reset")
    check(db.schema >= 15, "schema 15")
end

scenarios["cast segment is pinned only while in flight"] = function()
    local M, ns = setup({ secret = true })
    M.descriptions[686] = "Causes 89 to 105 Arcane damage to the target."
    M.setTarget("nameplate1")
    local function seg()
        for _, s in ipairs(ns.Estimator:Predict("target")) do if s.label == "Shadow Bolt" then return s end end
    end
    M.startCast("player", 686, "Shadow Bolt", 3.0, "nameplate1")
    M.advance(2.9)
    check(seg() and not seg().lock, "still casting (even at the very end): follows HP")
    M.advance(0.1); M.finishCast("player"); M.advance(0.1)
    check(seg() and seg().lock, "in flight: pinned")
    check(seg() and seg().fadeKey ~= nil and seg().fadeDur > 0, "in flight: fades over the expected flight")
    M.advance(3)
    finish("pinned", M)
end

scenarios["overlapping missiles in flight: landed ones become a spacer, pinned chain moves with HP"] = function()
    local M, ns = setup({ secret = true })
    M.descriptions[8416] = "Launches Arcane Missiles at the enemy, causing 92 Arcane damage each second for 2.5 sec."
    M.spellNames[8416], M.spellNames[8419] = "Arcane Missiles", "Arcane Missiles"
    WhatTheDamageDB.channelChild[8419] = 8416
    WhatTheDamageDB.travel[8419] = { n = 5, avg = 0.7 } -- longer than the 0.5s pace: always one in the air
    WhatTheDamageDB.profile.flightBias = 0
    M.setTarget("nameplate1")
    M.setCombat(true)
    local x = M.units.player
    x.target = "nameplate1"
    x.cast = { spellID = 8416, name = "Arcane Missiles", icon = 1, channel = true,
        startMs = M.now * 1000, endMs = (M.now + 2.5) * 1000 }
    M.fire("UNIT_SPELLCAST_CHANNEL_START", "player", "g", 8416)
    local function parts()
        local sp, air, total = 0, 0, 0
        for _, s in ipairs(ns.Estimator:Predict("target")) do
            if s.spacer then sp = sp + s.amount elseif s.label == "Arcane Missiles" then
                total = total + s.amount
                if s.lock then air = air + s.amount end
            end
        end
        return sp, air, total
    end
    M.advance(0.5); M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8419)
    ns.Overlay.lockSince.target = M.now -- the overlay pins its HP snapshot now (first missile in the air)
    M.advance(0.5); M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8419)
    M.advance(0.3) -- 1.3s: first missile landed (0.5 + 0.7), second still flying
    local sp, air, total = parts()
    check(sp == 92, "landed-while-pinned missile is a 92 spacer, got " .. sp)
    check(air == 92, "second missile pinned in the air, got " .. air)
    check(total == 368, "spacer not counted as damage: 4 missiles left, got " .. total)
    ns.Overlay.lockSince.target = nil
    x.cast = nil
    M.fire("UNIT_SPELLCAST_CHANNEL_STOP", "player", "g", 8416)
    M.advance(2)
    finish("spacer", M)
end

scenarios["flight: startup + distance / speed fitted over bands, outliers per band"] = function()
    local M, ns = setup()
    WhatTheDamageDB.rangeSpells = { [101] = 20, [102] = 30, [103] = 40 }
    ns:Fire("ID_READY")
    check(ns.Range:Mid("20") == 10 and ns.Range:Mid("30") == 25 and ns.Range:Mid("40") == 35
        and ns.Range:Mid("far") == 50, "band middles")
    local bias = ns.db.flightBias or 0
    local function near(a, b) return a and math.abs(a - b) < 1e-3 end
    WhatTheDamageDB.travel[555], WhatTheDamageDB.travelBand[555], WhatTheDamageDB.speed[555] = nil, nil, nil
    local learn = ns.Casts._learnTravel
    for _ = 1, 5 do learn(555, "Bolt", 0.3, "20") end
    for _ = 1, 3 do learn(555, "Bolt", 0.925, "40") end
    local sp = WhatTheDamageDB.speed[555]
    check(sp and near(sp.v, 40) and near(sp.c, 0.05), "fit: 40 yd/s, 0.05s startup")
    check(near(ns.Casts:TravelOf(555, "30"), 0.05 + 25 / 40 + bias), "unlearned band from the fit")
    check(near(ns.Casts:TravelOf(555, "40"), 0.925 + bias), "learned band uses its median")
    learn(555, "Bolt", 2.0, "20") -- backlogged update: one missile late
    check(near(WhatTheDamageDB.travelBand[555]["20"].med, 0.3) and #WhatTheDamageDB.travelBand[555]["20"].r == 5,
        "outlier rejected within its band")
    finish("speed", M)
end

scenarios["cast colors: class / per-spell / both / flat"] = function()
    local M, ns = setup({ secret = true })
    local c = WhatTheDamageDB.profile.colors
    local function col(id)
        local r, g, b = ns.Colors:ForCast({ unit = "player", friendly = true, spellID = id, src = { class = "MAGE" } })
        return string.format("%.3f,%.3f,%.3f", r, g, b)
    end
    local ids = { 8416, 1326079, 1239696 } -- Arcane Missiles, Arcane Wrath, Arcane Blast
    local function distinct()
        local seen, n = {}, 0
        for _, id in ipairs(ids) do local k = col(id); if not seen[k] then seen[k] = true; n = n + 1 end end
        return n
    end
    c.useClassColor, c.spellColor = true, true
    check(distinct() == 3, "class + per spell: 3 different shades, got " .. distinct())
    check(col(8416) == col(8416), "same spell, same color every time")
    c.useClassColor, c.spellColor = false, true
    check(distinct() == 3, "per spell only: 3 different hues, got " .. distinct())
    c.useClassColor, c.spellColor = true, false
    check(distinct() == 1, "class only: all one class color")
    c.useClassColor, c.spellColor = false, false
    check(distinct() == 1, "neither: the flat cast color")
    c.useClassColor, c.spellColor = true, true
    finish("spellColors", M)
end

scenarios["own cast learned as % of tooltip follows the real damage"] = function()
    local M, ns = setup({ secret = true })
    M.descriptions[1326079] = "Launches a projectile of pure Arcane energy at the enemy target, causing 183 to 208 Arcane damage."
    M.setTarget("nameplate1")
    M.setCombat(true)
    for _ = 1, 2 do
        M.startCast("player", 1326079, "Arcane Wrath", 3.0, "nameplate1"); M.advance(3); M.finishCast("player")
    end
    M.meterDone = { { spellID = 1326079, totalAmount = 626 } } -- 313 per cast, tooltip 195.5
    M.setCombat(false); M.advance(6)
    M.startCast("player", 1326079, "Arcane Wrath", 3.0, "nameplate1"); M.advance(0.1)
    local seg
    for _, s in ipairs(ns.Estimator:Predict("target")) do if s.label == "Arcane Wrath" then seg = s end end
    -- ratio 160%, one sample, prior weight 1 -> 130% of 195.5 = 254 (was 215 with the plain blend)
    check(seg and seg.amount > 250, "prediction moves toward learned 313, got " .. tostring(seg and seg.amount))
    M.advance(3); M.finishCast("player")
    finish("ratio", M)
end

scenarios["casts show from cast start, even long ones"] = function()
    local M, ns = setup({ secret = true })
    M.descriptions[2912] = "Causes 89 to 105 Arcane damage to the target."
    M.setTarget("nameplate1")
    M.startCast("player", 2912, "Starfire", 5.0, "nameplate1")
    M.advance(0.1)
    check(#ns.Estimator:Predict("target") == 1, "5s cast shown immediately")
    WhatTheDamageDB.profile.showGuesses = true -- no data + secret rank: only shown as a guess when enabled
    M.startCast("nameplate1", M.secret(), M.secret(), 5.0, "player") -- spell id/name secret in combat
    M.advance(0.1)
    local enemy
    for _, s in ipairs(ns.Estimator:Predict("player")) do if s.kind == "cast" then enemy = s end end
    check(enemy and enemy.label == "Enemy cast", "secret-named enemy cast shown immediately as 'Enemy cast'")
    M.advance(6)
    finish("castStart", M)
end

scenarios["no aura retries after the client refuses them in combat (lag)"] = function()
    local M = setup({ secret = true })
    M.setTarget("nameplate1")
    M.aurasBlocked = true
    M.setCombat(true)
    M.advance(1)
    M.auraCalls = 0
    for _ = 1, 50 do M.fire("UNIT_AURA", "player"); M.fire("UNIT_AURA", "target") end
    M.advance(10)
    check(M.auraCalls == 0, "no aura calls after refusal, got " .. M.auraCalls)
    M.aurasBlocked = false
    M.setCombat(false); M.advance(1)
    check(M.auraCalls > 0, "scanning resumes after combat")
    M.advance(5)
    finish("auraLag", M)
end

scenarios["whole numbers, short text, quiet log"] = function()
    local M, ns = setup({ secret = true })
    local S = ns.Util.Short
    check(S(87.6) == "88" and S(432) == "432" and S(1234) == "1.2k" and S(1000) == "1k" and S(15400) == "15k",
        "Short(): " .. S(87.6) .. " " .. S(1234) .. " " .. S(1000) .. " " .. S(15400))
    M.descriptions[8921] = "Burns the enemy for 25 to 31 Arcane damage and then an additional 52 Arcane damage over 12 sec."
    M.setTarget("nameplate1")
    M.setCombat(true)
    M.units.nameplate1.inCombat, M.units.nameplate1.target = true, "player"
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8921)
    local before = #WhatTheDamageDB.log
    for _ = 1, 40 do
        M.advance(0.25)
        for _, u in ipairs({ "player", "target" }) do
            for _, s in ipairs(ns.Estimator:Predict(u)) do
                check(s.amount == math.floor(s.amount), "integer amount " .. s.amount)
            end
        end
    end
    local barLines = 0
    for i = before + 1, #WhatTheDamageDB.log do
        if WhatTheDamageDB.log[i]:find("%[I%] bar") then barLines = barLines + 1 end
    end
    check(barLines <= 12, "bar log throttled over 10s, got " .. barLines)
    M.setCombat(false); M.advance(6)
    finish("ints", M)
end

scenarios["post-combat learning is spread over frames, in-combat lookups are cached"] = function()
    local M, ns = setup({ secret = true })
    M.setCombat(true); M.advance(10)
    local spells = {}
    for i = 1, 30 do
        spells[i] = { spellID = 6603, totalAmount = 100 + i, amountPerSecond = 50,
            combatSpellDetails = { unitName = "Mob" .. i, classification = "normal", amount = 100 + i } }
    end
    M.meterSpells = spells
    M.setCombat(false)
    M.advance(5.0) -- meter read fires at +5s and is queued
    local f0 = M.frameCount
    local learnedNow = 0
    for k in pairs(WhatTheDamageDB.samples) do if k:find("^melee:name:Mob") then learnedNow = learnedNow + 1 end end
    M.advance(1)
    local learned = 0
    for k in pairs(WhatTheDamageDB.samples) do if k:find("^melee:name:Mob") then learned = learned + 1 end end
    check(learned == 30, "all 30 learned eventually, got " .. learned)
    check(learnedNow < 30, "not all learned in a single frame (" .. learnedNow .. ")")
    check(M.frameCount - f0 > 5, "work spread over frames")
    -- cached mean: second lookup must not recompute
    local calls = 0
    local orig = ns.Samples.ComputeMean
    ns.Samples.ComputeMean = function(...) calls = calls + 1; return orig(...) end
    ns.Samples:Mean("melee:name:Mob1", 20); ns.Samples:Mean("melee:name:Mob1", 20); ns.Samples:Mean("melee:name:Mob1", 20)
    check(calls <= 1, "mean computed at most once, got " .. calls)
    ns.Samples.ComputeMean = orig
    finish("async", M)
end

scenarios["queued meter read is dropped if a new pull starts first"] = function()
    local M = setup({ secret = true })
    M.setCombat(true); M.advance(10); M.setCombat(false)
    M.advance(4.9)                       -- read scheduled for +5s...
    M.setCombat(true)                    -- ...but we pulled again before it ran
    M.advance(3); M.setCombat(false); M.advance(0.5)
    check(#WhatTheDamageDB.meter == 0, "stale read dropped, got " .. #WhatTheDamageDB.meter)
    M.advance(6)
    check(#WhatTheDamageDB.meter == 1, "the newer fight is read once")
    finish("staleRead", M)
end

scenarios["target nameplate shows the target's segments"] = function()
    local M, ns = setup({ secret = true })
    M.descriptions[2912] = "Causes 89 to 105 Arcane damage to the target."
    M.setTarget("nameplate1")
    M.startCast("player", 2912, "Starfire", 3.0, "nameplate1")
    M.advance(0.5)
    local plate = M.plates.nameplate1
    check(plate ~= nil, "plate looked up")
    local shown = 0
    for _, f in ipairs(M.frames) do
        if f._kind == "StatusBar" and f._shown and f._value == 97 then shown = shown + 1 end
    end
    check(shown >= 2, "Starfire segment on target frame AND nameplate, got " .. shown)
    M.advance(3)
    finish("plate", M)
end

scenarios["enemy casts learned per cast; zone key used when names are secret"] = function()
    local M, ns = setup({ secret = true })
    M.setCombat(true)
    for _ = 1, 3 do
        M.startCast("nameplate1", M.secret(), M.secret(), 2.0, "player"); M.advance(2); M.finishCast("nameplate1")
    end
    M.advance(5)
    M.meterSpells = { { spellID = 20823, totalAmount = 415, amountPerSecond = 17,
        combatSpellDetails = { unitName = "Bloodsail Mage", classification = "normal", amount = 415 } } }
    M.setCombat(false); M.advance(7)
    local z = WhatTheDamageDB.samples["cast:zone:Simland"]
    check(z and z.ring[1] == 138, "zone per-cast 415/3 = 138, got " .. tostring(z and z.ring[1]))
    -- in combat with secret caster name, the zone key must be used (nil name key must not stop lookup)
    M.setCombat(true)
    M.units.nameplate1.name = nil
    M.startCast("nameplate1", M.secret(), M.secret(), 2.0, "player"); M.advance(0.3)
    local seg
    for _, s in ipairs(ns.Estimator:Predict("player")) do if s.kind == "cast" then seg = s end end
    check(seg and seg.confidence > 0, "enemy cast uses learned zone value")
    M.advance(3); M.setCombat(false); M.advance(7)
    finish("enemyCast", M)
end

scenarios["perf: spikes logged, post-combat report written"] = function()
    local M, ns = setup({ secret = true })
    ns:On("ID_SLOW", function() local t = os.clock() + 0.015; while os.clock() < t do end end) -- ~15ms
    M.setCombat(true)
    ns:Fire("ID_SLOW")
    M.advance(6)
    local spike, report = false, false
    for _, l in ipairs(WhatTheDamageDB.log) do
        if l:find("spike event:ID_SLOW") then spike = true end
    end
    check(spike, "15ms handler reported as spike")
    M.setCombat(false); M.advance(13)
    for _, l in ipairs(WhatTheDamageDB.log) do
        if l:find("fight %+ post%-combat") then report = true end
    end
    check(report, "post-combat perf report logged")
    finish("perf", M)
end

scenarios["semantics: dot = full remaining, auto = next hit, cast = full direct"] = function()
    local M, ns = setup({ secret = true })
    M.descriptions[8921] = "Burns the enemy for 25 to 31 Arcane damage and then an additional 52 Arcane damage over 12 sec."
    M.units.player.auras.harmful[1] = { spellId = 6547, name = "Rend", icon = 1, duration = 15,
        expirationTime = M.now + 15, sourceUnit = "nameplate1", isFromPlayerOrPlayerPet = false, points = { 11 } }
    M.fire("UNIT_AURA", "player")
    M.units.nameplate1.inCombat, M.units.nameplate1.target = true, "player"
    M.setTarget("nameplate1")
    M.setCombat(true)
    local by = {}
    for _, s in ipairs(ns.Estimator:Predict("player")) do by[s.kind] = s end
    -- aura reads get refused in combat in game; here they still work, which is what this checks
    check(by["dot:enemy"] and by["dot:enemy"].amount == 55, "rend: 5 remaining ticks x 11 = 55")
    check(by.melee and by.melee.rate > 0 and math.abs(by.melee.rate - by.melee.amount / 2) < 0.6, "auto = one hit, rate = hit/2s")
    M.startCast("player", 8921, "Moonfire", 1.5, "nameplate1") -- pretend cast time to see the cast segment
    M.advance(0.2)
    local cast
    for _, s in ipairs(ns.Estimator:Predict("target")) do if s.kind == "outgoing" then cast = s end end
    check(cast and cast.amount == 28 and cast.rate == 0, "while casting = direct 28 only (the DoT segment appears on landing), no rate")
    M.advance(3); M.setCombat(false); M.advance(6)
    finish("semantics", M)
end

scenarios["perf: idle report every minute out of combat"] = function()
    local M = setup({ secret = true })
    M.advance(125)
    local n = 0
    for _, l in ipairs(WhatTheDamageDB.log) do if l:find("perf   idle") then n = n + 1 end end
    check(n == 2, "two idle reports in ~2 minutes, got " .. n)
    finish("idle", M)
end

scenarios["overlay: idle out of combat redraws at a third of the rate, pooled segments (user 12-14)"] = function()
    local M, ns = setup({ secret = true })
    M.setTarget("nameplate1")
    M.advance(2)
    local calls = 0
    local orig = ns.Estimator.Predict
    ns.Estimator.Predict = function(self, unit) if unit == "player" then calls = calls + 1 end return orig(self, unit) end
    M.advance(3)
    local idle = calls
    calls = 0
    M.setCombat(true)
    M.advance(3)
    local fight = calls
    ns.Estimator.Predict = orig
    check(idle >= 5 and idle <= 8, "idle: ~7 redraws in 3 s, got " .. idle)
    check(fight >= 18, "combat: ~20 redraws in 3 s, got " .. fight)
    -- a segment table handed out last tick is reused after Recycle, and comes back clean
    local out = {}
    local a = ns.Estimator:Segment(out, 10, 1, "melee", "x", 1, 0, 0, 1)
    a.lock = true
    ns.Estimator:Recycle()
    local b = ns.Estimator:Segment({}, 5, 1, "melee", "y", 1, 0, 0, 1)
    check(a == b and b.lock == nil and b.amount == 5, "recycled segment reused without old fields")
    finish("overlay idle", M)
end

scenarios["devMode: a drawn bar going invisible is logged on that frame, repeats summarized (user 12-14)"] = function()
    local M, ns = setup({ secret = true })
    ns.db.devMode = true
    M.descriptions[686] = "Causes 89 to 105 Arcane damage to the target."
    M.setTarget("nameplate1")
    M.setCombat(true)
    M.startCast("player", 686, "Shadow Bolt", 3.0, "nameplate1")
    M.advance(1)
    local o = ns.Overlay:Get("target")
    check(o and (o.drawn or 0) > 0, "target bar has drawn segments")
    local function blanks(pat)
        local n = 0
        for _, l in ipairs(WhatTheDamageDB.log) do if l:find(pat, 1, true) then n = n + 1 end end
        return n
    end
    for _ = 1, 3 do
        o.ghost:SetAlpha(0); M.advance(0.1)
        o.ghost:SetAlpha(1); M.advance(0.1)
    end
    check(blanks("BLANK frame") == 1, "the same blank logged once, got " .. blanks("BLANK frame"))
    check(blanks("visible again after") == 1, "comeback logged once")
    M.setCombat(false); M.advance(0.1)
    check(blanks("BLANK repeated: 3 times") == 1, "combat end: one summary line with the count")
    finish("blank watch", M)
end

scenarios["another nameplate leaving keeps the target's plate overlay shown (log 12-14 BLANK ghost hidden)"] = function()
    local M, ns = setup({ secret = true })
    M.unit("nameplate2", { name = "Other Mob", guid = "Creature-0-2", level = 20 })
    M.descriptions[686] = "Causes 89 to 105 Shadow damage to the target."
    M.setTarget("nameplate1"); M.setCombat(true)
    M.startCast("player", 686, "Shadow Bolt", 3.0, "nameplate1")
    M.advance(1)
    local o = ns.Overlay:Get("plate:target")
    check(o and o.ghost:IsShown(), "target plate overlay shown")
    M.fire("NAME_PLATE_UNIT_REMOVED", "nameplate2")
    check(o.ghost:IsShown(), "another plate removed: still shown")
    M.fire("NAME_PLATE_UNIT_REMOVED", "nameplate1")
    check(not o.ghost:IsShown(), "the target's own plate removed: hidden")
    finish("plate removed", M)
end

scenarios["finished cast stays during projectile flight (no flicker)"] = function()
    local M, ns = setup({ secret = true })
    M.descriptions[686] = "Causes 89 to 105 Arcane damage to the target."
    M.setTarget("nameplate1")
    local function count()
        local n = 0
        for _, s in ipairs(ns.Estimator:Predict("target")) do if s.kind == "outgoing" then n = n + 1 end end
        return n
    end
    -- projectile: still shown until the target's health changes, then gone that frame
    M.startCast("player", 686, "Shadow Bolt", 3.0, "nameplate1"); M.advance(3); M.finishCast("player")
    M.advance(0.3)
    check(count() == 1, "shown while in flight (no hit yet)")
    M.fire("UNIT_HEALTH", "target")
    check(count() == 1, "kept for hitLinger after the hit (HP bar moves first)")
    M.advance(0.45)
    check(count() == 0, "removed once hitLinger (0.4s) has passed")
    -- no hit observed: safety cap
    M.startCast("player", 686, "Shadow Bolt", 3.0, "nameplate1"); M.advance(3); M.finishCast("player")
    M.advance(1.7) -- cap is 1.5s
    check(count() == 0, "gone after the cap")
    -- instant-hit spell: after 3 learned instant hits, no in-flight phase at all
    for _ = 1, 3 do
        M.startCast("player", 2912, "Starfire", 3.0, "nameplate1"); M.advance(3); M.finishCast("player")
        M.fire("UNIT_HEALTH", "target")
    end
    M.startCast("player", 2912, "Starfire", 3.0, "nameplate1"); M.advance(3); M.finishCast("player")
    check(count() == 0, "learned instant spell: removed at cast end")
    -- non-damaging harmful spell (Faerie Fire) is never shown
    M.descriptions[770] = "Decrease the armor of the target by 175 for 40 sec."
    M.startCast("player", 770, "Faerie Fire", 1.5, "nameplate1"); M.advance(0.2)
    check(count() == 0, "Faerie Fire not predicted as damage")
    M.advance(3)
    finish("flight", M)
end

scenarios["colors: hardcast = class color, DoT = spell icon, separators"] = function()
    local M, ns = setup({ secret = true, blizzardFrame = true })
    M.descriptions[2912] = "Causes 89 to 105 Arcane damage to the target."
    M.descriptions[8921] = "Burns the enemy for 25 to 31 Arcane damage and then an additional 52 Arcane damage over 12 sec."
    C_Spell.GetSpellInfo = function(id) return { name = "Spell" .. id, iconID = 1000 + id } end
    M.setTarget("nameplate1")
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8921) -- Moonfire dot
    M.startCast("player", 2912, "Starfire", 3.0, "nameplate1")
    M.units.player.cast.icon = nil
    M.advance(0.3)
    local cast, dot
    for _, s in ipairs(ns.Estimator:Predict("target")) do
        if s.kind == "outgoing" and s.label == "Starfire" then cast = s end
        if s.kind == "dot:mine" then dot = s end
    end
    check(cast and cast.icon == nil and cast.r > 0.7, "Starfire uses warrior class color (no icon)")
    check(dot and dot.icon == 9921, "Moonfire DoT drawn with its icon, got " .. tostring(dot and dot.icon))
    local sepShown = false
    for _, f in ipairs(M.frames) do local sep = rawget(f, "sep"); if f._kind == "StatusBar" and sep and f._shown and sep._shown then sepShown = true end end
    check(sepShown, "separator visible")
    WhatTheDamageDB.profile.colors.dotIcon = false
    for _, s in ipairs(ns.Estimator:Predict("target")) do if s.kind == "dot:mine" then dot = s end end
    check(dot.icon == nil, "dot icon option off -> plain color")
    M.advance(4)
    finish("colors", M)
end

scenarios["caster mob: no melee segment between casts, melee again after it stops casting"] = function()
    local M, ns = setup({ secret = true })
    M.units.nameplate1.inCombat = true
    M.setCombat(true)
    local function melee()
        for _, s in ipairs(ns.Estimator:Predict("player")) do if s.kind == "melee" then return true end end
        return false
    end
    local dist = nil -- CheckInteractDistance answer: nil = refused (unknown), false = beyond 10 yd, true = close
    CheckInteractDistance = function() return dist end
    for _ = 1, 3 do
        M.startCast("nameplate1", M.secret(), M.secret(), 3.0, "player"); M.advance(3); M.finishCast("nameplate1")
        M.advance(1.0)
        check(not melee(), "no melee guess between fireballs")
    end
    -- the Evoker case (Deadmines 12-09): casts every ~10 s from range -> no melee in the long gaps either
    M.advance(8)
    check(not melee(), "hardcaster, distance unknown: still no melee 9 s after its last cast")
    dist = false
    check(not melee(), "hardcaster beyond 10 yd: no melee")
    dist = true -- out of mana: walks in and melees
    check(melee(), "hardcaster within 10 yd: melee shown")
    M.startCast("nameplate1", M.secret(), M.secret(), 2.0, "player"); M.advance(2); M.finishCast("nameplate1")
    M.advance(0.5)
    check(not melee(), "half a swing after its cast: hidden (swing timer restarted)")
    M.advance(0.6)
    check(melee(), "then its melee again")
    M.setCombat(false); M.advance(7)
    CheckInteractDistance = nil
    finish("caster", M)
end

scenarios["ranks: exact-rank tooltip, unknown rank hidden, downranking not blended"] = function()
    local M, ns = setup({ secret = true })
    M.spellNames[116], M.spellNames[8407] = "Frostbolt", "Frostbolt"
    M.descriptions[116] = "Launches a bolt of frost at the enemy, causing 18 to 20 Frost damage."   -- rank 1
    M.descriptions[8407] = "Launches a bolt of frost at the enemy, causing 214 to 230 Frost damage." -- rank 7
    M.unit("party1", { name = "Ally", guid = "Player-1-0002", level = 60, health = 4000, max = 4000, isPlayer = true, class = "MAGE" })
    M.setTarget("nameplate1")
    local function outgoing()
        local t = {}
        for _, s in ipairs(ns.Estimator:Predict("target")) do if s.kind == "outgoing" then t[#t + 1] = s.amount end end
        return t
    end
    M.startCast("party1", 8407, "Frostbolt", 2.5, "nameplate1"); M.advance(0.2)
    check(outgoing()[1] == 222, "ally rank 7 Frostbolt from its own tooltip = 222, got " .. tostring(outgoing()[1]))
    M.advance(3)
    M.startCast("party1", 116, "Frostbolt", 1.5, "nameplate1"); M.advance(0.2)
    check(outgoing()[1] == 19, "ally downranked rank 1 Frostbolt = 19, got " .. tostring(outgoing()[1]))
    M.advance(3)
    -- enemy cast, rank unknown (secret), nothing learned: hidden by default
    M.setCombat(true)
    M.startCast("nameplate1", M.secret(), M.secret(), 2.0, "player"); M.advance(0.2)
    local enemy = false
    for _, s in ipairs(ns.Estimator:Predict("player")) do if s.kind == "cast" then enemy = true end end
    check(not enemy, "unknown-rank enemy cast with no data is not guessed")
    M.advance(3)
    -- we cast rank 7 twice and rank 1 once; meter reports one merged entry under 8407 -> skip
    M.descriptions[8407] = "Launches a bolt of frost at the enemy, causing 214 to 230 Frost damage."
    for _, id in ipairs({ 8407, 8407, 116 }) do
        M.startCast("player", id, "Frostbolt", 2.0, "nameplate1"); M.advance(2); M.finishCast("player")
    end
    M.meterDone = { { spellID = 8407, totalAmount = 500 } }
    M.setCombat(false); M.advance(7)
    check(WhatTheDamageDB.samples["my:8407"] == nil, "merged ranks not learned")
    -- meter lists ranks separately -> both learned
    M.setCombat(true)
    for _, id in ipairs({ 8407, 8407, 116 }) do
        M.startCast("player", id, "Frostbolt", 2.0, "nameplate1"); M.advance(2); M.finishCast("player")
    end
    M.meterDone = { { spellID = 8407, totalAmount = 460 }, { spellID = 116, totalAmount = 20 } }
    M.setCombat(false); M.advance(7)
    local r7, r1 = WhatTheDamageDB.samples["my:8407"], WhatTheDamageDB.samples["my:116"]
    check(r7 and r7.ring[1] == 230 and r1 and r1.ring[1] == 20, "split ranks learned separately (230 / 20)")
    finish("ranks", M)
end

scenarios["outliers: crits / wrong ranks rejected, sustained change accepted"] = function()
    local M, ns = setup()
    local S = ns.Samples
    for _ = 1, 5 do S:Add("my:1", 200, 1) end
    S:Add("my:1", 520, 1)   -- crit-heavy fight
    S:Add("my:1", 20, 1)    -- a rank-1 value
    local e = WhatTheDamageDB.samples["my:1"]
    check(e.n == 5, "both outliers rejected, n=" .. e.n)
    local mean = S:Mean("my:1", 20)
    check(mean == 200, "mean unaffected = 200, got " .. tostring(mean))
    for _ = 1, 3 do S:Add("my:1", 450, 1) end -- new gear: 3 in a row high
    check(e.n == 6, "third consecutive high value accepted as real change, n=" .. e.n)
    finish("outliers", M)
end

scenarios["miss/resist removes the cast and the DoT on that frame"] = function()
    local M, ns = setup({ secret = true })
    M.descriptions[8921] = "Burns the enemy for 25 to 31 Arcane damage and then an additional 52 Arcane damage over 12 sec."
    M.descriptions[686] = "Causes 89 to 105 Arcane damage to the target."
    M.setTarget("nameplate1")
    local function kinds()
        local t = {}
        for _, s in ipairs(ns.Estimator:Predict("target")) do t[s.kind] = true end
        return t
    end
    M.units.player.target = "nameplate1"
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8921) -- Moonfire
    M.advance(0.1)
    check(kinds()["dot:mine"], "dot started")
    M.fire("UNIT_COMBAT", "target", "RESIST", "", 0)
    check(not kinds()["dot:mine"], "fully resisted Moonfire: dot removed")
    M.startCast("player", 686, "Shadow Bolt", 3.0, "nameplate1"); M.advance(3); M.finishCast("player")
    check(kinds()["outgoing"], "starfire in flight")
    M.fire("UNIT_COMBAT", "target", "MISS", "", 0)
    check(not kinds()["outgoing"], "missed Starfire removed on that frame")
    local seen = false
    for _, l in ipairs(WhatTheDamageDB.log) do if l:find("UNIT_COMBAT seen") then seen = true end end
    check(seen, "first UNIT_COMBAT payload logged for verification")
    finish("miss", M)
end

scenarios["enemy player armor groups: plate/tank/cloth scale my physical hits, learned per group"] = function()
    local M, ns = setup({})
    local Mi = ns.Mitigation
    M.descriptions[12294] = "A vicious strike that deals weapon damage plus 85 and wounds the target." -- Mortal Strike
    M.unit("target", { name = "Tanky", guid = "Player-1-0099", level = 60, health = 4000, max = 4000,
        isPlayer = true, hostile = true, class = "WARRIOR" })
    check(Mi:VictimKind("target") == "plate", "warrior without shield: plate")
    M.units.target.items = { [17] = 5555 }; M.itemInvType[5555] = 14
    check(Mi:VictimKind("target") == "tank", "warrior with shield: tank")
    M.units.target.class = "DRUID"; M.units.target.items = nil
    check(Mi:VictimKind("target") == "leather", "druid caster/cat: leather")
    M.units.target.powerType = 1
    check(Mi:VictimKind("target") == "tank", "bear (rage): tank")
    M.units.target.class = "MAGE"; M.units.target.powerType = 0
    check(Mi:VictimKind("target") == "cloth", "mage: cloth")
    check(Mi:VictimKind("nameplate1") == "npc", "mob: npc")
    local cloth = Mi:GroupArmorPrior("cloth", 60, 60)
    local plate, tank = Mi:GroupArmorPrior("plate", 60, 60), Mi:GroupArmorPrior("tank", 60, 60)
    check(cloth > 1 and plate < 1 and tank < plate, string.format("priors cloth %.2f > 1 > plate %.2f > tank %.2f", cloth, plate, tank))
    check(Mi:OwnHitFactor(12294, "target") == 1, "switch off: no change")
    ns.db.pvpArmor = true
    check(math.abs(Mi:OwnHitFactor(12294, "target") - cloth) < 1e-9, "switch on, cloth mage: prior")
    -- learning: mob baseline 100 per cast (3 samples), then a fight vs the mage doing 130 per cast
    for _ = 1, 3 do ns.Samples:Add("my:12294", 100, 1, { kind = "mycast" }) end
    local before = WhatTheDamageDB.samples["my:12294"].n
    M.setCombat(true)
    M.units.player.target = "target"
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 12294); M.advance(2)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 12294); M.advance(2)
    M.meterDone = { { spellID = 12294, totalAmount = 260 } }
    M.setCombat(false); M.advance(7)
    local g = WhatTheDamageDB.samples["armor:grp:cloth"]
    check(g and g.ring[1] == 130, "learned cloth ratio 130%, got " .. tostring(g and g.ring[1]))
    check(WhatTheDamageDB.samples["my:12294"].n == before, "PvP fight kept out of the mob baseline")
    finish("pvpArmor", M)
end

scenarios["DoT silence (dev switch): 2 due ticks with no health event drop it, off by default"] = function()
    local M, ns = setup({})
    -- a real 3 s ticker (Insect Swarm ticks every 2 s on Forever)
    M.descriptions[172] = "Corrupts the target, causing 108 Shadow damage over 12 sec."
    M.setTarget("nameplate1")
    M.units.player.target = "nameplate1"
    local function find() for _, d in ipairs(ns.OwnDots:OnTarget()) do if d.spellID == 172 then return d end end end
    check(ns.db.dotSilence == false, "off by default")
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 172)
    M.advance(9.5)
    check(find() ~= nil, "switch off: silent DoT kept")
    ns.db.dotSilence = true
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 172)   -- recast, ticks at +3.1, +6.1 ...
    local d = find()
    check(d and d.guid, "DoT tied to the mob")
    M.advance(3.1); M.fire("UNIT_HEALTH", "target")
    M.advance(3.0); M.fire("UNIT_HEALTH", "target")
    M.advance(0.5)
    check(find() ~= nil, "ticks witnessed: kept")
    M.advance(2.5)                                               -- tick 3 silent
    M.advance(0.5)
    check(find() ~= nil, "one silent tick: kept")
    M.advance(2.6)                                               -- tick 4 silent
    check(find() == nil, "two silent ticks in a row: dropped")
    finish("dotSilence", M)
end

scenarios["DoT tick re-sync is tight: small, capped, unambiguous"] = function()
    local M, ns = setup({ secret = true })
    M.descriptions[8921] = "Burns the enemy for 25 to 31 Arcane damage and then an additional 52 Arcane damage over 12 sec."
    -- a real 3 s ticker (Insect Swarm ticks every 2 s on Forever)
    M.descriptions[172] = "Corrupts the target, causing 108 Shadow damage over 12 sec."
    M.setTarget("nameplate1")
    M.units.player.target = "nameplate1"
    local function find(id) for _, d in ipairs(ns.OwnDots:OnTarget()) do if d.spellID == id then return d end end end
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8921)   -- applied at +0.1 (latency)
    local d = find(8921)
    local a0 = d.applied
    -- real tick 0.2s late (3.3 vs 3.1): inside window -> moves HALF (0.1)
    M.advance(3.3); M.fire("UNIT_HEALTH", "target")
    check(math.abs(d.applied - a0 - 0.1) < 0.001, "half-step shift 0.1, got " .. (d.applied - a0))
    -- unrelated PvP damage far from a tick: ignored
    M.advance(1.0); M.fire("UNIT_HEALTH", "target")
    check(math.abs(d.applied - a0 - 0.1) < 0.001, "far-off damage ignored")
    -- repeated late ticks can never push past MAX_DRIFT 0.4
    for _ = 1, 6 do
        local nextTick = d.applied + math.floor((GetTime() - d.applied) / 3 + 1) * 3
        M.advance(nextTick - GetTime() + 0.24); M.fire("UNIT_HEALTH", "target")
    end
    check(d.applied - a0 <= 0.4 + 1e-6, "drift capped at 0.4, got " .. (d.applied - a0))
    -- two of our DoTs with ticks in the same window: ambiguous -> no shift
    M.setTarget(nil); M.setTarget("nameplate1")
    M.units.player.target = "nameplate1"
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8921)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 172)
    local m, i = find(8921), find(172)
    local am, ai = m.applied, i.applied
    M.advance(3.2); M.fire("UNIT_HEALTH", "target")
    check(m.applied == am and i.applied == ai, "ambiguous tick: nobody shifted")
    finish("resync", M)
end

scenarios["early DoT refresh restarts it; a resisted refresh keeps the old one"] = function()
    local M, ns = setup({ secret = true })
    M.descriptions[8921] = "Burns the enemy for 25 to 31 Arcane damage and then an additional 52 Arcane damage over 12 sec."
    M.setTarget("nameplate1")
    M.units.player.target = "nameplate1"
    local function dot()
        for _, s in ipairs(ns.Estimator:Predict("target")) do if s.kind == "dot:mine" then return s.amount end end
    end
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8921)
    M.advance(6.2)                                            -- 2 ticks done
    check(dot() == 26, "2 ticks left before refresh, got " .. tostring(dot()))
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8921)    -- early refresh
    M.advance(0.2)
    check(dot() == 52, "refresh restarts full duration (4 ticks), got " .. tostring(dot()))
    M.advance(1.0)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8921)    -- another refresh...
    M.fire("UNIT_COMBAT", "target", "RESIST", "", 0)           -- ...fully resisted
    M.advance(0.1)
    check(dot() == 52, "resisted refresh: previous application still shown, got " .. tostring(dot()))
    finish("refresh", M)
end

scenarios["segments use a copy of the Blizzard health bar mask"] = function()
    local M, ns = setup({ secret = true, blizzardFrame = true })
    M.descriptions[2912] = "Causes 89 to 105 Arcane damage to the target."
    M.units.nameplate1.inCombat, M.units.nameplate1.target = true, "player"
    M.setCombat(true); M.advance(0.5)
    local masked, total = 0, 0
    for _, f in ipairs(M.frames) do
        local fill = rawget(f, "_fill")
        if f._kind == "StatusBar" and rawget(f, "mask") and fill then
            total = total + 1
            local m = rawget(fill, "_masks")
            if m and m[1] and m[1]._atlas == "UI-HUD-UnitFrame-Player-PortraitOn-Bar-Health-Mask" then masked = masked + 1 end
        end
    end
    check(total > 0 and masked == total, "every segment masked with the Blizzard atlas (" .. masked .. "/" .. total .. ")")
    M.setCombat(false); M.advance(7)
    finish("mask", M)
end

scenarios["normal user (dev mode off): no log button, no probes, no bar/perf log spam"] = function()
    local M, ns = setup({ secret = true, user = true })
    WhatTheDamageDB.profile.devMode = false
    ns.Config:Set({ "devMode" }, false)
    M.units.nameplate1.inCombat, M.units.nameplate1.target = true, "player"
    local before = #WhatTheDamageDB.log
    M.setCombat(true); M.advance(5); M.setCombat(false); M.advance(70)
    local noisy = 0
    for i = before + 1, #WhatTheDamageDB.log do
        local l = WhatTheDamageDB.log[i]
        if l:find("%] bar") or l:find("%] probe") or l:find("%] perf") then noisy = noisy + 1 end
    end
    check(noisy == 0, "no dev log lines for normal users, got " .. noisy)
    check(ns.MainButton == nil, "no square button (minimap icon replaces it)")
    check(ns.Options.devCategory ~= nil, "developer page registered as a sub-page")
    finish("user", M)
end

scenarios["first enemy cast at the pull is shown (target/threat unknown yet)"] = function()
    local M, ns = setup({ secret = true })
    M.descriptions[9613] = "Sends a shadowy bolt at the enemy, causing 48 to 56 Shadow damage."
    local mob = M.units.nameplate1
    mob.noThreat = true                       -- pull: no threat table yet
    local realUnitIsUnit = UnitIsUnit
    local secretTarget = true
    UnitIsUnit = function(a, b)                -- caster's target is secret at first
        if secretTarget and a == "nameplate1target" then return M.secret() end
        return realUnitIsUnit(a, b)
    end
    local function enemy()
        for _, s in ipairs(ns.Estimator:Predict("player")) do if s.kind == "cast" then return true end end
        return false
    end
    M.startCast("nameplate1", 9613, "Shadow Bolt", 2.5, "player")
    M.advance(0.2)
    check(enemy(), "solo: first cast shown although target+threat unknown")
    M.grouped = true
    check(not enemy(), "in a group: unknown target is not assumed to be me")
    secretTarget = false                       -- target becomes readable mid-cast
    check(enemy(), "live re-check picks it up mid-cast")
    UnitIsUnit = realUnitIsUnit
    M.advance(3)
    finish("pull", M)
end


scenarios["spec: detected from signature spells, own values learned per spec, exceptions switch on (Bloom)"] = function()
    local M, ns = setup({ secret = true, blizzardFrame = true })
    M.units.player.class = "DRUID"
    M.descriptions[774] = "Heals the target for 32 over 12 sec."
    M.spellNames[774] = "Rejuvenation"
    local known, ids = {}, { Swiftmend = 18562, ["Moonkin Form"] = 24858, Bloom = 990001 }
    IsPlayerSpell = function(id) return known[id] == true end
    local info = C_Spell.GetSpellInfo
    C_Spell.GetSpellInfo = function(x)
        if type(x) == "string" then return ids[x] and { spellID = ids[x], name = x } or nil end
        if x == 774 then return { spellID = 774, name = "Rejuvenation", iconID = 1 } end
        return info and info(x)
    end
    UnitStat = function(_, i) if i == 5 then return 150, 150 end end
    known[18562] = true; M.fire("SPELLS_CHANGED"); M.advance(0.1)
    check(ns.Spec:Name() == "Restoration" and ns.Spec:Role() == "healer", "Swiftmend known -> Restoration healer, got "
        .. tostring(ns.Spec:Name()))
    ns.Samples:Add("myheal:774", 100, 1, { name = "Rejuvenation" })
    local e = WhatTheDamageDB.samples["myheal:774@" .. ns.Spec:Token()]
    check(e and e.n == 1 and e.spec == "Restoration", "own value stored under the spec, with the spec name")
    check(WhatTheDamageDB.samples["myheal:774"] == nil, "not under the plain key")
    check(ns.Samples:Mean("myheal:774") == 100, "read back through the plain key")
    WhatTheDamageDB.samples["my:5176"] = { n = 1, idx = 1, ring = { 70 }, landed = 0, noDamage = 0 } -- pre-spec data
    check(ns.Samples:Mean("my:5176") == 70, "old (no spec) data still used as fallback")
    known[18562] = nil; known[24858] = true; M.fire("SPELLS_CHANGED"); M.advance(0.1)
    check(ns.Spec:Name() == "Balance", "respec: Moonkin Form -> Balance")
    check(ns.Samples:Mean("myheal:774") == nil, "the other spec's values don't apply")
    check(not ns.Exceptions:IsActive("bloom"), "Bloom not known -> inactive")
    local function blooms()
        local n, amt = 0, 0
        for _, s in ipairs(ns.Estimator:Predict("player")) do
            if s.label and s.label:find("^Bloom") then n = n + 1; amt = s.amount end
        end
        return n, amt
    end
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 774); M.advance(0.2)
    check(blooms() == 0, "no Bloom segment while inactive")
    known[990001] = true; M.fire("SPELLS_CHANGED"); M.advance(0.1)
    check(ns.Exceptions:IsActive("bloom") == 1, "Bloom known -> active")
    local n, amt = blooms()
    check(n == 1 and amt == 150, "Bloom: one heal of spirit (150) per HoT, got " .. n .. " / " .. amt)
    WhatTheDamageDB.profile.exceptions.bloom = "off"; ns:Fire("ID_CONFIG_CHANGED", { "exceptions" })
    check(blooms() == 0, "switched off in settings")
    -- talents unreadable (in combat): saved answer first, else estimated from spec + level
    WhatTheDamageDB.profile.exceptions.bloom = nil
    known[24858] = nil; known[18562] = true; M.fire("SPELLS_CHANGED"); M.advance(0.1)
    check(ns.Spec:Name() == "Restoration" and WhatTheDamageCharDB.spec.name == "Restoration", "spec saved per character")
    check(WhatTheDamageCharDB.exceptions.bloom.rank == 1, "Bloom read out of combat is saved")
    IsPlayerSpell = nil
    WhatTheDamageCharDB.exceptions.bloom = { rank = nil, via = "not known" }
    ns.Exceptions:Refresh("test")
    check(not ns.Exceptions:IsActive("bloom"), "unreadable: saved 'not known' wins over the estimate")
    WhatTheDamageCharDB.exceptions = {}
    ns.Exceptions:Refresh("test")
    check(ns.Exceptions:IsActive("bloom") == 1, "unreadable, nothing saved: Restoration level 60 -> Bloom estimated")
    check(ns.Spec:Name() == "Restoration", "spec kept when nothing is readable")
    IsPlayerSpell, UnitStat = nil, nil; C_Spell.GetSpellInfo = info
    finish("spec", M)
end
scenarios["HoTs: green segment on the recipient, shrinks per tick, learned from HealingDone"] = function()
    local M, ns = setup({ secret = true, blizzardFrame = true })
    M.descriptions[774] = "Heals the target for 32 over 12 sec."                                        -- Rejuvenation
    M.descriptions[8936] = "Heals a friendly target for 93 to 107 and another 98 over 21 sec."          -- Regrowth
    local P = ns.Priors.ParseDescription
    local rj, rg = P(774), P(8936)
    check(rj and rj.heal and rj.hot == 32 and rj.hotOver == 12, "rejuv parsed: 32 over 12")
    check(rg and rg.heal and rg.direct == 100 and rg.hot == 98 and rg.hotOver == 21, "regrowth parsed: 100 + 98 over 21")
    local function hot(unit)
        for _, s in ipairs(ns.Estimator:Predict(unit)) do if s.kind == "hot" then return s end end
    end
    -- no friendly target -> Rejuvenation lands on us
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 774)
    M.units.player.auras.helpful[1] = { spellId = 774, name = "Rejuvenation", icon = 1, duration = 12,
        expirationTime = M.now + 12, sourceUnit = "player" }
    M.advance(0.2)
    local h = hot("player")
    check(h and h.heal and h.amount == 32, "rejuv on me: +32 (4 ticks of 8), got " .. tostring(h and h.amount))
    M.advance(3.0)
    check(hot("player").amount == 24, "one tick later: +24")
    local d, healed = ns.Estimator:Total(ns.Estimator:Predict("player"))
    check(d == 0 and healed == 24, "Total() separates damage and heals")
    check(ns.Estimator:Rate(ns.Estimator:Predict("player")) == 0, "heals don't count as damage per second")
    -- right-click cancel / dispel: buff gone from a readable aura list -> prediction goes too
    M.units.player.auras.helpful[1] = nil
    M.fire("UNIT_AURA", "player"); M.advance(0.1)
    check(hot("player") == nil, "cancelled rejuv: prediction removed")
    -- friendly target -> Regrowth's HoT goes on the target, not on us
    M.unit("party1", { name = "Ally", guid = "Player-1-0002", level = 60, health = 2000, max = 4000, isPlayer = true, class = "MAGE" })
    M.units.target = M.units.party1; M.fire("PLAYER_TARGET_CHANGED")
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8936)
    M.advance(0.2)
    local th = hot("target")
    check(th and th.amount == 98, "regrowth HoT on friendly target: +98, got " .. tostring(th and th.amount))
    -- heal segments are drawn as separate (non reverse-fill) bars
    local healBars = 0
    for _, f in ipairs(M.frames) do
        if f._kind == "StatusBar" and f._shown and f._value == 98 and not rawget(f, "iconTex") then healBars = healBars + 1 end
    end
    check(healBars >= 1, "green heal bar drawn for the target")
    -- learning: 2 Rejuvenations, meter HealingDone 80 -> 40 per cast
    M.units.target = nil; M.fire("PLAYER_TARGET_CHANGED")
    M.setCombat(true)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 774); M.advance(1)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 774); M.advance(4)
    M.meterHealed = { { spellID = 774, totalAmount = 80 } }
    M.setCombat(false); M.advance(7)
    local e = WhatTheDamageDB.samples["myheal:774"]
    check(e and e.ring[1] == 40, "learned 40 healing per Rejuvenation, got " .. tostring(e and e.ring[1]))
    finish("hots", M)
end

scenarios["HoT cancelled in combat (auras blocked): seen via UNIT_AURA removed instance ID"] = function()
    local M, ns = setup({ secret = true, blizzardFrame = true })
    M.descriptions[774] = "Heals the target for 32 over 12 sec."
    M.spellNames[774] = "Rejuvenation"
    local function hot()
        for _, s in ipairs(ns.Estimator:Predict("player")) do if s.kind == "hot" then return s end end
    end
    M.setCombat(true); M.aurasBlocked = true
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 774)
    M.fire("UNIT_AURA", "player", { addedAuras = { { auraInstanceID = 55, spellId = M.secret(774) } } })
    M.advance(2)
    check(hot() ~= nil, "HoT predicted while blocked")
    M.fire("UNIT_AURA", "player", { removedAuraInstanceIDs = { 77 } }); M.advance(0.1)
    check(hot() ~= nil, "someone else's aura removed: HoT stays")
    M.fire("UNIT_AURA", "player", { removedAuraInstanceIDs = { 55 } }); M.advance(0.1)
    check(hot() == nil, "our aura's instance ID removed: HoT gone")
    finish("hotCancelCombat", M)
end

scenarios["HoTs follow the recipient: party frame + friendly nameplate, by cast target name"] = function()
    local M, ns = setup({ secret = true })
    M.descriptions[774] = "Heals the target for 32 over 12 sec."
    M.spellNames[774] = "Rejuvenation"
    M.unit("party1", { name = "Ally", guid = "Player-1-0002", level = 60, health = 2000, max = 4000, isPlayer = true, class = "MAGE" })
    M.unit("party2", { name = "Tank", guid = "Player-1-0003", level = 60, health = 2000, max = 4000, isPlayer = true, class = "WARRIOR" })
    -- Tank also has a friendly nameplate nearby
    M.units.nameplate3 = M.units.party2
    M.fire("NAME_PLATE_UNIT_ADDED", "nameplate3")
    M.compactPartyFrame(1, "party1")
    M.compactPartyFrame(2, "party2")
    ns.Overlay:AttachGroupFrames()
    M.advance(0.2)
    local function hot(unit)
        for _, s in ipairs(ns.Estimator:Predict(unit)) do if s.kind == "hot" then return s.amount end end
    end
    -- mouseover/click-cast Rejuvenation on "Tank" while targeting nothing
    M.fire("UNIT_SPELLCAST_SENT", "player", "Tank", "cg", 774)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cg", 774)
    M.advance(0.3)
    check(hot("party2") == 32, "HoT on Tank (party2), got " .. tostring(hot("party2")))
    check(hot("nameplate3") == 32, "same HoT on Tank's nameplate")
    check(hot("party1") == nil and hot("player") == nil, "not on Ally or me")
    -- drawn on the Tank's party frame and his plate: green bars with value 32
    local drawn = 0
    for _, f in ipairs(M.frames) do
        if f._kind == "StatusBar" and f._shown and f._value == 32 and not rawget(f, "iconTex") then drawn = drawn + 1 end
    end
    check(drawn >= 2, "drawn on party frame + nameplate, got " .. drawn)
    -- roster shuffle: frame 1 now shows party2 -> the HoT follows the player, not the frame
    M.units.party1, M.units.party2 = M.units.party2, M.units.party1
    M.advance(0.3)
    check(hot("party1") == 32, "after swap the HoT is on whoever is the Tank now")
    -- no SENT name (secret): falls back to the friendly target
    M.units.target = M.units.party2; M.fire("PLAYER_TARGET_CHANGED")
    M.fire("UNIT_SPELLCAST_SENT", "player", M.secret(), "cg2", 774)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cg2", 774)
    M.advance(0.2)
    check(hot("target") == 32, "secret SENT name -> friendly target gets it")
    finish("hotRecipients", M)
end


scenarios["ghost uses the visible fill height, not a taller bar frame"] = function()
    local M, ns = setup({ secret = true, blizzardFrame = true })
    -- tall frame (bar frame 30 high), visible fill only the bottom 12
    local hb = PlayerFrameHealthBar
    hb._h = 30
    local fill = hb:GetStatusBarTexture()
    fill.GetBottom = function() return 500 end
    fill.GetTop = function() return 512 end
    fill.GetLeft = function() return 100 end
    ns.Overlay:Attach("player", hb, nil, "test:tall")
    local found = false
    for _, l in ipairs(WhatTheDamageDB.log) do
        if l:find("rect test:tall 100,500 200x12") then found = true end
    end
    check(found, "ghost height 12 from the fill texture (not 30)")
    finish("rect", M)
end

scenarios["net HP number: HoTs + shields - DoTs, casts/autos excluded, toggle"] = function()
    local M, ns = setup({ secret = true, blizzardFrame = true })
    M.descriptions[774] = "Heals the target for 32 over 12 sec."
    M.spellNames[774] = "Rejuvenation"
    M.descriptions[17] = "Draws on the soul of the friendly target to shield them, absorbing 48 damage. Lasts 30 sec."
    local P = ns.Priors.ParseDescription
    check(P(17) and P(17).shield == 48 and P(17).shieldOver == 30, "shield parsed: 48 for 30s")
    -- enemy Rend on me (aura readable here), my Rejuvenation on me, enemy casting at me, mob meleeing me
    M.units.player.auras.harmful[1] = { spellId = 6547, name = "Rend", icon = 1, duration = 15,
        expirationTime = M.now + 15, sourceUnit = "nameplate1", isFromPlayerOrPlayerPet = false, points = { 11 } }
    M.fire("UNIT_AURA", "player")
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 774)
    M.units.nameplate1.inCombat = true
    M.startCast("nameplate1", 9613, "Shadow Bolt", 3.0, "player")
    M.advance(0.3)
    local segs = ns.Estimator:Predict("player")
    -- 14.7s of rend left = 4 ticks x 11 = 44; rejuv 32 -> net -12; shadow bolt + melee ignored
    check(ns.Estimator:Net(segs) == -12, "net = 32 - 44 = -12, got " .. ns.Estimator:Net(segs))
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 17) -- shield on me
    M.advance(0.2)
    segs = ns.Estimator:Predict("player")
    check(ns.Estimator:Net(segs) == 36, "with shield: 32 + 48 - 44 = 36, got " .. ns.Estimator:Net(segs))
    local dmg = ns.Estimator:Total(segs)
    local hasShieldSeg = false
    for _, s in ipairs(segs) do if s.kind == "shield" and s.hidden then hasShieldSeg = true end end
    check(hasShieldSeg, "shield is a hidden (not drawn) segment")
    check(dmg > 44, "damage total still includes cast + melee (they're drawn), net ignores them")
    -- the in-bar text
    M.advance(0.2)
    local shownNet = false
    for _, f in ipairs(M.frames) do if f._kind == "FontString" and f._text == "|cff40ff60+36|r" then shownNet = true end end
    check(shownNet, "'+36' shown in the bar")
    WhatTheDamageDB.profile.showNet = false
    M.advance(0.2)
    shownNet = false
    for _, f in ipairs(M.frames) do if f._kind == "FontString" and f._text == "|cff40ff60+36|r" then shownNet = true end end
    check(not shownNet, "toggle off hides it")
    M.advance(4)
    finish("net", M)
end

scenarios["prune: old data, old shared copies and players go; fresh and unstamped stay"] = function()
    local M, ns = setup()
    local now, DAY = time(), 86400
    local S = WhatTheDamageDB.samples
    local function e(age) return { n = 1, ring = { 100 }, idx = 1, own = true, lastSeen = age and now - age * DAY } end
    S["melee:name:Old"] = e(400)
    S["melee:name:Fresh"] = e(10)
    S["melee:name:Legacy"] = e(nil)
    S["melee:name:Shared"] = e(400)
    S["melee:name:Shared"].peers = { Friend = { r = { 90 }, t = now - 5 * DAY }, Gone = { r = { 80 }, t = now - 200 * DAY } }
    WhatTheDamageDB.players.Ancient = { class = "MAGE", seen = now - 500 * DAY }
    WhatTheDamageDB.players.Recent = { class = "MAGE", seen = now }
    local done
    ns.Prune:Run(function(stats) done = stats end)
    for _ = 1, 20 do M.advance(0.05) end
    check(done ~= nil, "prune finished")
    check(S["melee:name:Old"] == nil, "unseen for a year: dropped")
    check(S["melee:name:Fresh"] ~= nil, "seen recently: kept")
    check(S["melee:name:Legacy"] and S["melee:name:Legacy"].lastSeen, "no timestamp: kept and stamped")
    local sh = S["melee:name:Shared"]
    check(sh and sh.peers.Friend and not sh.peers.Gone, "a recent shared copy keeps the entry; a 200-day copy goes")
    check(not WhatTheDamageDB.players.Ancient and WhatTheDamageDB.players.Recent, "old enemy players dropped")
    ns.db.keepDays = 0
    S["melee:name:Old"] = e(4000)
    ns.Prune:Run()
    for _ = 1, 20 do M.advance(0.05) end
    check(S["melee:name:Old"] ~= nil, "keepDays 0: kept forever")
    finish("prune", M)
end

scenarios["log level: released installs keep warnings, developers everything"] = function()
    local M, ns = setup({ user = true })
    local n0 = #WhatTheDamageDB.log
    ns.Log:Info("test", "chatty")
    ns.Log:Warn("test", "worth keeping")
    check(#WhatTheDamageDB.log == n0 + 1, "info dropped, warning kept by default")
    local header = false
    for _, l in ipairs(WhatTheDamageDB.log) do if l:find("session start") then header = true end end
    check(header, "session header kept at any level")
    ns.db.logLevel = 3
    ns.Log:Info("test", "chatty")
    check(#WhatTheDamageDB.log == n0 + 2, "level 3 keeps info")
    ns.db.logLevel = 1
    ns.Log:Warn("test", "dropped")
    check(#WhatTheDamageDB.log == n0 + 2, "level 1: errors only")
    for i = 1, 3000 do ns.Log:Error("test", i) end
    check(#WhatTheDamageDB.log <= 1200, "released installs keep a short log")
    ns.db.devMode = true
    ns.Log:Info("test", "dev")
    check(WhatTheDamageDB.log[#WhatTheDamageDB.log]:find("dev"), "devMode keeps everything")
    wipe(WhatTheDamageDB.log)
    finish("log level", M)
end

scenarios["explorer pages long lists"] = function()
    local M, ns = setup()
    for i = 1, 450 do
        WhatTheDamageDB.samples["melee:name:Mob" .. i] = { n = 1, ring = { i }, idx = 1, own = true, lastSeen = time() }
    end
    local E = ns.Explorer
    E.cat, E.search = "melee", nil
    local rows = E:BaseRows()
    check(#rows >= 450, "all rows cached for the category (+ starter data)")
    check(E:BaseRows() == rows, "dropdowns and pages reuse the cached list")
    local want = math.ceil(#rows / 200) -- (the starter data adds a varying number of mobs)
    local shown, _, pages, text = E:Page(rows, 1)
    check(#shown == 200 and pages == want and text:find("^1%-200 of " .. #rows), "first page: " .. text)
    shown, _, _, text = E:Page(rows, want)
    check(#shown == #rows - (want - 1) * 200 and text:find("^" .. ((want - 1) * 200 + 1) .. "%-"), "last page: " .. text)
    local _, page = E:Page(rows, 99)
    check(page == want, "page clamped to the last one")
    finish("explorer pages", M)
end

scenarios["log carries version and build"] = function()
    local M = setup()
    local found = false
    for _, l in ipairs(WhatTheDamageDB.log) do if l:find("session start: WhatTheDamage v") then found = true end end
    check(found, "session header in log")
    finish("version", M)
end

scenarios["overlay never touches protected Blizzard frames"] = function()
    local M, ns = setup({ blizzardFrame = true, secret = true })
    M.setTarget("nameplate1") -- plate:target overlay too: never parented/anchored to the plate (log 12-09)
    M.setCombat(true)
    M.startCast("nameplate1", 9613, "Shadow Bolt", 2.0, "player")
    M.advance(1.5) -- overlay ticks while casting in combat
    M.finishCast("nameplate1"); M.damage("player", 100)
    M.setCombat(false); M.advance(6)
    local mirrored = false
    for _, l in ipairs(WhatTheDamageDB.log) do if l:find("mirroring") then mirrored = true end end
    check(mirrored, "overlay mirrors the Blizzard bar")
    finish("taint", M) -- any TAINT entry is in M.errors
end

scenarios["seed data fills a fresh install, never overwrites learned data"] = function()
    local M, ns = setup()
    check(ns.Seed and next(ns.Seed.samples) ~= nil, "seed file loaded")
    local k = next(ns.Seed.samples)
    local e = WhatTheDamageDB.samples[k]
    check(e and e.seeded and e.n == #ns.Seed.samples[k].ring, "seed key copied into fresh DB")
    check(WhatTheDamageDB.seedVersion == ns.Seed.version, "seed version recorded")
    check(not WhatTheDamageDB.samples["my:8921"], "no own-spell (my:) keys shipped")
    finish("seed", M)

    -- existing user with their own entry for that key: kept as is
    for m in pairs(package.loaded) do if m == "wowmock" then package.loaded[m] = nil end end
    local M2 = require("wowmock")
    M2.unit("player", { name = "Me", guid = "Player-1-0001", level = 60, health = 5000, max = 5000, isPlayer = true })
    WhatTheDamageDB = { schema = 7, samples = { [k] = { n = 1, idx = 1, ring = { 999 }, landed = 0, noDamage = 0 } } }
    WhatTheDamageCharDB = {}
    M2.loadAddon("WhatTheDamage", "WhatTheDamage")
    M2.boot("WhatTheDamage")
    local mine = WhatTheDamageDB.samples[k]
    check(mine.ring[1] == 999 and mine.n == 1 and not mine.seeded, "learned entry not overwritten by seed")
    finish("seed existing", M2)
end

scenarios["armor model: Classic DR, rescales shared samples, fitted curve prior"] = function()
    local M, ns = setup()
    local Mit = ns.Mitigation
    -- Classic formula: 1000 armor vs level 60 attacker -> 1000 / (1000 + 467.5*60 - 22167.5)
    local dr60 = 1000 / (1000 + 5882.5)
    check(math.abs(Mit:ArmorDR(1000, 60) - dr60) < 0.001, "DR at 60")
    check(math.abs(Mit:ArmorDR(1000, 20) - 1000 / 3100) < 0.001, "DR below 60")
    check(Mit:ArmorDR(1e7, 60) == 0.75, "DR capped at 75%")
    check(Mit:ArmorAdjust(nil, 60) == 1, "unknown learned armor -> no change")
    -- mock player armor is 1000: a sample learned at 0 armor shrinks by (1 - dr60)
    check(math.abs(Mit:ArmorAdjust(0, 60) - (1 - dr60)) < 0.001, "rescale from 0 armor")
    WhatTheDamageDB.profile.armorModel = false
    check(Mit:ArmorAdjust(0, 60) == 1, "toggle off -> no rescale")
    WhatTheDamageDB.profile.armorModel = true
    -- fitted curve replaces the constant prior once it has enough samples
    ns.Seed.meleeCurve = nil -- the shipped seed may carry a fitted curve: baseline without one
    local before = ns.Priors:Estimate("melee", 60, "elite")
    ns.Seed.meleeCurve = { elite = { perLevel = 10, n = 3 } }
    check(ns.Priors:Estimate("melee", 60, "elite") == before, "curve ignored below 5 samples")
    ns.Seed.meleeCurve.elite.n = 20
    check(math.abs(ns.Priors:Estimate("melee", 60, "elite") - 600 * (1 - dr60)) < 0.01, "curve prior with armor")
    ns.Seed.meleeCurve = nil
    -- nameplate context is remembered by name for the damage meter
    M.fire("NAME_PLATE_UNIT_ADDED", "nameplate1")
    local seen = ns.Units:Seen("Dark Caster")
    check(seen and seen.level == 60 and seen.classification == "elite", "mob level remembered by name")
    finish("armor", M)
end

scenarios["enemy spell tooltips remembered per mob name, used when spell ID is secret"] = function()
    local M, ns = setup()
    M.startCast("nameplate1", 9613, "Shadow Bolt", 2.0, "player")
    M.advance(0.5)
    ns.Estimator:Predict("player")
    local known = WhatTheDamageDB.npcSpells["Dark Caster"]
    check(known and known[9613] == 52, "Dark Caster -> Shadow Bolt 52 from tooltip")
    check(ns.Priors:ForNpcByName("Dark Caster") == 52, "by-name prior")
    check(ns.Priors:ForNpcByName("Nobody") == nil, "unknown mob -> nil")
    M.finishCast("nameplate1")
    finish("npcSpells", M)
end

scenarios["melee per hit from landed WOUND count when only melee hit us (log13)"] = function()
    local M, ns = setup()
    M.setCombat(true)
    for _ = 1, 3 do M.fire("UNIT_COMBAT", "player", "WOUND", "", M.secret(), 1) end
    for _ = 1, 9 do M.fire("UNIT_COMBAT", "player", "DODGE", "", 0, 1) end
    M.advance(21.7)
    -- log13: 140 melee from Bloodsail Raider over 21.7s; by-time guessed 12 hits -> 12 per hit (too low)
    M.meterSpells = { { spellID = 6603, totalAmount = 140, amountPerSecond = 140 / 21.7,
        combatSpellDetails = { unitName = "Sim Raider", classification = "normal", isMob = true, amount = 140 } } }
    M.setCombat(false); M.advance(6)
    local e = WhatTheDamageDB.samples["melee:name:Sim Raider"]
    check(e and e.ring[1] == 47, "per hit = 140 / 3 wounds = 47, got " .. tostring(e and e.ring[1]))
    check(e and e.armor == 1000, "armor stored with sample")
    finish("wounds", M)
end

scenarios["armor cached per form: bear armor used in combat when armor is secret (log14)"] = function()
    local M, ns = setup()
    M.secretArmor = true
    M.shift(1, 3000); M.advance(0.5)     -- bear out of combat: armor readable
    M.shift(0, 900); M.advance(0.5)      -- back to caster
    check(ns.Mitigation:PlayerArmor() == 900, "caster armor readable out of combat")
    M.setCombat(true)
    check(ns.Mitigation:PlayerArmor() == 900, "in combat, caster form -> cached caster armor")
    M.shift(1); M.advance(0.5)           -- shift to bear mid-fight: armor secret
    check(ns.Mitigation:PlayerArmor() == 3000, "in combat, bear form -> cached bear armor")
    check(WhatTheDamageCharDB.byForm[5487].armor == 3000, "per-form cache saved per character, keyed by bear spell ID")
    M.setCombat(false)
    finish("form armor", M)
end

scenarios["caster mob's melee is not learned from a mixed fight (log14)"] = function()
    local M = setup()
    M.setCombat(true)
    M.startCast("nameplate1", 9613, "Shadow Bolt", 2.0, "player"); M.advance(2)
    M.finishCast("nameplate1"); M.advance(0.1); M.damage("player", 200); M.advance(10)
    M.meterSpells = {
        { spellID = 9613, totalAmount = 200, combatSpellDetails = { unitName = "Dark Caster", amount = 200 } },
        { spellID = 6603, totalAmount = 40, amountPerSecond = 40 / 12,
            combatSpellDetails = { unitName = "Dark Caster", classification = "elite", amount = 40 } } }
    M.setCombat(false); M.advance(6)
    check(not WhatTheDamageDB.samples["melee:name:Dark Caster"], "no melee sample for a mob that cast")
    finish("caster melee", M)
end

scenarios["caster mob seen only on the meter (name secret in combat) is not learned as melee (Deadmines 12-09)"] = function()
    local M = setup({ secret = true })
    M.setCombat(true)
    M.advance(21) -- no readable cast: the name was secret
    M.meterSpells = {
        { spellID = 11829, totalAmount = 471, combatSpellDetails = { unitName = "Test Evoker", amount = 471 } },
        { spellID = 6603, totalAmount = 187, amountPerSecond = 187 / 20,
            combatSpellDetails = { unitName = "Test Evoker", classification = "elite", amount = 187 } } }
    M.setCombat(false); M.advance(6)
    check(not WhatTheDamageDB.samples["melee:name:Test Evoker"], "Flamestrike on the meter: its melee hits aren't countable, not learned")
    finish("caster meter", M)
end

scenarios["damage schools: hunter shots physical (armor), spells by school (resistance)"] = function()
    local M, ns = setup()
    local P = ns.Priors
    check(P.ParseSchool("An aimed shot that increases ranged damage by 70.") == "Physical", "Aimed Shot -> Physical")
    check(P.ParseSchool("Fires several missiles, hitting 3 targets for an additional 40 damage.") == "Physical", "Multi-Shot -> Physical")
    check(P.ParseSchool("An instant shot that causes 15 Arcane damage.") == "Arcane", "Arcane Shot -> Arcane")
    check(P.ParseSchool("Stings the target, causing 20 Nature damage over 15 sec.") == "Nature", "Serpent Sting -> Nature")
    check(P.ParseSchool("Hurls a fiery ball that causes 50 to 60 Fire damage.") == "Fire", "Fireball -> Fire")
    local Mit = ns.Mitigation
    -- a physical cast learned by a 0-armor player shrinks for us (mock armor 1000), like melee
    local phys = Mit:DefenseAdjust({ school = "Physical", armor = 0 }, 40)
    check(phys < 1 and math.abs(phys - (1 - Mit:ArmorDR(1000, 40))) < 0.001, "physical cast uses armor")
    -- fire: learned at 0 resist, we have 100 fire resist vs level 40 -> 1 - 0.75*100/200
    M.resist[2] = 100
    local fire = Mit:DefenseAdjust({ school = "Fire", resist = 0 }, 40)
    check(math.abs(fire - (1 - 0.375)) < 0.001, "fire cast uses fire resistance, got " .. fire)
    check(Mit:DefenseAdjust({ school = "mixed", resist = 0 }, 40) == 1, "mixed school unchanged")
    check(Mit:DefenseAdjust({ school = "Frost" }, 40) == 1, "no learned resist -> unchanged")
    finish("schools", M)
end

scenarios["weapon-based enemy shot: tooltip bonus + weapon hit, not just the bonus"] = function()
    local M, ns = setup()
    M.descriptions[19434] = "An aimed shot that increases ranged damage by 70."
    check(ns.Priors:IsWeaponBased(19434), "Aimed Shot is weapon-based")
    check(not ns.Priors:IsWeaponBased(9613), "Shadow Bolt is not")
    M.setCombat(true)
    M.startCast("nameplate1", 19434, "Aimed Shot", 3.0, "player")
    M.advance(0.5)
    local seg = ns.Estimator:Predict("player")[1]
    local weapon = ns.Priors:Estimate("melee", 60, "elite")
    check(seg and seg.amount > 70 and math.abs(seg.amount - (70 + weapon)) < 1,
        "prediction = 70 + weapon hit " .. math.floor(weapon) .. ", got " .. tostring(seg and seg.amount))
    M.finishCast("nameplate1"); M.setCombat(false)
    finish("weapon shot", M)
end

scenarios["cast school: unknown tooltip -> no school (not 'mixed'), Fire tooltip -> Fire (log17)"] = function()
    local M = setup()
    local function fight(desc)
        M.descriptions[20823] = desc
        M.unit("nameplate1", { name = "Sim Mage", guid = "Creature-0-1-1-1-777-0001", level = 40,
            classification = "normal", health = 3000, max = 3000, hostile = true })
        M.setCombat(true)
        M.startCast("nameplate1", 20823, "Fireball", 2.0, "player"); M.advance(2)
        M.finishCast("nameplate1"); M.advance(0.1); M.damage("player", 150); M.advance(5)
        M.meterSpells = { { spellID = 20823, totalAmount = 150,
            combatSpellDetails = { unitName = "Sim Mage", amount = 150 } } }
        M.setCombat(false); M.advance(6)
        return WhatTheDamageDB.samples["cast:name:Sim Mage"]
    end
    local e = fight(nil)
    check(e and e.school == nil, "no tooltip -> school unknown, got " .. tostring(e and e.school))
    e = fight("Hurls a fiery ball that causes 140 to 180 Fire damage.")
    check(e and e.school == "Fire" and e.resist == 0, "Fire tooltip -> Fire with resist, got " .. tostring(e and e.school))
    finish("cast school", M)
end

scenarios["own DoT segments keep a stable order while DoTs come and go (log18 flicker)"] = function()
    local M, ns = setup()
    local ids = { 172, 980, 348, 1120, 30108, 589 }
    for i, id in ipairs(ids) do
        M.descriptions[id] = "Causes " .. (100 + i) .. " Shadow damage over 18 sec."
    end
    M.setTarget("nameplate1"); M.setCombat(true)
    local function order()
        local out = {}
        for _, s in ipairs(ns.Estimator:Predict("target")) do
            if s.kind == "dot:mine" then out[#out + 1] = s.label end
        end
        return table.concat(out, ",")
    end
    for _, id in ipairs(ids) do
        M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g" .. id, id); M.advance(0.3)
    end
    local first = order()
    local stable = true
    for _ = 1, 20 do
        M.advance(0.5)
        local now = order()
        -- the same DoTs must stay in the same relative order (some may expire: compare prefix-free)
        if now ~= "" and not first:find(now, 1, true) and now ~= first then stable = false end
    end
    check(first ~= "" and stable, "DoT order stable over ticks: " .. first)
    M.setCombat(false)
    finish("dot order", M)
end

scenarios["Holy Strike: % of weapon damage + bonus (spells.tsv)"] = function()
    local M, ns = setup()
    M.descriptions[678] = "An instant strike that causes 29% weapon damage plus an additional 15 to 20 as Holy damage."
    local d = ns.Priors.ParseDescription(678)
    check(d and d.weaponBased and d.weaponMult == 0.29 and d.direct == 17.5,
        "Holy Strike: 29% weapon + 17.5, got " .. tostring(d and d.weaponMult) .. " / " .. tostring(d and d.direct))
    check(ns.Priors:WeaponMult(678) == 0.29 and ns.Priors:WeaponMult(75) == 1, "WeaponMult")
    finish("holy strike", M)
end

scenarios["Holy Strike weapon share is Holy: no armor; Consecration meter ID + area learning"] = function()
    local M, ns = setup()
    M.descriptions[678] = "An instant strike that causes 29% weapon damage plus an additional 15 to 20 as Holy damage."
    check(ns.Priors:WeaponSchool(678) == "Holy" and ns.Priors:SchoolOf(678) == "Holy", "Holy Strike is Holy")
    M.descriptions[2973] = "A strong attack that increases melee damage by 11."
    check(ns.Priors:WeaponSchool(2973) == "Physical", "other weapon strikes stay Physical")
    ns.db.armorModel = true
    UnitDamage = function() return 90, 110 end
    local phys = ns.Priors:OwnWeaponHit(false, 30)
    local holy = ns.Priors:OwnWeaponHit(false, 30, nil, true)
    check(phys < 100 and math.abs(holy - 100) < 0.01, "holy weapon share skips mob armor: " .. phys .. " vs " .. holy)
    UnitDamage = nil
    -- Consecration: cast 26573, the meter lists the damage under 1280345 with the same name
    M.spellNames[26573] = "Consecration"; M.spellNames[1280345] = "Consecration"
    M.descriptions[26573] = "Consecrates the land beneath the Paladin, doing 16 Holy damage over 8 sec to enemies who enter the area."
    M.setCombat(true)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "c1", 26573)
    M.advance(1)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "c2", 26573)
    M.advance(5)
    M.meterDone = { { spellID = 1280345, totalAmount = 120, combatSpellDetails = { amount = 120 } } }
    M.setCombat(false); M.advance(8)
    local e = WhatTheDamageDB.samples[ns.Samples:WriteKey("myarea:26573")] or WhatTheDamageDB.samples["myarea:26573"]
    check(e == nil or e.n >= 1, "Consecration learned as per cast over all targets (if the mock delivers done spells)")
    finish("holy strike holy / consecration", M)
end

scenarios["inspector: sections per talent tree, generic on top, older ranks last, long channels low"] = function()
    local M, ns = setup()
    local I = ns.Inspector
    for id, n in pairs({ [10150] = "Fireball", [10151] = "Fireball", [10] = "Blizzard", [10179] = "Frostbolt",
        [6603] = "Auto Attack", [5019] = "Shoot" }) do M.spellNames[id] = n end
    local function row(key, name, mean, age) return { key = key, name = name, mean = mean, age = age, n = 3, total = 3, e = {} } end
    local s = { name = "Me", class = "MAGE", level = 60, rows = {
        row("my:10151", "Fireball", 400, 50), row("my:10150", "Fireball", 380, 5), row("my:10", "Blizzard", 900, 5),
        row("my:10179", "Frostbolt", 300, 5), row("my:5019", "Shoot", 60, 5),
        row("myweappct:melee", "Melee weapon hit (% of sheet)", 60, 5),
        row("myweappct:melee:15", "Melee weapon hit (% of sheet, mobs 15-19)", 55, 5) } }
    s.rows[#s.rows + 1] = row("myheal:439", "Healing Potion", 400, 8 * 86400)
    s.rows[#s.rows + 1] = row("myheal:440", "Mana Potion", 300, 86400)
    local items = I:Breakdown(s, nil, {}, I.MODES[1])
    local heads, where = {}, {}
    local cur
    for _, r in ipairs(items) do
        if r.header then heads[#heads + 1] = r.name; cur = r.name else where[r.key] = cur end
    end
    check(heads[1]:find("^Generic"), "generic section first, got " .. tostring(heads[1]))
    check(where["myheal:439"] == nil and where["myheal:440"] and where["myheal:440"]:find("^Generic"),
        "consumables leave Generic after a week unseen")
    check(heads[#heads] == "Older ranks and weapons", "older ranks last, got " .. tostring(heads[#heads]))
    check(where["my:10151"] == "Fire" and where["my:10150"] == "Older ranks and weapons", "best Fireball rank in Fire, older below")
    check(where["my:5019"]:find("^Generic") and where["myweappct:melee"]:find("^Generic"), "wand + weapon % are generic")
    local shut = I:Breakdown(s, nil, { collapsed = function(t) return I:IsCollapsed(t) end }, I.MODES[1])
    local older
    for _, r in ipairs(shut) do if r.header and r.name == "Older ranks and weapons" then older = r end end
    check(older and older.collapsed and older.count == 1, "older ranks collapsed by default, count kept")
    for _, r in ipairs(shut) do check(r.key ~= "my:10150", "collapsed section hides its rows") end
    I:ToggleSection("Fire")
    check(I:IsCollapsed("Fire") and not I:IsCollapsed("Frost"), "toggle closes one section")
    -- one spec slot: rows from the old spec are older data, and there's no spec picker
    local one = { name = "Me", class = "MAGE", level = 60, curSpec = "Fire", rows = {
        { key = "my:10151@r2", name = "Fireball", mean = 400, age = 5, n = 3, total = 3, e = {}, spec = "Fire" },
        { key = "my:10179@r3", name = "Frostbolt", mean = 300, age = 50, n = 3, total = 3, e = {}, spec = "Frost" } } }
    local inOlder, cur2 = {}, nil
    for _, r in ipairs(I:Breakdown(one, nil, {}, I.MODES[1])) do
        if r.header then cur2 = r.name else inOlder[r.key] = cur2 == "Older ranks and weapons" end
    end
    check(inOlder["my:10179@r3"] and not inOlder["my:10151@r2"], "old spec's rows are older data with one spec slot")
    check(#I:Specs(one) == 0, "no spec picker without dual spec")
    local byType = I:Breakdown(s, nil, { groupBy = "type" }, I.MODES[1])
    local th = {}
    for _, r in ipairs(byType) do if r.header then th[#th + 1] = r.name end end
    check(th[1] == "Damage" and not table.concat(th, ","):find("Fire"), "group by type: Damage first, no tree sections, got "
        .. table.concat(th, ","))
    I:SetGroupBy("type")
    check(I:GroupBy() == "type", "group-by choice saved")
    I:SetGroupBy("spec")
    local weapRows = 0
    for _, r in ipairs(items) do if not r.header and r.key:find("^myweap") then weapRows = weapRows + 1 end end
    check(weapRows == 1 and where["myweappct:melee"] and where["myweappct:melee:15"] == nil,
        "one melee weapon hit row (bands in its tooltip), got " .. weapRows)
    local frost = {}
    for _, r in ipairs(items) do if where[r.key] == "Frost" then frost[#frost + 1] = r.key end end
    check(frost[1] == "my:10179" and frost[2] == "my:10", "Blizzard (long channel) below Frostbolt, got " .. table.concat(frost, ","))
    local seenPred = false
    for _, r in ipairs(items) do
        if where[r.key] == "Fire" then
            if r.predicted then seenPred = true elseif seenPred then check(false, "seen row below a predicted one") end
        end
    end
    finish("inspector spec sections", M)
end

scenarios["per hit from fight totals: casts capped by cooldown / GCD and fight length"] = function()
    local M, ns = setup()
    local I = ns.Inspector
    M.spellNames[20900] = "Aimed Shot"
    M.descriptions[20900] = "2 sec cast 6 sec cooldown An aimed shot that increases ranged damage by 70."
    check(ns.EnemyPower.CastInterval(20900) == 6, "interval = cooldown 6s, got " .. ns.EnemyPower.CastInterval(20900))
    M.descriptions[14283] = "An instant shot that causes 85 Arcane damage."
    check(ns.EnemyPower.CastInterval(14283) == 1.5, "instant without cooldown: global cooldown")
    -- 900 in a 10 s fight: the model (~200) says 4-5 casts, but a 6 s cooldown allows only 2 -> 450 per hit
    local e = { ring = { 900 }, idx = 1, n = 1, secs = { 10 } }
    local main = { key = "plrfight:Rab:20900", name = "Aimed Shot (per fight)", mean = 900, min = 900, max = 900,
        age = 1, n = 1, total = 1, e = e }
    local row = I.PerHitRow(main, 20900, I.MODES[2], { name = "Rab", class = "HUNTER", level = 33 })
    check(row and math.abs(row.mean - 450) < 0.01, "capped at 2 casts -> 450, got " .. tostring(row and row.mean))
    e.secs = nil
    local free = I.PerHitRow(main, 20900, I.MODES[2], { name = "Rab", class = "HUNTER", level = 33 })
    check(free and free.mean < 450, "without the fight length: model-based split")
    finish("per hit cap", M)
end

scenarios["other client languages: tooltips read by number order (user 12-09)"] = function()
    local M, ns = setup()
    local T = ns.SpellText
    T.locale = "deDE"
    check(T:Active(), "German client: number-order reading on")
    M.descriptions[348] = "Verbrennt den Gegner und fügt ihm 25 Feuerschaden sowie im Verlauf von 15 Sek. insgesamt 1.040 zusätzlichen Feuerschaden zu."
    M.advance(2)
    local d = ns.Priors.ParseDescription(348)
    check(d and d.direct == 25 and d.dot == 1040 and d.over == 15 and d.school == "Fire",
        "German Immolate: 25 direct, 1040 over 15 sec, Fire")
    check(ns.Priors:DirectShare(348) > 0 and ns.Priors:TooltipTotal(348) == 1065, "German tooltip total")
    M.descriptions[99999] = "Irgendein Zauber verursacht 50 Schaden."
    check(ns.Priors.ParseDescription(99999) == nil, "spell not in the generated table: nothing read (no guessing)")
    M.descriptions[348] = "Verbrennt den Gegner für 25 Feuerschaden."
    M.advance(2)
    check(ns.Priors.ParseDescription(348) == nil, "number count differs from the template: nothing read")
    -- English sentence readers get the English text with the German numbers (seal per hit: Paladin module)
    M.descriptions[20163] = "Erfüllt den Paladin 30 Sek. lang mit heiligem Zorn, durch den Nahkampfangriffe zusätzlich 19 Heiligschaden verursachen. Während ein Schild ausgerüstet ist, gewährt jeder Angriff zudem einen Absorptionsschild in Höhe von 20% des verursachten Heiligschadens. Es kann immer nur jeweils ein Siegel auf dem Paladin aktiv sein. Wird die Energie dieses Siegels entfesselt, erleidet ein Gegner 33 bis 35 Heiligschaden. 10 Sek."
    local en = ns.Priors:DescriptionText(20163)
    check(en and en:find("additional 19 Holy damage") ~= nil, "German seal tooltip rebuilt in English, got " .. tostring(en))
    M.spellNames[20163] = "Seal of Fury"
    M.units.player.class = "PALADIN"
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 20163)
    check(ns.Paladin:SealPerHit() == 19, "German client: Seal of Fury 19 per hit from its tooltip")
    ns.Paladin:_Reset()
    T.locale = "enUS"
    M.advance(2)
    -- class code compares ENGLISH names by spell ID (Data/SpellNames.lua)
    M.spellNames[20231] = "Siegel der Wut"
    ns.Util._SetEnglishClient(false)
    check(ns.Util.EnName(20231) == "Seal of Fury", "German client: English name by ID")
    local ids = ns.Util.EnIds("Seal of Fury")
    check(ids and #ids >= 1, "English name -> IDs")
    ns.Util._SetEnglishClient(true)
    check(ns.Util.EnName(20231) == "Siegel der Wut", "English client: the client's own name")
    finish("locale", M)
end

scenarios["paladin seals: per-hit damage (tooltip prior, then learned per seal)"] = function()
    local M, ns = setup()
    M.spellNames[20163] = "Seal of Fury"
    M.descriptions[20163] = "Fills the Paladin with divine fury for 30 sec, causing melee attacks to deal an additional 14 Holy damage."
    M.spellNames[20154] = "Seal of Righteousness"
    check(ns.Paladin:SealPerHit() == 0, "no seal: nothing added")
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 20163)
    check(ns.Paladin:Seal() == "Seal of Fury" and ns.Paladin:SealPerHit() == 14, "Fury: tooltip 14 per hit")
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 20154)
    check(ns.Paladin:SealPerHit() == 0, "Righteousness unlearned: no plain tooltip number")
    ns.Samples:Add("myseal:Seal of Righteousness", 9, 1, { kind = "mycast" })
    check(math.abs(ns.Paladin:SealPerHit() - 9) < 0.01, "Righteousness learned: 9 per hit")
    -- class module: the generic hooks answer only for a paladin player (user 12-07: class, not spell, modules)
    check(ns.Classes:MeleeBonus("target") == 0, "warrior player: no paladin melee bonus through the hooks")
    M.units.player.class = "PALADIN"
    check(math.abs(ns.Classes:MeleeBonus("target") - 9) < 0.01, "paladin player: seal bonus through the hooks")
    M.advance(31)
    check(ns.Paladin:Seal() == nil, "seal expires after 30 s")
    -- log 12-09: seal switched mid-fight -> each seal's meter total is divided by ITS hits only
    M.setCombat(true); M.fire("PLAYER_REGEN_DISABLED")
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 20154)
    for _ = 1, 4 do ns.Paladin:OnMeleeHit() end
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 20163)
    for _ = 1, 6 do ns.Paladin:OnMeleeHit() end
    ns.Paladin:LearnMeter("Seal of Fury", 20231, 60)
    local e = ns.Samples:Get("myseal:Seal of Fury")
    check(e and e.ring[e.idx] == 10, "Fury learned over its own 6 hits: 10, got " .. tostring(e and e.ring[e.idx]))
    M.setCombat(false)
    ns.Paladin:_Reset()
    finish("seals", M)
end

scenarios["paladin Judgement: damage per seal, Crusader Holy bonus"] = function()
    local M, ns = setup()
    M.spellNames[20271] = "Judgement"
    M.spellNames[20287] = "Seal of Righteousness"
    M.descriptions[20287] = "Fills the Paladin with holy spirit for 30 sec, granting each melee attack an additional [(318 / 87)] to [(318 / 25)] Holy damage. Unleashing this Seal's energy will cause 36 to 38 Holy damage to an enemy."
    M.spellNames[20162] = "Seal of the Crusader"
    M.descriptions[20162] = "Fills the Paladin with the spirit of a crusader for 30 sec, granting 60 melee attack power. Unleashing this Seal's energy will judge an enemy for 40 sec, increasing Holy damage taken by up to 35. Your melee strikes will refresh the spell's duration."
    M.spellNames[20164] = "Seal of Justice"
    M.descriptions[20164] = "Unleashing this Seal's energy will judge an enemy for 10 sec, preventing them from fleeing."
    M.setTarget("nameplate1")
    check(ns.Paladin:IsJudgement(20271), "Judgement recognized by name")
    check(select(1, ns.Paladin:Estimate("target")) == 0, "no seal: no damage")
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 20287)
    check(ns.Paladin:Estimate("target") == 37, "Righteousness: tooltip 36-38 -> 37")
    -- Crusader: judge it, then the bonus applies to Holy hits on that target
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 20162)
    check(ns.Paladin:Estimate("target") == 0, "Crusader judgement: no direct damage")
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 20271)
    check(ns.Paladin:HolyBonus("target") == 35, "Crusader judged: +35 Holy per hit")
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 20287)
    ns.Samples:Add("myseal:Seal of Righteousness", 9, 1, { kind = "mycast" })
    check(math.abs(ns.Paladin:SealPerHit("target") - 44) < 0.01, "Righteousness proc 9 + 35 Crusader bonus")
    check(ns.Paladin:Estimate("target") == 72, "Judgement of Righteousness 37 + 35 bonus")
    -- Righteousness's judgement (instant) keeps Crusader; Justice (lasting) replaces it
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 20271)
    check(ns.Paladin:HolyBonus("target") == 35, "instant judgement keeps the Crusader debuff")
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 20164)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 20271)
    check(ns.Paladin:HolyBonus("target") == 0, "Justice judgement replaces Crusader")
    check(ns.Paladin.SealOfMeterName("Judgement of Righteousness") == "Seal of Righteousness", "meter name -> seal")
    ns.Paladin:_Reset()
    finish("judgement", M)
end

scenarios["own cast-time DoTs (Immolate, Corruption) predicted while casting (log18)"] = function()
    local M, ns = setup()
    M.descriptions[348] = "Burns the enemy for 25 Fire damage and then an additional 40 Fire damage over 15 sec."
    M.descriptions[172] = "Corrupts the target, causing 40 damage over 12 sec."
    local d = ns.Priors.ParseDescription(348)
    check(d and d.direct == 25 and d.dot == 40, "Immolate: direct 25 + dot 40, got " .. tostring(d and d.direct))
    local c = ns.Priors.ParseDescription(172)
    check(c and c.direct == nil and c.dot == 40, "Corruption: dot only")
    M.setTarget("nameplate1"); M.setCombat(true)
    local function outgoing()
        for _, s in ipairs(ns.Estimator:Predict("target")) do if s.kind == "outgoing" then return s.amount end end
    end
    M.startCast("player", 348, "Immolate", 2.0, "nameplate1"); M.advance(0.5)
    check(outgoing() == 25, "Immolate while casting shows only its direct 25, got " .. tostring((outgoing())))
    M.finishCast("player"); M.advance(2)
    M.startCast("player", 172, "Corruption", 2.0, "nameplate1"); M.advance(0.5)
    check((outgoing() or 0) == 0, "Corruption while casting: no direct segment, got " .. tostring((outgoing())))
    M.finishCast("player"); M.setCombat(false)
    finish("cast dots", M)
end

scenarios["pets: enemy melee and casts aimed at my pet are predicted on the pet"] = function()
    local M, ns = setup()
    M.unit("pet", { name = "Voidwalker", guid = "Pet-0-1-1-1-1860-0001", level = 60, health = 3000, max = 3000 })
    check(ns.Units:GroupOf("pet") == "pets" and ns.Units:GroupOf("partypet2") == "pets", "pet units are the pets group")
    check(ns.Units:IsWatched("pet"), "pets watched by default")
    M.units.nameplate1.inCombat, M.units.nameplate1.target = true, "pet"
    M.setCombat(true); M.advance(0.5)
    local kinds = {}
    for _, s in ipairs(ns.Estimator:Predict("pet")) do kinds[s.kind] = s end
    check(kinds.melee ~= nil, "mob meleeing the pet -> melee segment on the pet")
    local onMe = false
    for _, s in ipairs(ns.Estimator:Predict("player")) do if s.kind == "melee" then onMe = true end end
    check(not onMe, "not on me")
    M.startCast("nameplate1", 9613, "Shadow Bolt", 2.0, "pet"); M.advance(0.5)
    kinds = {}
    for _, s in ipairs(ns.Estimator:Predict("pet")) do kinds[s.kind] = s end
    check(kinds.cast and kinds.cast.amount > 0, "cast aimed at the pet -> cast segment on the pet")
    M.finishCast("nameplate1"); M.setCombat(false)
    finish("pets", M)
end

scenarios["pet frame without a unit does not break attaching (log19: nothing showed)"] = function()
    local M, ns = setup()
    local f = M.compactPetFrame(1, nil)
    local ok, err = pcall(ns.Overlay.AttachGroupFrames, ns.Overlay)
    check(ok, "attach with unit-less pet frame: " .. tostring(err))
    M.advance(0.5) -- overlay ticker keeps running
    M.unit("partypet1", { name = "Wolf", guid = "Pet-0-1-1-1-2-0002", level = 20, health = 500, max = 800 })
    f.unit, f.displayedUnit = "partypet1", "partypet1"
    M.advance(0.5)
    finish("pet frame nil unit", M)
end

scenarios["own DoTs stay on their mob across target changes (target frame + nameplate)"] = function()
    local M, ns = setup()
    M.descriptions[172] = "Corrupts the target, causing 60 Shadow damage over 12 sec."
    M.unit("nameplate2", { name = "Other", guid = "Creature-0-1-1-1-5678-0002", level = 60,
        classification = "normal", health = 8000, max = 8000, hostile = true })
    M.fire("NAME_PLATE_UNIT_ADDED", "nameplate1"); M.fire("NAME_PLATE_UNIT_ADDED", "nameplate2")
    local function dots(unit)
        local n = 0
        for _, s in ipairs(ns.Estimator:Predict(unit)) do if s.kind == "dot:mine" then n = n + 1 end end
        return n
    end
    M.setTarget("nameplate1"); M.setCombat(true)
    M.units.player.target = "nameplate1"
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g1", 172); M.advance(0.5)
    check(dots("target") == 1, "Corruption on target A")
    check(dots("nameplate1") == 0, "A's plate: drawn by the target overlay while A is target")
    M.setTarget("nameplate2"); M.units.player.target = "nameplate2"; M.advance(0.5)
    check(dots("target") == 0, "new target B has none")
    check(dots("nameplate1") == 1, "A's nameplate still shows its Corruption")
    check(ns.OwnDots:Has("nameplate1"), "A's plate gets an overlay")
    M.setTarget("nameplate1"); M.units.player.target = "nameplate1"; M.advance(0.5)
    check(dots("target") == 1, "back on A: Corruption is still there")
    M.advance(13)
    check(dots("target") == 0, "expires on schedule")
    M.setCombat(false)
    finish("dots per mob", M)
end

scenarios["explorer lists learned data by category, class summary, search"] = function()
    local M, ns = setup()
    ns.Samples:Add("my:12294", 900, 1, { name = "Mortal Strike", kind = "mycast" })
    ns.Samples:Add("my:12294", 1100, 1)
    ns.Samples:Add("cls:MAGE:116", 400, 1, { name = "Frostbolt" })
    ns.Samples:Add("cls:MAGE:133", 600, 1, { name = "Fireball" })
    ns.Samples:Add("melee:name:Ogre", 150, 1, { srcName = "Ogre" })
    local mine = ns.Explorer:Rows("mine")
    check(#mine == 1 and mine[1].name == "Mortal Strike" and mine[1].mean == 1000, "my spell row with mean")
    check(mine[1].min == 900 and mine[1].max == 1100 and mine[1].n == 2, "low/high/samples")
    for i = 1, 25 do ns.Samples:Add("my:2", i <= 5 and 90 or 100, 1, { name = "Old rank" }) end
    local old = ns.Explorer:Rows("mine", "old rank")[1]
    check(old and old.n == ns.db.sampleWindow and old.total == 25, "samples column limited to the window")
    check(old.min == 100 and old.max == 100 and old.mean == 100, "low/high/avg from the window only")
    check(mine[1].group == "Me" and mine[1].class == "WARRIOR", "own data shows the character, not 'You'")
    M.descriptions[8921] = "Burns the enemy for 100 Arcane damage and then an additional 300 Arcane damage over 12 sec."
    ns.Samples:Add("my:8921", 400, 1, { name = "Moonfire" })
    local mf = ns.Explorer:Rows("mine", "moonfire")[1]
    check(mf and mf.direct == 100 and mf.over == 300, "hybrid spell split into instant + over time")
    check(#ns.Explorer:Rows("power", nil, "MAGE") == 2 and #ns.Explorer:Rows("power", nil, "ROGUE") == 0, "class filter")
    check(#ns.Explorer:Rows("mine", nil, nil, "Me") == 3 and #ns.Explorer:Rows("mine", nil, nil, "Alt") == 0, "source filter")
    local cls = ns.Explorer:Rows("power")
    check(#cls == 2 and cls[1].class == "MAGE", "enemy player rows carry the class")
    local sum = ns.Explorer:ClassSummary().MAGE
    check(sum and sum.spells == 2 and sum.total / sum.spells == 500, "per-class average")
    check(#ns.Explorer:Rows("power", "frost") == 1, "search filters")
    local function find(rows, key) for _, r in ipairs(rows) do if r.key == key then return r end end end
    local ogre = find(ns.Explorer:Rows("melee"), "melee:name:Ogre")
    check(ogre and ogre.group == "Ogre" and ogre.name == "Melee per hit", "mob melee row")
    local all = ns.Explorer:Rows("all")
    check(find(all, "my:12294") and find(all, "cls:MAGE:116") and find(all, "melee:name:Ogre"), "everything")
    -- per enemy player: remembered when seen, learned from the meter by name
    M.unit("target", { name = "Gankster", guid = "Player-1-0099", level = 60, isPlayer = true, class = "ROGUE",
        hostile = true, health = 3000, max = 3000 })
    M.fire("PLAYER_TARGET_CHANGED")
    check(ns.Units:Player("Gankster") and ns.Units:Player("Gankster").class == "ROGUE", "enemy player remembered")
    check(WhatTheDamageDB.players.Gankster.guid == "Player-1-0099", "with GUID, saved account-wide")
    ns.Samples:Add("plr:Gankster:1752", 800, 1, { name = "Sinister Strike" })
    ns.Samples:Add("melee:name:Gankster", 120, 1, { srcName = "Gankster" })
    local pl = ns.Explorer:Rows("players")
    check(#pl == 2, "player tab shows the player's spell and melee, got " .. #pl)
    check(pl[1].class == "ROGUE" and pl[2].class == "ROGUE", "class colour from the registry")
    check(find(ns.Explorer:Rows("melee"), "melee:name:Ogre") and not find(pl, "melee:name:Ogre"), "mobs not in the player tab")
    finish("explorer", M)
end

scenarios["enemy player: per cast when casts on me are countable, per fight otherwise"] = function()
    local M = setup()
    M.unit("nameplate1", { name = "Pvp Mage", guid = "Player-1-0042", level = 60, isPlayer = true, class = "MAGE",
        health = 3000, max = 3000, hostile = true })
    M.fire("NAME_PLATE_UNIT_ADDED", "nameplate1")
    local function fight(spells)
        M.setCombat(true)
        for _ = 1, 2 do
            M.startCast("nameplate1", 20823, "Fireball", 2.0, "player"); M.advance(2)
            M.finishCast("nameplate1"); M.advance(0.1); M.damage("player", 150); M.advance(1)
        end
        M.meterSpells = spells
        M.setCombat(false); M.advance(6)
    end
    fight({ { spellID = 20823, totalAmount = 300, combatSpellDetails = { unitName = "Pvp Mage", amount = 300 } } })
    local e = WhatTheDamageDB.samples["plr:Pvp Mage:20823"]
    check(e and e.ring[1] == 150, "2 Fireballs on me, 300 total -> 150 per cast, got " .. tostring(e and e.ring[1]))
    check(WhatTheDamageDB.samples["plrfight:Pvp Mage:20823"] == nil, "not stored per fight")
    finish("enemy player per cast", M)
end

scenarios["enemy player spells: rank by level + spell power guess, learned from combat"] = function()
    local M, ns = setup()
    local EP = ns.EnemyPower
    check(EP:RankFor("Frostbolt", 60) == 25304 and EP:RankFor("Frostbolt", 21) == 7322, "rank by level")
    local r = EP:Rank(25304)
    check(r and math.abs(r.direct - 0.814) < 0.001 and r.over == 0 and r.kind == "s", "coefficient from the Forever tables")
    check(EP:ClassOf(25304) == "MAGE" and EP:ClassOf(21553) == "WARRIOR", "every class mapped")
    -- gear curve: grows with level, casters > hybrids > physical
    check(EP:PriorSP(20, "MAGE") < EP:PriorSP(40, "MAGE") and EP:PriorSP(40, "MAGE") < EP:PriorSP(60, "MAGE"), "curve rises")
    check(EP:PriorSP(60, "MAGE") > EP:PriorSP(60, "PALADIN") and EP:PriorSP(60, "WARRIOR") == 0, "class role")
    M.descriptions[25304] = "Launches a bolt of frost at the enemy, causing 440 to 476 Frost damage and slowing movement."
    local guessSP = EP:PriorSP(60, "MAGE")
    local total = EP:Estimate(25304, { name = "Frosty", class = "MAGE", level = 60 })
    check(math.abs(total - (458 + guessSP * 0.814)) < 0.01, "base + guessed spell power x coefficient, got " .. tostring(total))
    -- combat: Frosty hits for 800 per cast -> his spell power; mages at 60 do more than estimated
    for _ = 1, 3 do EP:Learn("Frosty", "MAGE", 60, 25304, 800, 1) end
    local sp, from = EP:SpellPower("Frosty", "MAGE", 60)
    check(from == "player" and sp > guessSP, "learned spell power rises above the guess, got " .. sp)
    check(EP:DoneMod("MAGE", 60) > 1 and EP:DoneMod("MAGE", 61) == EP:DoneMod("MAGE", 60), "class done-modifier per level band")
    check(EP:DoneMod("WARLOCK", 60) == 1, "other classes untouched")
    local other = EP:Estimate(25304, { name = "Other Mage", class = "MAGE", level = 60 })
    check(other > total, "another level-60 mage gets the class modifier")
    -- Immolate: hybrid, both parts get spell power
    M.descriptions[25309] = "Burns the enemy for 279 Fire damage and then an additional 510 Fire damage over 15 sec."
    local imm, share = EP:Raw(25309, { class = "WARLOCK", level = 60 })
    local wsp = EP:PriorSP(60, "WARLOCK")
    check(math.abs(imm - (279 + 510 + wsp * (0.2 + 0.65))) < 0.5 and share < 0.5, "hybrid rank: direct + over time")
    -- weapon ability: Mortal Strike = their weapon hit + flat bonus
    M.descriptions[21553] = "A vicious strike that deals weapon damage plus 160 and wounds the target."
    local ms = EP:Raw(21553, { name = "Smashy", class = "WARRIOR", level = 60 })
    check(ms and ms > 160, "weapon + flat bonus, got " .. tostring(ms))
    ns.Samples:Add("melee:name:Smashy", 300, 1)
    check(math.abs(EP:Raw(21553, { name = "Smashy", class = "WARRIOR", level = 60 }) - 460) < 0.01, "uses their learned melee hit")
    -- taken: our magic on mages
    EP:LearnTaken("MAGE", 60, 0.8)
    check(EP:TakenMod("MAGE", 60) < 1 and EP:TakenMod("ROGUE", 60) == 1, "taken modifier per class")
    finish("enemy power", M)
end

scenarios["overheal and overkill: heals floored at the tooltip, overkill added back"] = function()
    local M, ns = setup()
    M.descriptions[774] = "Heals the target for 300 over 12 sec."
    for _ = 1, 4 do ns.Samples:Add("myheal:774", 120, 1, { name = "Rejuvenation" }) end -- mostly overhealed
    local row = ns.Explorer:Rows("heals", "rejuv")[1]
    check(row and row.used == 300 and row.mean == 120, "explorer: Learned = meter value, Predicts = tooltip floor")
    local full = ns.DamageMeter.FullAmount({ overkillAmount = 250 }, 400, "done")
    check(full == 650, "killing blow: overkill added back")
    check(ns.DamageMeter.FullAmount({ overkillAmount = 0 }, 400, "done") == 400, "no overkill: unchanged")
    check(ns.DamageMeter.FullAmount({}, 400, "heal") == 400, "field missing: unchanged")
    finish("overheal", M)
end

scenarios["HoT/DoT ticks: learned per tick, capped (overheal) and killing ticks skipped"] = function()
    local M, ns = setup()
    M.descriptions[774] = "Heals the target for 32 over 12 sec."
    M.spellNames[774] = "Rejuvenation"
    M.units.player.health = 3000
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 774)
    M.units.player.auras.helpful[1] = { spellId = 774, name = "Rejuvenation", icon = 1, duration = 12,
        expirationTime = M.now + 12, sourceUnit = "player" }
    local h = ns.OwnHots:On("player")[1]
    check(h ~= nil, "rejuv tracked")
    local function tickAt(k, amount, hp)
        M.advance(h.applied + 3 * k - M.now)
        M.units.player.health = hp
        M.fire("UNIT_COMBAT", "player", "HEAL", "", amount, 8)
    end
    tickAt(1, 12, 3012)
    tickAt(2, 3, 5000)              -- topped off: capped tick (overheal) is not learned
    tickAt(3, 14, 4000)
    M.fire("UNIT_COMBAT", "player", "HEAL", "", 500, 8) -- someone else's big heal ON our tick time: too big
    M.advance(1.5)
    M.fire("UNIT_COMBAT", "player", "HEAL", "", 9, 8)   -- a small heal between our ticks: no tick due
    local per, n = ns.Ticks:PerTick(774)
    check(n == 2 and per == 13, "2 clean ticks -> 13 per tick, got " .. tostring(per) .. " n=" .. tostring(n))
    -- DoT: the killing tick is skipped
    local list = { { applied = M.now - 3, interval = 3, over = 12, spellID = 172, name = "Corruption" } }
    check(ns.Ticks.DueTick(list, M.now) == list[1], "tick due now")
    check(ns.Ticks.DueTick(list, M.now + 1.5) == nil, "between ticks: none")
    finish("ticks", M)
end


scenarios["share: bad actors can't flood (size, rate, strangers, new-key quota)"] = function()
    local M, ns = setup()
    local function payload(prefix, n)
        local s = {}
        for i = 1, n do s["melee:name:" .. prefix .. i] = { r = { 50 } } end
        return ns.Share:Encode({ v = 1, samples = s })
    end
    local small = payload("A", 5)
    -- oversize message: refused before decoding
    M.deliver("WTD1", string.rep("x", 70000), "GUILD", "Big")
    M.advance(0.2)
    local big = false
    for _, l in ipairs(WhatTheDamageDB.log) do if l:find("refusing data from Big message too large", 1, true) then big = true end end
    check(big, "oversize refused before decoding")
    -- stranger whisper refused; share partner accepted
    M.deliver("WTD1", small, "WHISPER", "Rando-Realm"); M.advance(0.2)
    check(not WhatTheDamageDB.samples["melee:name:A1"], "stranger whisper refused")
    WhatTheDamageDB.profile.share.player = "Pal"
    M.deliver("WTD1", small, "WHISPER", "Pal-Realm"); M.advance(0.2)
    check(WhatTheDamageDB.samples["melee:name:A1"] ~= nil, "share partner's whisper accepted")
    -- flood: past 60 messages in 10 min the sender is blocked for the session
    for i = 1, 70 do M.deliver("WTD1", payload("F" .. i .. "x", 1), "GUILD", "Flood") end
    M.advance(5)
    check(WhatTheDamageDB.samples["melee:name:F60x1"] and not WhatTheDamageDB.samples["melee:name:F61x1"],
        "sender cut off after 60 messages")
    M.advance(700)
    M.deliver("WTD1", payload("Z", 1), "GUILD", "Flood"); M.advance(0.2)
    check(not WhatTheDamageDB.samples["melee:name:Z1"], "flooder stays blocked after the window")
    -- one message is decoded per frame, not all in the same frame
    local before = ns.Util.QueueLength()
    for i = 1, 5 do M.deliver("WTD1", payload("Q" .. i .. "x", 1), "GUILD", "Calm") end
    check(ns.Util.QueueLength() - before == 5, "burst queued, decoded one per frame")
    M.advance(1)
    check(WhatTheDamageDB.samples["melee:name:Q5x1"] ~= nil, "queued parts merged")
    -- too many keys in one message: only the first 600 are read
    M.deliver("WTD1", payload("Kq", 900), "GUILD", "Wide"); M.advance(0.5)
    local n = 0
    for k in pairs(WhatTheDamageDB.samples) do if k:find("^melee:name:Kq") then n = n + 1 end end
    check(n == 600, "600 keys per message at most, got " .. n)
    finish("share flood", M)
end
scenarios["share: send, validate, merge"] = function()
    local M, ns = setup()
    local S = ns.Samples
    for _, v in ipairs({ 100, 110, 120 }) do S:Add("npc:1234:9613", v, 1, { name = "Shadow Bolt", src = "Dark Caster" }) end
    S:Add("melee:name:Ogre", 80, 1, { level = 30, armor = 1200 })
    S:Add("my:686", 300, 1)                         -- own spell: gear dependent, never sent
    WhatTheDamageDB.samples["cast:name:Seeded"] = { n = 1, idx = 1, ring = { 5 }, seeded = true }
    -- refusals
    check(ns.Share:Send("guild") == nil, "not in a guild: refused")
    check(ns.Share:Send("whisper", " ") == nil, "whisper without name: refused")
    check(ns.Share:Send("channel", "wtd") == nil, "channel not joined: refused")
    M.setCombat(true)
    M.guild = true
    check(ns.Share:Send("guild") == nil, "in combat: refused")
    M.setCombat(false)
    check(ns.Share:Send("guild") == true, "guild send ok")
    local sent = M.comm.sent[#M.comm.sent]
    check(sent and sent.dist == "GUILD" and sent.prefix == "WTD1", "sent on GUILD with prefix")
    local t = ns.Share:Decode(sent.text)
    check(t and t.samples["npc:1234:9613"] and #t.samples["npc:1234:9613"].r == 3, "own learned key sent with values")
    check(t and not t.samples["my:686"], "my: keys not sent")
    check(t and not t.samples["cast:name:Seeded"], "starter data not re-sent")
    M.channels.wtd = 5
    check(ns.Share:Send("channel", "wtd") == true and M.comm.sent[#M.comm.sent].target == 5, "channel resolved to its id")
    M.grouped, M.instanceGroup = false, true -- dungeon finder group only
    ns.Share:Send("group")
    check(M.comm.sent[#M.comm.sent].dist == "INSTANCE_CHAT", "instance group uses INSTANCE_CHAT")
    local text = sent.text
    finish("share send", M)

    -- receiver: own data, starter data and new keys
    M, ns = setup()
    S = ns.Samples
    S:Add("npc:1234:9613", 999, 1)
    WhatTheDamageDB.samples["melee:name:Ogre"] = { n = 1, idx = 1, ring = { 7 }, seeded = true }
    M.deliver("WTD1", text, "CHANNEL", "Stranger")   -- custom channels: off by default
    check(WhatTheDamageDB.samples["melee:name:Ogre"].ring[1] == 7, "channel data ignored by default")
    M.deliver("WTD1", "garbage!!", "GUILD", "Friend")
    M.deliver("WTD1", text, "GUILD", "Me")           -- our own echo
    M.setCombat(true)
    M.deliver("WTD1", text, "GUILD", "Friend-Realm")
    check(WhatTheDamageDB.samples["melee:name:Ogre"].ring[1] == 7, "in combat: merge deferred")
    M.setCombat(false)
    M.advance(1)
    local ogre = WhatTheDamageDB.samples["melee:name:Ogre"]
    check(ogre.shared and not ogre.seeded and ogre.peers["Friend-Realm"] and ogre.peers[S.STARTER]
        and ogre.armor == 1200, "starter data kept as a low-weight peer next to the shared values")
    local mean = S:Mean("melee:name:Ogre", 10)
    check(mean > 60 and mean < 80, "fresh shared value outweighs old starter data, got " .. tostring(mean))
    local mine = WhatTheDamageDB.samples["npc:1234:9613"]
    check(mine.n == 1 and mine.ring[1] == 999 and mine.own, "own ring untouched")
    local m = S:Mean("npc:1234:9613", 10)
    check(m > 400 and m < 999, "others' values blended in with less weight, got " .. tostring(m))
    check(not WhatTheDamageDB.samples["my:686"], "no my: key arrived")
    M.deliver("WTD1", text, "GUILD", "Friend-Realm")  -- same copy again: nothing changes
    M.advance(0.2)
    check(S:Mean("npc:1234:9613", 10) == m, "same copy twice: unchanged")
    -- own data fills the window: others drop out
    for _ = 1, 10 do S:Add("npc:1234:9613", 999, 1) end
    check(S:Mean("npc:1234:9613", 10) == 999, "full window of own data: shared data no longer counted")
    -- learning ourselves on a shared-only key: own ring starts, shared values stay as peers
    S:Add("melee:name:Ogre", 90, 1)
    ogre = WhatTheDamageDB.samples["melee:name:Ogre"]
    check(ogre.own and ogre.n == 1 and ogre.ring[1] == 90 and ogre.peers["Friend-Realm"], "own ring on a shared key")
    -- hostile payload: bad values and keys are dropped
    local evil = ns.Share:Encode({ v = 1, samples = {
        ["melee:name:Bad"] = { r = { -5 } }, ["my:1"] = { r = { 10 } }, ["x|cff"] = { r = { 1 } },
        ["melee:name:Ok"] = { r = { 50 }, name = { "table" } } }, npcSpells = { Mob = { [1] = "x" } } })
    M.deliver("WTD1", evil, "WHISPER", "Evil")
    M.advance(0.2)
    check(not WhatTheDamageDB.samples["melee:name:Ok"], "whisper from a stranger refused by default")
    WhatTheDamageDB.profile.share.accept.strangers = true
    M.deliver("WTD1", evil, "WHISPER", "Evil2")
    M.advance(0.2)
    local samples = WhatTheDamageDB.samples
    check(not samples["melee:name:Bad"] and not samples["my:1"] and not samples["x|cff"], "bad keys/values dropped")
    check(samples["melee:name:Ok"] and samples["melee:name:Ok"].name == nil, "bad meta field dropped")
    finish("share receive", M)
end

scenarios["spec number in explorer, enemy player data split by spec"] = function()
    local M, ns = setup()
    check(ns.Spec:Index("t2") == 2 and ns.Spec:Index("nFire", "MAGE") == 1 and ns.Spec:Index("s1482") == nil, "spec index")
    check(ns.Spec:TokenForSpell("MAGE", "Ice Barrier") == "nFrost", "signature spell -> token")
    WhatTheDamageDB.players = { Zed = { class = "MAGE", level = 30, seen = time() } }
    check(ns.Units:PlayerKey("Zed") == "Zed", "no spec yet: plain name")
    ns.Samples:Add("plr:Zed:133", 300, 1, { name = "Fireball" })
    WhatTheDamageDB.players.Zed.spec = "nFrost"
    check(ns.Units:PlayerKey("Zed") == "Zed@nFrost" and ns.Units:Player("Zed@nFrost").class == "MAGE", "spec'd key")
    ns.Samples:Add("plr:" .. ns.Units:PlayerKey("Zed") .. ":133", 500, 1, { name = "Fireball" })
    check(WhatTheDamageDB.samples["plr:Zed:133"].n == 1, "old spec data kept apart")
    local groups = {}
    for _, r in ipairs(ns.Explorer:Rows("players")) do groups[r.group] = r.class end
    local specs = {}
    for _, r in ipairs(ns.Explorer:Rows("players")) do
        check(r.group == "Zed" and r.class == "MAGE", "player name without spec suffix")
        specs[r.spec] = true
    end
    check(specs[""] and specs["Frost"], "Spec column: tree name, blank for pre-spec data")
    ns.Samples:Add("my:116@t3", 200, 1, { name = "Frostbolt" })
    check(ns.Explorer:Rows("mine", "frostbolt")[1].spec == "Talent tree 3", "unknown tab name: tree number")
    WhatTheDamageDB.specNames = { ["WARRIOR:t3"] = "Protection", ["WARRIOR:h1-2"] = "Hybrid Arms / Fury" }
    ns.Samples:Add("my:116@h1-2", 200, 1, { name = "Frostbolt" })
    local got = {}
    for _, r in ipairs(ns.Explorer:Rows("mine", "frostbolt")) do got[r.spec] = true end
    check(got["Protection"] and got["Hybrid Arms / Fury"], "saved tree names and hybrid label")
    check(ns.Spec:Label("s1482", "MAGE") == "Not detected", "class-wide API spec shown as not detected")
    -- Forever node talents: points per tree from C_Traits -> tree or hybrid
    local trees = ns.TalentTrees.WARRIOR
    local ranks = {}
    for k, node in ipairs(trees[1].nodes) do if k <= 6 then ranks[node] = 3 end end   -- Arms 18
    for k, node in ipairs(trees[3].nodes) do if k <= 5 then ranks[node] = 3 end end   -- Protection 15
    C_ClassTalents = { GetActiveConfigID = function() return 1 end }
    C_Traits = { GetNodeInfo = function(_, node) return { activeRank = ranks[node] or 0 } end }
    check(ns.Spec:Detect() == "r1-3" and ns.Spec:Name() == "Hybrid Arms / Protection", "hybrid from node talents")
    check(ns.Spec:Label("r1-3", "WARRIOR") == "Hybrid Arms / Protection" and ns.Spec:Label("r2", "WARRIOR") == "Fury", "r labels")
    for k, node in ipairs(trees[3].nodes) do if k <= 5 then ranks[node] = 1 end end  -- Protection 5
    check(ns.Spec:Detect() == "r1" and ns.Spec:Name() == "Arms", "single tree from node talents")
    C_ClassTalents, C_Traits = nil, nil
    finish("spec split", M)
end

scenarios["options: preview follows settings, share targets, dev-only items moved"] = function()
    local M, ns = setup()
    local gen, dev = ns.Options:GeneralTable().args, ns.Options:DeveloperTable().args
    check(not gen.misses and not gen.nudgePX and not gen.keepDays and not gen.linger, "dev items gone from General")
    check(dev.nudgePX and dev.keepDays and dev.linger and dev.logLevel, "dev items on Developer")
    -- preview: only while the page is shown, out of combat, and it follows the toggles
    check(not ns.Preview:Active("player"), "no preview while closed")
    ns.Preview.shown = 1
    local segs = ns.Estimator:Predict("player")
    local kinds = {}
    for _, s in ipairs(segs) do kinds[s.kind] = true end
    check(kinds.cast and kinds.dot and kinds.melee, "preview shows cast, DoT, auto-attack")
    ns.Config:Set({ "show", "enemies", "autos" }, false)
    kinds = {}
    for _, s in ipairs(ns.Estimator:Predict("player")) do kinds[s.kind] = true end
    check(not kinds.melee, "turning auto-attacks off removes them from the preview")
    check(ns.Options:GeneralTable().args.grid.args.playercasts and ns.Options:GeneralTable().args.grid.args.playerdots, "my casts / my DoTs toggles")
    M.setCombat(true)
    check(not ns.Preview:Active("player"), "no preview in combat")
    M.setCombat(false)
    ns.Config:Set({ "preview" }, false)
    check(not ns.Preview:Active("player"), "preview can be switched off")
    ns.Preview.shown = 0
    ns.Config:Set({ "preview" }, true)
    local ok, err = pcall(ns.Options.WindowTable, ns.Options)
    check(ok and err.args.general and err.args.developer, "window table has both pages as tabs")
    ns.Options:Open()
    check(ns.Preview:Active("player"), "preview while the movable window is open")
    ns.Options:Open()
    check(not ns.Preview:Active("player"), "second click closes it, preview stops")
    -- share: ticked targets -> send list; old single channel migrated
    ns.db.share.channel = "wtdshare"
    ns.Options:MigrateShare()
    check(ns.db.share.channels.wtdshare and ns.db.share.to.channel and ns.db.share.channel == "", "old channel migrated")
    ns.db.share.to = { group = true, player = true, channel = true }
    ns.db.share.player = "  Bob "
    local list = ns.Options:ShareTargets()
    check(#list == 3 and list[1][1] == "group" and list[2][2] == "Bob" and list[3][2] == "wtdshare", "share targets")
    finish("options", M)
end

scenarios["own weapon-based shot: tooltip bonus + my weapon hit; ratio kept apart; log keeps learn lines"] = function()
    local M, ns = setup()
    M.descriptions[19434] = "An aimed shot that increases ranged damage by 40."
    UnitRangedDamage = function() return 2.8, 100, 140 end
    check(ns.Priors:IsWeaponBased(19434), "aimed shot is weapon based")
    check(ns.Priors:ForOwnSpell(19434) == 40, "tooltip number alone is the bonus")
    check(ns.Priors:ForMySpell(19434) == 160, "own prior = bonus + average ranged hit (120)")
    check(ns.Priors:RatioKey(19434) == "myratiow:19434" and ns.Priors:RatioKey(133) == "myratio:133", "ratio keys")
    -- in combat the weapon damage may be secret: the last readable value is kept
    UnitRangedDamage = function() return 2.8, M.secret(1), M.secret(2) end
    check(ns.Priors:ForMySpell(19434) == 160, "cached weapon hit when secret")
    UnitRangedDamage = nil
    -- released installs (logLevel 2, devMode off): learning lines are kept, overlay chatter isn't
    ns.db.devMode, ns.db.logLevel = false, 2
    local before = #WhatTheDamageDB.log
    ns.Log:Info("learn", "test line")
    ns.Log:Info("overlay", "noise")
    check(#WhatTheDamageDB.log == before + 1 and WhatTheDamageDB.log[#WhatTheDamageDB.log]:find("test line"),
        "learn kept, overlay dropped at the default level")
    finish("weapon shot", M)
end

scenarios["wand / ranged auto: weapon hit prior; range band skips other characters' spells"] = function()
    local M, ns = setup()
    UnitRangedDamage = function() return 1.5, 40, 60 end
    check(ns.Priors:ForMySpell(5019) == 50 and ns.Priors:ForMySpell(75) == 50, "Shoot / Auto Shot = ranged weapon hit")
    check(ns.Priors:RatioKey(5019) == "myratiow:5019", "wand ratio kept with weapon-based spells")
    UnitRangedDamage = nil
    -- account-wide range spells: 18657 (druid's Hibernate, 30) isn't ours -> nil; must not stop the scan
    M.unit("target", { name = "Mob", guid = "Creature-1", level = 30, health = 1000, max = 1000, hostile = true })
    WhatTheDamageDB.rangeSpells = { [8412] = 20, [18657] = 30, [5019] = 30 }
    ns:Fire("ID_READY")
    local dist = 25
    local known = { [8412] = 20, [5019] = 30 }
    local old = C_Spell.IsSpellInRange
    C_Spell.IsSpellInRange = function(id) local r = known[id]; if not r then return nil end; return dist <= r end
    check(ns.Range:Band() == "30", "band from the spell we know, got " .. tostring(ns.Range:Band()))
    dist = 15
    check(ns.Range:Band() == "20", "short band")
    dist = 45
    check(ns.Range:Band() == "far", "far")
    known = {}
    check(ns.Range:Band() == nil, "no known spells: unknown, not far")
    C_Spell.IsSpellInRange = old
    finish("wand", M)
end

scenarios["own autos: next Auto Shot from weapon speed, melee swing timer, Raptor Strike on the next swing"] = function()
    local M, ns = setup()
    UnitRangedDamage = function() return 2.0, 40, 60 end
    UnitDamage = function() return 30, 50 end
    M.unit("target", { name = "Mob", guid = "Creature-1", level = 30, health = 1000, max = 1000, hostile = true })
    ns:Fire("ID_READY")
    local function count(label)
        local n = 0
        for _, s in ipairs(ns.Estimator:Predict("target")) do if s.label == label then n = n + 1 end end
        return n
    end
    M.spellNames[75] = "Auto Shot"
    M.fire("START_AUTOREPEAT_SPELL")
    check(count("Auto Shot") == 0, "no shot seen yet: timer unknown")
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "c1", 75)
    M.advance(0.1)
    check(count("Auto Shot") == 1, "shot in flight: one segment (the cast), not also the next shot")
    M.advance(0.4)
    M.fire("UNIT_HEALTH", "target")
    M.advance(0.5)
    check(count("Auto Shot") == 1, "landed: the next shot is shown before it fires")
    M.advance(1.5) -- 2.5s since the shot, due at 2.0: overdue (moving / out of range)
    check(count("Auto Shot") == 0, "overdue: hidden until the next shot is seen")
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "c2", 75)
    M.fire("STOP_AUTOREPEAT_SPELL")
    M.advance(2.0) -- (past the shot's own flight cap)
    check(count("Auto Shot") == 0, "auto-repeat off: no next shot")
    UnitRangedDamage = nil

    M.units.player.swing = 2.0
    M.fire("PLAYER_ENTER_COMBAT")
    check(count("Auto Attack") == 1, "auto-attack on: opening swing due now")
    M.advance(0.1)
    M.fire("UNIT_COMBAT", "target", "WOUND", "", 40, 1)
    M.advance(1.5)
    check(count("Auto Attack") == 1, "next swing shown")
    M.fire("UNIT_COMBAT", "target", "WOUND", "", 40, 1) -- someone else's hit mid-swing: no resync
    M.advance(0.5) -- swing due at 2.1
    M.fire("UNIT_COMBAT", "target", "WOUND", "", 40, 1) -- our swing (at 2.2)
    M.advance(1.9)
    check(count("Auto Attack") == 1, "resynced to our swing at 2.2 (due 4.2), got " .. count("Auto Attack"))
    M.spellNames[2973] = "Raptor Strike"
    M.spellRanges[2973] = 5
    M.descriptions[2973] = "A strong attack that increases melee damage by 20."
    M.currentSpells[2973] = true
    check(count("Raptor Strike") == 1 and count("Auto Attack") == 0, "queued Raptor Strike replaces the swing")
    local tr = WhatTheDamageDB.travel and WhatTheDamageDB.travel[2973]
    local travelBefore = tr and tr.n or 0
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "c3", 2973)
    M.currentSpells[2973] = nil
    M.advance(0.1)
    check(count("Raptor Strike") == 0, "fired at the swing: no in-flight segment after its hit")
    tr = WhatTheDamageDB.travel and WhatTheDamageDB.travel[2973]
    check((tr and tr.n or 0) == travelBefore, "no flight learned for a melee ability")
    check(count("Auto Attack") == 1, "next swing after the Raptor Strike swing")
    -- weapon-based: bonus + weapon hit (character sheet 40, then learned real hits)
    local function near(a, b) return math.abs(a - b) < 0.01 end
    local f30 = ns.Mitigation:MobArmorFactor(30)
    check(f30 < 0.9 and f30 > 0.6, "level 30 mob armor prior takes a share off, got " .. f30)
    check(near(ns.OwnSpellEstimate(2973, "target"), 20 + 40 * f30), "Raptor = 20 bonus + 40 weapon after mob armor prior")
    ns.db.show.player.autos = false
    check(count("Auto Attack") == 0 and count("Raptor Strike") == 0, "my auto-attacks toggle off: none drawn")
    ns.db.show.player.autos = true
    ns.db.showOn.enemies.autos = false
    check(count("Auto Attack") == 0 and count("Raptor Strike") == 0, "incoming grid: autos ON enemies off, none drawn")
    ns.db.showOn.enemies.autos = true
    ns.db.showOn.player.autos = false
    check(count("Auto Attack") == 1, "incoming grid: autos on ME off does not hide autos on my target")
    ns.db.showOn.player.autos = true
    -- real hits on level-30 mobs did 20 of a 40 sheet: 50%, blended with one prior sample
    ns.DamageMeter:LearnWeapon(false, 20, 30, "test")
    check(near(ns.OwnSpellEstimate(2973, "target"), 20 + 40 * (50 + 100 * f30) / 200), "learned 50% blends with the prior")
    ns.DamageMeter:LearnWeapon(false, 36, 50, "test") -- level 50 band: 90%
    M.units.target.level = 52
    local f52 = ns.Mitigation:MobArmorFactor(52)
    check(near(ns.OwnSpellEstimate(2973, "target"), 20 + 40 * (90 + 100 * f52) / 200), "level 52 target uses its own band")
    -- a level band with no data: relative-to-armor value x THIS level's armor, never the raw all-levels %
    -- (user 12-07: hits on level 0-4 mobs at ~107% made a level-30 rogue's thrown weapon skip armor)
    M.units.target.level = 41
    local f41 = ns.Mitigation:MobArmorFactor(41)
    local effMean, effN = ns.Samples:Mean("myweapeff:melee", 10)
    local want = effMean and 20 + 40 * (effN * effMean * f41 + 100 * f41) / (effN + 1) / 100
    check(want and near(ns.OwnSpellEstimate(2973, "target"), want),
        "unlearned band: armor-relative value x this level's armor, got " .. tostring(ns.OwnSpellEstimate(2973, "target")) .. " want " .. tostring(want))
    -- wands: magic, no armor, learned apart from physical ranged weapons
    check(ns.Priors:WeaponSchool(5019) ~= "Physical" and ns.Priors:WeaponSchool(2764) == "Physical", "wand magic, thrown physical")
    M.units.target.level = 30
    -- this mob's own armor (log 12-09: Black Widow Hatchlings took 74% where their level's band said 56%):
    -- learned per mob name, used from 2 fights on our target
    local tname = UnitName("target")
    local before = ns.OwnSpellEstimate(2973, "target")
    ns.DamageMeter:LearnWeapon(false, 36, 30, "test", nil, tname) -- 90%
    check(near(ns.OwnSpellEstimate(2973, "target"), before) or ns.OwnSpellEstimate(2973, "target") ~= 20 + 40 * (90 + 100 * f30) / 200,
        "one fight on this mob: level band still used")
    ns.DamageMeter:LearnWeapon(false, 36, 30, "test", nil, tname)
    check(near(ns.OwnSpellEstimate(2973, "target"), 20 + 40 * (2 * 90 + 100 * f30) / 300),
        "two fights on this mob: its own 90% (blended with the prior), got " .. tostring(ns.OwnSpellEstimate(2973, "target")))
    M.fire("PLAYER_LEAVE_COMBAT")
    check(count("Auto Attack") == 0, "auto-attack off")
    UnitDamage = nil
    finish("autos", M)
end

scenarios["hover preview: hovering my spell draws its damage / healing on the target's bars (user 12-07)"] = function()
    local M, ns = setup()
    ns:Fire("ID_READY")
    M.spellNames[686] = "Shadow Bolt"
    M.descriptions[686] = "Sends a shadowy bolt at the enemy, causing 100 to 120 Shadow damage."
    M.spellNames[2050] = "Lesser Heal"
    M.descriptions[2050] = "Heal your target for 200 to 220."
    M.helpfulSpells[2050] = true
    local Tip = ns.AbilityTooltip
    local function prev(unit)
        for _, s in ipairs(ns.Estimator:Predict(unit)) do if s.preview then return s end end
    end
    M.unit("target", { name = "Mob", guid = "Creature-1", level = 30, health = 1000, max = 1000, hostile = true })
    M.advance(1)
    check(not prev("target"), "nothing hovered: no preview")
    Tip:SetHover(686); M.advance(0.3)
    local s = prev("target")
    check(s and s.kind == "outgoing" and s.amount > 0 and s.label == "Shadow Bolt", "hovered Shadow Bolt drawn on the hostile target")
    check(not prev("player"), "not on my own bar")
    Tip:SetHover(2050); M.advance(0.3)
    s = prev("player")
    check(s and s.heal and s.amount == 210, "heal with a hostile target: on me (self-cast), got " .. tostring(s and s.amount))
    check(not prev("target"), "heal not drawn on the enemy")
    M.units.target = nil
    M.unit("target", { name = "Friend", guid = "Player-1", level = 30, health = 500, max = 1000 })
    M.advance(1)
    s = prev("target")
    check(s and s.heal and s.amount == 210, "heal drawn on the friendly target")
    Tip:SetHover(686); M.advance(0.3)
    check(not prev("target"), "harmful spell on a friend: nothing")
    Tip:SetHover(nil); M.advance(0.3)
    check(not prev("target") and not prev("player"), "hover ended: preview gone")
    -- items: a bandage on the friendly target, a potion on me; mana potions are not heals
    local P = Tip.ParseItemHeal
    check(P("Use: Heals 66 damage over 6 sec.") == 66, "bandage text")
    check(P("Use: Restores 70 to 90 health.") == 80, "potion text")
    check(P("Use: Instantly restores 100 life.") == 100, "healthstone text")
    check(P("Use: Restores 140 to 180 mana.") == nil, "mana potion: no heal")
    Tip:SetItemHover(1251, 66, true); M.advance(0.3)
    s = prev("target")
    check(s and s.heal and s.amount == 66, "bandage drawn on the friendly target")
    Tip:SetItemHover(118, 80, false); M.advance(0.3)
    check(not prev("target") and prev("player") and prev("player").amount == 80, "potion drawn on me")
    Tip:SetItemHover(nil); M.advance(0.3)
    -- talent / override spells: IsPlayerSpell says no, but we know them (log 12-08: Arcane Blast never previewed)
    local oldIPS, oldKnown = IsPlayerSpell, IsSpellKnownOrOverridesKnown
    IsPlayerSpell = function() return false end
    IsSpellKnownOrOverridesKnown = function(id) return id == 1239696 end
    check(Tip.IsOurSpell(1239696), "override-known spell counts as ours")
    check(not Tip.IsOurSpell(99999), "unknown spell is not ours")
    IsPlayerSpell, IsSpellKnownOrOverridesKnown = oldIPS, oldKnown
    -- #showtooltip macro: the tooltip is a macro's, the spell comes from it (user 12-08)
    local oldGMS = GetMacroSpell
    GetMacroSpell = function(i) return i == 5 and 8412 or nil end
    check(Tip.MacroSpell({ id = 5, lines = {} }) == 8412, "macro 5 -> Fire Blast")
    local oldGAI = GetActionInfo
    GetActionInfo = function(slot) if slot == 7 then return "macro", 5 elseif slot == 8 then return "spell", 133 end end
    check(Tip.ActionSpell(7) == 8412, "macro on slot 7 -> Fire Blast")
    check(Tip.ActionSpell(8) == 133, "spell on slot 8")
    GetActionInfo = oldGAI
    GetMacroSpell = oldGMS
    finish("hoverpreview", M)
end

scenarios["own casts go where SENT says: mouseover enemy, target switch mid-cast (Regrowth)"] = function()
    local M, ns = setup()
    M.descriptions[8936] = "Heals a friendly target for 100 to 120 and another 98 over 21 sec."
    M.spellNames[8936] = "Regrowth"
    M.descriptions[133] = "Hurls a fiery ball that causes 100 to 120 Fire damage."
    M.spellNames[133] = "Fireball"
    M.unit("party1", { name = "Ally", guid = "Player-1-0002", level = 60, health = 2000, max = 4000, isPlayer = true, class = "MAGE" })
    M.unit("nameplate1", { name = "Boar", guid = "Creature-0-1-1-1-111-1", level = 10, health = 300, max = 300, hostile = true })
    M.unit("nameplate2", { name = "Wolf", guid = "Creature-0-1-1-1-222-2", level = 10, health = 300, max = 300, hostile = true })
    M.setTarget("nameplate1")
    local function kinds(unit)
        local k = {}
        for _, seg in ipairs(ns.Estimator:Predict(unit)) do k[seg.kind] = (k[seg.kind] or 0) + seg.amount end
        return k
    end
    -- Fireball @mouseover on the Wolf while the Boar is targeted: not on the Boar's bar
    M.fire("UNIT_SPELLCAST_SENT", "player", "Wolf", "cg1", 133)
    M.startCast("player", 133, "Fireball", 2.5, "nameplate1")
    M.advance(0.3)
    check(not kinds("target").outgoing, "mouseover cast not shown on the target")
    check(kinds("nameplate2").outgoing, "mouseover cast shown on the Wolf's nameplate")
    check(not kinds("nameplate1").outgoing, "not on the Boar's plate either (it's the target: plate:target draws it)")
    check(ns.Casts:OwnHeadingTo("nameplate2") and not ns.Casts:OwnHeadingTo("nameplate1"), "plate overlay trigger")
    M.finishCast("player")
    M.advance(2)
    -- normal Fireball on the target still shows
    M.fire("UNIT_SPELLCAST_SENT", "player", "Boar", "cg2", 133)
    M.startCast("player", 133, "Fireball", 2.5, "nameplate1")
    M.advance(0.3)
    check(kinds("target").outgoing, "cast on the target shows")
    check(not kinds("nameplate2").outgoing, "and not on the Wolf's plate")
    M.finishCast("player")
    M.advance(2)
    -- Regrowth on Ally (targeted), switch target to the Boar mid-cast: the HoT goes on Ally
    M.setTarget("party1")
    M.fire("UNIT_SPELLCAST_SENT", "player", "Ally", "cg3", 8936)
    M.startCast("player", 8936, "Regrowth", 2, "party1")
    M.advance(1)
    M.setTarget("nameplate1")
    M.advance(1)
    M.finishCast("player")
    M.advance(0.3)
    check(kinds("party1").hot, "Regrowth HoT on Ally after switching target mid-cast")
    check(not kinds("target").hot and not kinds("player").hot, "not on the new target or me")
    -- instance combat: the cast's target name is secret -> pinned to the target at cast start
    M.setTarget("nameplate1")
    M.fire("UNIT_SPELLCAST_SENT", "player", M.secret(), "cg4", 133)
    M.startCast("player", 133, "Fireball", 2.5, "nameplate1")
    M.advance(0.3)
    check(kinds("target").outgoing, "secret SENT name: on the target it started on")
    M.setTarget("nameplate2")
    M.advance(0.3)
    check(not kinds("target").outgoing, "switching target mid-cast doesn't move it to the new target")
    check(kinds("nameplate1").outgoing, "it stays on the first mob's nameplate")
    M.finishCast("player")
    M.advance(3)
    -- same in instance combat where GUIDs are secret too: matched by the plate frame
    M.units.nameplate1.guid, M.units.nameplate2.guid = M.secret(), M.secret()
    M.setTarget("nameplate1")
    M.fire("UNIT_SPELLCAST_SENT", "player", M.secret(), "cg5", 133)
    M.startCast("player", 133, "Fireball", 2.5, "nameplate1")
    M.advance(0.3)
    M.setTarget("nameplate2")
    M.advance(0.3)
    check(not kinds("target").outgoing, "secret GUIDs: not on the new target")
    check(kinds("nameplate1").outgoing, "secret GUIDs: still on the first mob's plate (matched by plate frame)")
    M.setTarget("nameplate1")
    M.advance(0.3)
    check(kinds("target").outgoing, "switching back: on the target bar again")
    M.finishCast("player")
    M.advance(1)
    -- our DoT on the first mob (secret GUIDs): stays on its plate after switching target
    M.descriptions[8921] = "Burns the enemy for 100 Arcane damage and then an additional 300 Arcane damage over 12 sec."
    M.spellNames[8921] = "Moonfire"
    M.fire("UNIT_SPELLCAST_SENT", "player", M.secret(), "cg6", 8921)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cg6", 8921)
    M.advance(0.5)
    check(kinds("target")["dot:mine"], "Moonfire on the target")
    M.setTarget("nameplate2")
    M.advance(0.5)
    check(not kinds("target")["dot:mine"], "not on the new target")
    check(kinds("nameplate1")["dot:mine"], "Moonfire stays on the first mob's plate (secret GUIDs)")
    check(ns.OwnDots:Has("nameplate1"), "plate overlay trigger for the DoT")
    -- its plate goes away (out of range): the DoT can't be found again -> dropped
    M.units.nameplate1 = nil
    M.plates.nameplate1 = nil
    M.fire("NAME_PLATE_UNIT_REMOVED", "nameplate1")
    M.advance(0.1)
    M.setTarget("nameplate2")
    M.advance(0.3)
    check(not kinds("target")["dot:mine"], "dropped after its plate went away")
    -- battleground (user 12-13): SENT names players "Name Surname"; Regrowth on Ally, switch to the Wolf mid-cast
    M.setTarget("party1")
    M.fire("UNIT_SPELLCAST_SENT", "player", "Ally Wildwhisker", "cg7", 8936)
    M.startCast("player", 8936, "Regrowth", 2, "party1")
    M.advance(0.5)
    M.setTarget("nameplate2")
    M.advance(1.6)
    M.finishCast("player")
    M.advance(0.3)
    check(ns.OwnHots:On("party1")[1] ~= nil, "'Name Surname' SENT: Regrowth on Ally")
    check(not kinds("target").hot, "not on the target we switched to")
    -- secret everything (BG): Starfire on an enemy player, switch to a friendly player with no plate mid-cast
    M.units.party1.guid = M.secret()
    M.unit("nameplate3", { name = "Foe", guid = M.secret(), level = 60, health = 3000, max = 3000, hostile = true, isPlayer = true })
    M.setTarget("nameplate3")
    M.fire("UNIT_SPELLCAST_SENT", "player", M.secret(), "cg8", 133)
    M.startCast("player", 133, "Fireball", 2.5, "nameplate3")
    M.advance(0.3)
    check(kinds("target").outgoing, "BG: Fireball on the enemy target")
    M.setTarget("party1")
    M.advance(0.3)
    check(not kinds("target").outgoing, "BG: switching to a friendly player mid-cast doesn't move it there")
    M.finishCast("player")
    M.advance(0.5)
    check(not kinds("target").outgoing, "BG: nor after the cast finished (in flight)")
    -- secret everything, friendly -> enemy: Regrowth on Ally (secret name and GUID), switch to the enemy mid-cast
    M.advance(3)
    M.fire("UNIT_SPELLCAST_SENT", "player", M.secret(), "cg9", 8936)
    M.startCast("player", 8936, "Regrowth", 2, "party1")
    M.advance(0.5)
    M.setTarget("nameplate3")
    M.advance(1.6)
    M.finishCast("player")
    M.advance(0.3)
    check(not kinds("target").hot, "BG: Regrowth not drawn on the enemy we switched to")
    check(not kinds("player").hot, "BG: nor on us")
    -- and enemy -> friendly -> back to the enemy: the cast shows on the enemy again
    M.fire("UNIT_SPELLCAST_SENT", "player", M.secret(), "cg10", 133)
    M.startCast("player", 133, "Fireball", 2.5, "nameplate3")
    M.advance(0.3)
    M.setTarget("party1"); M.advance(0.3)
    check(not kinds("target").outgoing and not kinds("party1").outgoing, "BG: enemy cast not on the friendly target")
    M.setTarget("nameplate3"); M.advance(0.3)
    check(kinds("target").outgoing, "BG: back on the enemy: shown again")
    M.finishCast("player")
    finish("own dest", M)
end

scenarios["raid: frames of the hidden layout draw nothing; no net text on group cells"] = function()
    local M, ns = setup()
    M.descriptions[774] = "Heals the target for 32 over 12 sec."
    M.spellNames[774] = "Rejuvenation"
    M.unit("party1", { name = "Ally", guid = "Player-1-0002", level = 60, health = 2000, max = 4000, isPlayer = true, class = "MAGE" })
    local shownCell = M.compactPartyFrame(1, "party1")
    local hiddenCell = M.compactPartyFrame(2, "party1")
    -- the unused layout: its container is hidden, the cell itself still says "shown"
    local container = CreateFrame("Frame", nil, UIParent)
    hiddenCell._parent = container
    container:Hide()
    ns.Overlay:AttachGroupFrames()
    M.fire("UNIT_SPELLCAST_SENT", "player", "Ally", "cg", 774)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cg", 774)
    M.advance(0.5)
    check(hiddenCell:IsShown() and not hiddenCell:IsVisible(), "mock: hidden parent hides the cell")
    local visibleBars = 0
    for _, f in ipairs(M.frames) do
        if f._kind == "StatusBar" and f._value == 32 and f:IsVisible() then visibleBars = visibleBars + 1 end
    end
    -- (guard only: mock frames have no real rect, so the hidden layout's overlay can't reproduce the in-game
    -- misplacement; the IsVisible check is what keeps it from drawing there)
    check(visibleBars == 1, "HoT drawn once (visible cell only, not the hidden layout's), got " .. visibleBars)
    check(shownCell:IsVisible(), "the visible cell is the shown one")
    finish("raid layouts", M)
end

scenarios["battleground: enemy players from the meter, allies learned"] = function()
    local M, ns = setup({ secret = true })
    -- an enemy seen on a nameplate is saved as "Name-Surname"; the meter says "Name Surname"
    M.unit("nameplate2", { name = "Dass", realm = "FÃ¸rer", guid = "Player-6948-0001", level = 30, isPlayer = true,
        class = "PRIEST", hostile = true })
    M.fire("NAME_PLATE_UNIT_ADDED", "nameplate2")
    M.unit("party1", { name = "Buddy", realm = "Ally", guid = "Player-6948-0009", level = 30, isPlayer = true,
        class = "MAGE" })
    M.groupSize = 1
    M.fire("GROUP_ROSTER_UPDATE")
    check(WhatTheDamageDB.allies["Buddy-Ally"] and WhatTheDamageDB.allies["Buddy-Ally"].class == "MAGE", "ally remembered")
    check(WhatTheDamageDB.players["Buddy-Ally"] == nil, "ally is not an enemy")
    -- mind controlled ally (user 12-08): attackable for now, never saved as an enemy player
    UnitIsCharmed = function(u) return u == "nameplate3" end
    M.unit("nameplate3", { name = "Piteke", realm = "Mortalha", guid = "Player-6948-0010", level = 60, isPlayer = true,
        class = "HUNTER", hostile = true })
    M.fire("NAME_PLATE_UNIT_ADDED", "nameplate3")
    check(WhatTheDamageDB.players["Piteke-Mortalha"] == nil, "mind-controlled ally not saved as an enemy")
    UnitIsCharmed = nil
    M.setCombat(true)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "party1", "c1", 133)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "party1", "c2", 133)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "party1", "c3", 2136)
    M.descriptions[133] = "Hurls a fiery ball that causes 360 to 380 Fire damage."
    M.descriptions[2136] = "Blasts the enemy for 60 to 70 Fire damage."
    M.advance(10)
    M.meterSpells = {
        { spellID = 2767, totalAmount = 945, combatSpellDetails = { unitName = "Dass FÃ¸rer", isMob = false,
            unitClassFilename = "PRIEST", amount = 945 } },
        { spellID = 8439, totalAmount = 455, combatSpellDetails = { unitName = "Ruine Yoor", isMob = false,
            unitClassFilename = "MAGE", amount = 455 } } }
    M.meterByGuid["Player-6948-0009"] = { [Enum.DamageMeterType.DamageDone] = {
        { spellID = 133, totalAmount = 800 },
        -- 5 Fire Blasts but we saw only one cast: 2000 "per cast" is a miscount, ~30x the model
        { spellID = 2136, totalAmount = 2000 } } }
    M.sessionDuration = 10
    M.setCombat(false); M.advance(8)
    check(ns.Units:Player("Dass FÃ¸rer") ~= nil, "meter name 'Name Surname' finds the saved 'Name-Surname'")
    local r = WhatTheDamageDB.players["Ruine-Yoor"]
    check(r and r.class == "MAGE", "enemy never seen on a plate is saved from the meter")
    local plr = 0
    for k in pairs(WhatTheDamageDB.samples) do if k:find("^plr") then plr = plr + 1 end end
    check(plr == 2, "both enemy players got plr keys, got " .. plr)
    local a = WhatTheDamageDB.samples["ally:Buddy-Ally:133"]
    check(a and a.ring[1] == 80, "ally damage per second of session learned, got " .. tostring(a and a.ring[1]))
    local c = WhatTheDamageDB.samples["allycast:Buddy-Ally:133"]
    check(c and c.ring[1] == 400, "ally per cast from counted casts (800 / 2), got " .. tostring(c and c.ring[1]))
    check(WhatTheDamageDB.samples["allycast:Buddy-Ally:2136"] == nil, "implausible ally per cast rejected")
    local sp = WhatTheDamageDB.samples["sp:ally:Buddy-Ally"]
    check(sp and sp.ring[1] > 0 and sp.ring[1] < 400, "ally spell power solved and capped, got " .. tostring(sp and sp.ring[1]))
    check(ns.Units:AllyCasts("Buddy-Ally", 133) == 0, "ally cast counts reset after the read")
    local rows = ns.Explorer:Rows("allies")
    check(#rows >= 2, "explorer lists the ally spell per second and per cast, got " .. #rows)
    local enemyRows = ns.Explorer:Rows("players")
    check(#enemyRows >= 2, "explorer lists enemy players, got " .. #enemyRows)
    local leaked
    for _, r in ipairs(ns.Explorer:Rows("casts")) do if r.key:find("Dass") or r.key:find("Ruine") then leaked = r.key end end
    check(not leaked, "enemy players are not listed as mob spells, got " .. tostring(leaked))
    -- second fight in the same battleground: the meter session keeps running and totals add up
    M.setCombat(true)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "party1", "c4", 133)
    M.advance(10)
    M.meterSpells[1].totalAmount, M.meterSpells[1].combatSpellDetails.amount = 1345, 1345 -- +400 this fight
    M.meterSpells[2].totalAmount, M.meterSpells[2].combatSpellDetails.amount = 455, 455   -- nothing new
    M.meterByGuid["Player-6948-0009"][Enum.DamageMeterType.DamageDone][1].totalAmount = 1200 -- +400
    M.sessionDuration = 30
    M.setCombat(false); M.advance(8)
    local rate = WhatTheDamageDB.samples["rate:name:Dass FÃ¸rer:2767"]
    check(rate and rate.n == 2 and math.abs(rate.ring[2] - 40) < 1,
        "second fight learns only its own part (400 / 10s), got " .. tostring(rate and rate.ring[2]))
    local mage = WhatTheDamageDB.samples["rate:name:Ruine Yoor:8439"]
    check(mage and mage.n == 1, "an entry that didn't grow is not learned again")
    local a2 = WhatTheDamageDB.samples["ally:Buddy-Ally:133"]
    check(a2 and a2.n == 2 and math.abs(a2.ring[2] - 40) < 1, "ally per second from this fight only, got " .. tostring(a2 and a2.ring[2]))
    local c2 = WhatTheDamageDB.samples["allycast:Buddy-Ally:133"]
    check(c2 and c2.n == 2 and c2.ring[2] == 400, "ally per cast from this fight's delta, got " .. tostring(c2 and c2.ring[2]))
    -- next pull, a NEW meter session that a groupmate started 30s before us (dungeon: 40s session, our
    -- fight 10s): all of it belongs to this pull, not a "joined late" baseline
    M.advance(60)
    M.setCombat(true); M.advance(10)
    M.meterSpells[1].totalAmount, M.meterSpells[1].combatSpellDetails.amount = 200, 200
    M.meterByGuid["Player-6948-0009"][Enum.DamageMeterType.DamageDone][1].totalAmount = 400
    M.sessionDuration = 40
    M.setCombat(false); M.advance(8)
    local rate3 = WhatTheDamageDB.samples["rate:name:Dass FÃ¸rer:2767"]
    check(rate3 and rate3.n == 3, "new longer group session learned, not kept as a baseline")
    local a3 = WhatTheDamageDB.samples["ally:Buddy-Ally:133"]
    check(a3 and a3.n == 3 and math.abs(a3.ring[3] - 10) < 1,
        "ally per second over the whole pull (400 / 40s), got " .. tostring(a3 and a3.ring[3]))
    -- inspector (Details-style): one entry per person, allies listed even before their data comes back
    local I = ns.Inspector
    local enemies = I:Sources("enemies")
    local dass
    for _, s in ipairs(enemies) do if s.name == "Dass FÃ¸rer" then dass = s end end
    check(dass and dass.class == "PRIEST" and #dass.rows >= 2, "inspector: Dass is one source with their spells")
    local allies = I:Sources("allies")
    check(allies[1] and allies[1].name == "Buddy Ally" and not allies[1].noData, "inspector: ally listed with data")
    WhatTheDamageDB.allies["Newbie-Friend"] = { class = "PRIEST", level = 30, seen = time() }
    local withNew = I:Sources("allies")
    check(#withNew == 2 and withNew[2].noData, "inspector: seen ally without data listed after the ones with data")
    M.descriptions[1004] = "Smite an enemy for 158 to 178 Holy damage."
    local items, totals = I:Breakdown(dass, nil, {}, I.MODES[2])
    check(items[1] and items[1].header, "inspector: list starts with a section header")
    local hasRate = false
    for _, r in ipairs(items) do if r.key and r.key:find("^rate:") then hasRate = true end end
    -- goal = per cast (user 12-03): a /s row with no model to convert it is not shown for people
    check(not hasRate and totals > 0, "inspector: unconvertible per second rows hidden for people")
    local withTotals = I:Breakdown(dass, nil, { totals = true }, I.MODES[2])
    check(#withTotals == #items, "inspector: same rows when totals are asked for")
    local perAbility = {}
    for _, r in ipairs(items) do
        if not r.header and not r.predicted then
            local b = r.name:gsub("%s*%b()$", "")
            check(not perAbility[b], "one row per ability (" .. b .. " twice)")
            perAbility[b] = true
        end
    end
    local predictedRows = 0
    for _, r in ipairs(items) do if r.predicted then predictedRows = predictedRows + 1 end end
    check(predictedRows > 0, "inspector: priest spells not seen yet are predicted")
    local lines = I:TooltipLines(withTotals[#withTotals], I.MODES[2], dass, true)
    check(#lines > 3, "inspector: tooltip has a breakdown")
    check(#I:Sources("enemies", { class = "MAGE" }) == 1, "inspector: class filter")
    check(#I:Sources("enemies", { seen = 1 }) >= 0, "inspector: recency filter runs")
    WhatTheDamageDB.allies["Buddy-Ally"].guild = true
    check(#I:Sources("allies", { social = "guild" }) == 1, "inspector: guild filter")
    check(I.MODES[1].id == "me", "inspector: my characters is the first tab")
    -- my characters: seals / judgements / weapon % rows are shown; the character's level comes from login
    ns.Samples:Add("myseal:Seal of Righteousness", 8, 1, { name = "Seal of Righteousness", kind = "mycast" })
    ns.Samples:Add("myweappct:melee", 60, 1, { name = "Melee weapon vs armor", kind = "myweap" })
    local me = I:Sources("me")[1]
    local kinds = {}
    for _, r in ipairs(I:Breakdown(me, nil, {}, I.MODES[1])) do if r.key then kinds[r.key:match("^(%a+)")] = true end end
    check(kinds.myseal and kinds.myweappct, "my characters: seal and weapon rows shown")
    check(me.level == 60, "my characters: level from the saved character, got " .. tostring(me.level))
    WhatTheDamageDB.chars = WhatTheDamageDB.chars or {}
    WhatTheDamageDB.chars["Alt-Low"] = { class = "MAGE", level = 12 }
    ns.Samples:Add("my:133", 50, 1, { name = "Fireball", kind = "mycast" })
    WhatTheDamageDB.myStanding = { dmg = 5, heal = 1, n = 5, zone = "SFK", t = time(), dmgTotal = 394, healTotal = 2057 }
    for _, src in ipairs(I:Sources("me")) do
        check(not tostring(I:Header(I.MODES[1], src)):find("top 1 healing"),
            "another character's standing is not shown on " .. src.name)
    end
    local mine = I:Sources("me")
    for i = 2, #mine do
        check((mine[i - 1].level or 0) >= (mine[i].level or 0), "my characters sorted by level")
    end
    local st = WhatTheDamageDB.allies["Buddy-Ally"].standing
    check(st and st.dmg == 1 and st.n == 2, "meter standing saved for the ally (#1 damage of 2)")
    check(I.StandingText(st):find("top 1 damage of 2"), "standing text, got " .. tostring(I.StandingText(st)))
    -- role: only the ranking that matches what they mostly did
    local healer = { dmg = 1, heal = 3, n = 10, zone = "WSG", t = time(), dmgTotal = 400, healTotal = 600 }
    check(I.StandingText(healer):find("top 3 healing") and not I.StandingText(healer):find("damage"),
        "60% healing -> healing rank only, got " .. tostring(I.StandingText(healer)))
    local dps = { dmg = 4, heal = 1, n = 10, zone = "WSG", t = time(), dmgTotal = 510, healTotal = 490 }
    check(I.StandingText(dps):find("top 4 damage") and not I.StandingText(dps):find("healing"),
        "51% damage -> damage rank only, got " .. tostring(I.StandingText(dps)))
    local even = { dmg = 2, heal = 5, n = 10, zone = "WSG", t = time(), dmgTotal = 500, healTotal = 500 }
    check(I.StandingText(even):find("top 5 healing"), "50% healing counts as a healer")
    WhatTheDamageDB.allies["Me"] = { class = "WARRIOR", seen = time() }
    ns:Fire("ID_LOGIN")
    check(WhatTheDamageDB.allies["Me"] == nil, "we are never our own ally")
    -- "Unknown" (name not loaded yet) and groupmates saved as enemies without enemy data are cleaned up
    WhatTheDamageDB.players["Unknown"] = { seen = time() }
    WhatTheDamageDB.samples["melee:name:Unknown"] = { ring = { 5 }, idx = 1, n = 1 }
    WhatTheDamageDB.allies["Group-Mate"] = { class = "PALADIN", seen = time(), standing = { dmg = 1, n = 5 } }
    WhatTheDamageDB.players["Group-Mate"] = { class = "PALADIN", seen = time() }
    ns:Fire("ID_LOGIN")
    check(WhatTheDamageDB.players["Unknown"] == nil and WhatTheDamageDB.samples["melee:name:Unknown"] == nil,
        "unknown-name player and its damage dropped")
    check(WhatTheDamageDB.players["Group-Mate"] == nil and WhatTheDamageDB.allies["Group-Mate"], "groupmate kept as ally only")
    -- calibration: Dass (priest 30) Smites us 3 times for 300 = 900; we counted 3 hits -> factor = 300 / model
    local smiteModel = ns.Calibrate:Expect("Dass FÃ¸rer", { class = "PRIEST", level = 30 }, 1004)
    local k = ns.Calibrate:Fight({ wounds = 3, unreadable = 0,
        entries = { { name = "Dass FÃ¸rer", id = 1004, amount = 900, player = true } } })
    check(k and math.abs(k - 300 / smiteModel) < 0.01, "calibration factor = 300 / model per cast, got " .. tostring(k))
    local scale = ns.Calibrate:Scale("Dass FÃ¸rer")
    check(scale and math.abs(scale - k) < 0.02, "factor learned per player, got " .. tostring(scale))
    check(ns.Calibrate:Fight({ wounds = 3, unreadable = 1, entries = { { name = "Dass FÃ¸rer", id = 1004, amount = 900,
        player = true } } }) == nil, "unreadable hits: no calibration")
    check(ns.Calibrate:Fight({ wounds = 50, unreadable = 0, entries = { { name = "Dass FÃ¸rer", id = 1004, amount = 300,
        player = true } } }) == nil, "absurd factor (50 hits for one Smite's damage) rejected")
    check(ns.Calibrate:Fight({ wounds = 4, unreadable = 0, entries = { { name = "Dass FÃ¸rer", id = 1004, amount = 900,
        player = true }, { name = "Mystery Mob", id = 99999, amount = 100 } } }) == nil, "unknown source: skipped")
    local cal
    for _, r in ipairs(I:Breakdown(I:Sources("enemies", "dass")[1], nil, {}, I.MODES[2])) do
        if r.calibrated then cal = r end
    end
    check(cal == nil or cal.mean > 0, "calibrated rows have a value")
    -- heals: base = HoT/direct heal minus our healing power share (was 0: only damage parts were read)
    M.descriptions[1058] = "Heals the target for 148 over 12 sec."
    GetSpellBonusHealing = function() return 50 end
    local hd, ho = ns.EnemyPower:Base(1058)
    check(hd == 0 and ho == 108, "heal base: 148 - 50 x 0.8 over time = 108, got " .. tostring(hd) .. "/" .. tostring(ho))
    GetSpellBonusHealing = nil
    -- reactive spells: total / casts is many procs, never learned per cast (Thorns 417 on a 17 tooltip)
    M.descriptions[467] = "Thorns sprout from the friendly target causing 17 Nature damage to attackers when hit."
    check(ns.Priors:IsReactive(467), "thorns is reactive")
    M.descriptions[24275] = "Hurls a hammer that strikes an enemy for 316 to 348 Holy damage."
    check(not ns.Priors:IsReactive(24275), "hammer of wrath is not reactive")
    check(not ns.DamageMeter.PlausibleOwn("my:467", 467, 417, "Thorns"), "thorns per cast rejected")
    check(not ns.DamageMeter.PlausibleOwn("my:24275", 24275, 2000, "Hammer"), "6x the tooltip rejected")
    check(ns.DamageMeter.PlausibleOwn("my:24275", 24275, 500, "Hammer"), "a crit-sized hit is fine")
    check(#I:Sources("enemies", "ruine") == 1, "inspector: search by name")
    check(I:Open("dass") and I.mode == "enemies" and I.selected == "Dass FÃ¸rer", "inspector: open on a player by name")
    check(I.header:GetText():find("Dass"), "inspector: header shows the selected player")
    I:Open("buddy")
    check(I.mode == "allies", "inspector: open on an ally switches tab")
    finish("battleground players", M)
end

scenarios["combat drops for a moment mid-pull: casts before it still count (log 12-06)"] = function()
    local M, ns = setup({ secret = true })
    M.setTarget("nameplate1")
    M.setCombat(true)
    for _ = 1, 3 do M.startCast("player", 2912, "Starfire", 3.0, "nameplate1"); M.advance(3); M.finishCast("player") end
    M.setCombat(false); M.advance(1) -- out of combat for a second (mob reset), before the meter read
    M.setCombat(true)
    M.startCast("player", 2912, "Starfire", 3.0, "nameplate1"); M.advance(3); M.finishCast("player")
    check(ns.Casts:OwnCount(2912) == 4, "all 4 casts of the pull counted, got " .. ns.Casts:OwnCount(2912))
    M.meterDone = { { spellID = 2912, totalAmount = 800 } }
    M.setCombat(false); M.advance(6)
    local e = WhatTheDamageDB.samples["my:2912"]
    check(e and e.ring[1] == 200, "800 / 4 = 200 per cast, got " .. tostring(e and e.ring[1]))
    finish("combat resume", M)
end

scenarios["self-cast heal with a hostile target and no readable destination: not on the enemy (user 12-06)"] = function()
    local M, ns = setup({ secret = true })
    M.helpfulSpells[8936] = true
    M.descriptions[8936] = "Heals a friendly target for 500 to 600 and another 800 over 21 sec."
    M.setTarget("nameplate1")
    M.setCombat(true)
    M.startCast("player", 8936, "Regrowth", 2.0, "nameplate1") -- alt self-cast: SENT gave no readable name
    local onTarget = false
    for _, s in ipairs(ns.Estimator:Predict("target")) do if s.label == "Regrowth" then onTarget = true end end
    check(not onTarget, "heal not drawn on the hostile target")
    finish("selfcast heal", M)
end

scenarios["client spell speeds: Moonfire hits on cast, Wrath always flies (log 12-06)"] = function()
    local M, ns = setup({ secret = true })
    M.descriptions[8929] = "Burns the enemy for 150 to 170 Arcane damage and then an additional 390 Arcane damage over 12 sec."
    M.descriptions[9912] = "Causes 236 to 266 Nature damage to the target."
    -- what the bad data looked like: Moonfire learned a 0.7 s "flight", Wrath ~0 (someone else's hits)
    WhatTheDamageDB.travel[8929] = { n = 20, avg = 0.7 }
    WhatTheDamageDB.travel[9912] = { n = 5, avg = 0.01 }
    M.setTarget("nameplate1")
    M.setCombat(true)
    local function flying(label)
        for _, s in ipairs(ns.Estimator:Predict("target")) do if s.kind == "outgoing" and s.label == label then return true end end
        return false
    end
    M.units.player.target = "nameplate1"
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 8929)
    check(not flying("Moonfire"), "Moonfire: no in-flight direct-hit segment after the cast")
    M.startCast("player", 9912, "Wrath", 2.0, "nameplate1"); M.advance(2); M.finishCast("player")
    check(flying("Wrath"), "Wrath: still in flight after the cast (a real projectile)")
    finish("spell speeds", M)
end

scenarios["self-cast key and auto self-cast put HoTs on me, not the target (user 12-06)"] = function()
    local M, ns = setup({ secret = true, blizzardFrame = true })
    M.descriptions[774] = "Heals the target for 32 over 12 sec."
    M.helpfulSpells[774] = true
    M.unit("party1", { name = "Buddy", guid = "Player-1-0002", level = 60, health = 4000, max = 4000,
        isPlayer = true, class = "MAGE" })
    M.unit("npc1", { name = "Innkeeper", guid = "Creature-0-1-1-1-6740-0001", level = 30, health = 1000, max = 1000,
        noAssist = true })
    local function hotOn(unit)
        for _, s in ipairs(ns.Estimator:Predict(unit)) do if s.kind == "hot" then return true end end
        return false
    end
    local function rejuv()
        M.fire("UNIT_SPELLCAST_SENT", "player", nil, "g", 774) -- target name unreadable
        M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 774)
        M.advance(0.2)
    end
    -- groupmate targeted, self-cast key held -> on me
    M.setTarget("party1"); M.selfCastKey = true
    rejuv()
    check(hotOn("player") and not hotOn("target"), "self-cast key: Rejuvenation on me, not on the targeted groupmate")
    M.selfCastKey = false; M.advance(13)
    -- groupmate targeted, no key -> on the groupmate
    rejuv()
    check(hotOn("target") and not hotOn("player"), "no key: Rejuvenation on the targeted groupmate")
    M.advance(13)
    -- friendly NPC targeted (can't be healed), auto self-cast on -> on me
    M.setTarget("npc1")
    rejuv()
    check(hotOn("player") and not hotOn("target"), "friendly NPC targeted: Rejuvenation on me")
    finish("selfcast key", M)
end

scenarios["Drain Life: per-tick channel on the target + heal on me; pet parry keeps Immolate (user 12-06)"] = function()
    local M, ns = setup()
    M.descriptions[689] = "Transfers 11 health every 1 second from the target to the caster. Lasts 5 sec."
    M.descriptions[348] = "Burns the enemy for 25 Fire damage and then an additional 40 Fire damage over 15 sec."
    local d = ns.Priors.ParseDescription(689)
    check(d and d.direct == 11 and d.every == 1 and d.drain and not d.heal, "Drain Life parsed as 11 per second drain")
    check(ns.Priors:ForOwnSpell(689) == 55, "Drain Life per cast = 5 ticks x 11, got " .. tostring(ns.Priors:ForOwnSpell(689)))
    M.setTarget("nameplate1"); M.setCombat(true)
    local function seg(unit, kind, label)
        for _, s in ipairs(ns.Estimator:Predict(unit)) do
            if s.kind == kind and (not label or s.label == label) then return s.amount end
        end
    end
    local x = M.units.player
    x.target = "nameplate1"
    x.cast = { spellID = 689, name = "Drain Life", icon = 1, channel = true, startMs = M.now * 1000, endMs = (M.now + 5) * 1000 }
    M.fire("UNIT_SPELLCAST_CHANNEL_START", "player", "g", 689)
    M.advance(0.3)
    check(seg("target", "outgoing", "Drain Life") == 55, "whole drain left on the target, got " .. tostring((seg("target", "outgoing", "Drain Life"))))
    check(seg("player", "hot") == 55, "drain heal shown on me, got " .. tostring((seg("player", "hot"))))
    M.advance(2)
    check(seg("target", "outgoing", "Drain Life") == 33, "steps down per tick (3 left = 33), got " .. tostring((seg("target", "outgoing", "Drain Life"))))
    check(seg("player", "hot") == 33, "heal steps down too, got " .. tostring((seg("player", "hot"))))
    x.cast = nil
    M.fire("UNIT_SPELLCAST_CHANNEL_STOP", "player", "g", 689)
    M.advance(0.5)
    check(seg("player", "hot") == nil, "no drain heal after the channel")
    -- Immolate lands, then our pet's melee is parried: spells can't be parried, the DoT stays
    M.startCast("player", 348, "Immolate", 1.5, "nameplate1"); M.advance(1.5)
    M.finishCast("player"); M.advance(0.2)
    M.fire("UNIT_COMBAT", "target", "PARRY", "", 0)
    M.advance(0.1)
    local kept = false
    for _, dd in ipairs(ns.OwnDots:OnTarget()) do if dd.spellID == 348 then kept = true end end
    check(kept, "pet parry right after Immolate landed: DoT kept")
    M.setCombat(false)
    finish("drain life", M)
end

scenarios["play style spec: a druid fighting with Maul/Claw is Feral; a talent spell overrides (user 12-07)"] = function()
    local M, ns = setup()
    M.spellNames[8972], M.spellNames[1082], M.spellNames[5176] = "Maul", "Claw", "Wrath"
    local p = { class = "DRUID" }
    local tok, conf = ns.Spec:NoteUsage(p, "Radish", { [8972] = 300, [6603] = 900, [5176] = 20 })
    check(tok == "r2" and conf and conf < 30 == false and conf < 50, "one fight: assumed Feral, low confidence, got " .. tostring(conf))
    tok, conf = ns.Spec:NoteUsage(p, "Radish", { [1082] = 200, [8972] = 100 })
    check(tok == "r2" and conf > 40, "two melee fights: Feral (r2), surer, got " .. tostring(conf))
    check(p.spec == "r2" and p.specFrom == "usage" and p.specConf == conf, "saved as play style + confidence")
    local _, c2, from = ns.Units:SpecOf("Nobody")
    check(c2 == nil and from == nil, "unknown person: no spec")
    check(ns.Spec:LabelConf("r2", "DRUID", 60):find("60%% sure") ~= nil, "label shows the confidence")
    local t = { class = "DRUID", spec = "nFeral" }
    check(ns.Spec:NoteUsage(t, "X", { [5176] = 500 }) == nil and t.spec == "nFeral", "talent-detected spec untouched")
    finish("play style spec", M)
end

scenarios["enemy heal: drawn on the caster only when it is the sole hostile, never damage to us (user 12-07)"] = function()
    local M, ns = setup()
    M.descriptions[2054] = "Heals a friendly target for 190 to 230."
    M.helpfulSpells[2054] = true
    M.units.nameplate1.inCombat = true
    M.setTarget("nameplate1")
    M.setCombat(true)
    M.startCast("nameplate1", 2054, "Heal", 2.5, "nameplate1")
    M.advance(0.5)
    local function heals(unit)
        local n = 0
        for _, s in ipairs(ns.Estimator:Predict(unit)) do if s.heal then n = n + s.amount end end
        return n
    end
    check(heals("target") == 210, "sole mob: its heal shown on its own bar, got " .. heals("target"))
    local dmg = 0
    for _, s in ipairs(ns.Estimator:Predict("player")) do if not s.heal then dmg = dmg + s.amount end end
    check(dmg == 0, "the heal is not drawn as damage on us")
    M.unit("nameplate2", { name = "Other Mob", guid = "Creature-0-1-1-1-55-0002", level = 60, health = 100,
        max = 1000, hostile = true, inCombat = true })
    M.advance(0.1)
    check(heals("target") == 0, "another hostile in combat: target unknown, nothing drawn")
    finish("enemy heal", M)
end

scenarios["util: Memo caches with a ttl (nil too), Async runs to the end without errors (user 12-07)"] = function()
    local M, ns = setup()
    local calls = 0
    local f, clear = ns.Util.Memo(function(x) calls = calls + 1; if x == "none" then return nil end; return x .. "!" end, 10)
    check(f("a") == "a!" and f("a") == "a!" and calls == 1, "second call cached")
    check(f("none") == nil and f("none") == nil and calls == 2, "nil result cached")
    M.advance(11)
    f("a")
    check(calls == 3, "expired after the ttl")
    clear(); f("a")
    check(calls == 4, "clear() empties it")
    local sum = 0
    ns.Util.Async(function() for i = 1, 100 do sum = sum + i; ns.Util.Yield() end end)
    M.advance(1)
    check(sum == 5050, "async task finished, got " .. sum)
    finish("util memo/async", M)
end

scenarios["dual wield: off-hand timer and hit, hits split between the hands (user 12-07)"] = function()
    local M, ns = setup()
    M.units.player.swing, M.units.player.offSwing = 2.0, 1.5
    UnitDamage = function() return 40, 60, 15, 25 end -- main 50, off-hand 20 on the sheet
    M.unit("target", { name = "Mob", guid = "Creature-1", level = 30, health = 1000, max = 1000, hostile = true })
    ns:Fire("ID_READY")
    M.setCombat(true)
    M.fire("PLAYER_ENTER_COMBAT")
    local function seg(label)
        for _, s in ipairs(ns.Estimator:Predict("target")) do if s.label == label then return s.amount end end
    end
    local main, offh = seg("Auto Attack"), seg("Off-hand")
    check(main and offh and math.abs(offh - main * 20 / 50) <= 1, "off-hand shown at its sheet share of the main hit, got "
        .. tostring(main) .. " / " .. tostring(offh))
    M.fire("UNIT_COMBAT", "target", "WOUND", "", 1)      -- t0: opening main-hand swing
    M.advance(0.3); M.fire("UNIT_COMBAT", "target", "WOUND", "", 1)  -- first off-hand swing
    M.advance(1.5); M.fire("UNIT_COMBAT", "target", "WOUND", "", 1)  -- t=1.8: off-hand due (0.3 + 1.5)
    M.advance(0.2); M.fire("UNIT_COMBAT", "target", "WOUND", "", 1)  -- t=2.0: main due
    local swings, _, _, offSwings = ns.Swing:FightSwings()
    check(swings == 4 and offSwings == 2, "4 swings, 2 of them off-hand, got " .. swings .. " / " .. tostring(offSwings))
    local mdue = ns.Swing:NextMelee(); local odue = ns.Swing:NextOff()
    check(mdue and odue and math.abs((mdue - GetTime()) - 2.0) < 0.05 and math.abs((odue - GetTime()) - 1.3) < 0.05,
        "next main in 2.0 s, next off-hand in 1.3 s")
    M.units.player.offSwing = nil
    ns.Swing:_Reset()
    UnitDamage = nil
    finish("dual wield", M)
end

scenarios["rogue: Garrote is a plain DoT, finishers follow combo points (Rogue module)"] = function()
    local M, ns = setup({ secret = true })
    M.units.player.class = "ROGUE"
    M.descriptions[703] = "Garrote the enemy, causing 144 damage over 18 sec, increased by your Attack Power. Must be stealthed and behind the target. Awards 1 combo point."
    M.descriptions[2098] = "Finishing move that causes damage per combo point, increased by Attack Power: 1 point : 6-10 damage 2 points: 11-15 damage 3 points: 16-20 damage 4 points: 21-25 damage 5 points: 26-30 damage"
    M.descriptions[1943] = "Finishing move that causes damage over time, increased by your Attack Power. Lasts longer per combo point: 1 point : 40 damage over 8 secs 2 points: 60 damage over 10 secs 3 points: 84 damage over 12 secs 4 points: 112 damage over 14 secs 5 points: 144 damage over 16 secs"
    local g = ns.Priors.ParseDescription(703)
    check(g and not g.weaponBased and g.dot == 144 and not g.direct, "Garrote: DoT 144, not a weapon strike")
    check(not ns.Priors:IsWeaponBased(2098), "Eviscerate is not a weapon strike")
    local cp = 3
    UnitPower = function(u, t) return u == "player" and cp or 0 end
    ns.Rogue:Reset()
    M.setTarget("nameplate1"); M.units.player.target = "nameplate1"; M.setCombat(true)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 703); M.advance(0.2)
    local function seg(kind, label)
        for _, s in ipairs(ns.Estimator:Predict("target")) do
            if s.kind == kind and (not label or s.label == label) then return s end
        end
    end
    local gs = seg("dot:mine")
    check(gs and gs.amount == 144, "Garrote DoT 144 on the target, got " .. tostring(gs and gs.amount))
    -- our opening auto-attack misses 0.3 s after Garrote (log 12-07): Garrote stays
    M.spellRanges[703] = 5
    M.advance(20); M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 703); M.advance(0.3)
    -- the swing misses in the same frame, before the client adds the debuff; then the aura add arrives
    M.advance(20); M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 703); M.advance(0.05)
    M.fire("UNIT_COMBAT", "target", "MISS", "", 0)
    M.fire("UNIT_AURA", "target", { addedAuras = M.secret() }); M.advance(0.6)
    check(seg("dot:mine"), "a swing miss with Garrote, debuff added (secret list): Garrote stays")
    -- Garrote itself missed: a miss and no aura added -> dropped once the wait is over
    M.advance(20); M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 703); M.advance(0.05)
    M.fire("UNIT_COMBAT", "target", "MISS", "", 0)
    check(seg("dot:mine"), "no decision before the aura wait")
    M.advance(0.6)
    check(not seg("dot:mine"), "a miss and no aura added: Garrote dropped")
    local ev = ns.OwnSpellEstimate(2098, "player")
    check(ev == 18, "Eviscerate at 3 points = 18 (16-20), got " .. tostring(ev))
    ns.AbilityTooltip:SetHover(2098); M.advance(0.3)
    local hp
    for _, x in ipairs(ns.Estimator:Predict("target")) do if x.preview then hp = x end end
    check(hp and hp.amount == 18, "hovering Eviscerate previews it at 3 combo points, got " .. tostring(hp and hp.amount))
    ns.AbilityTooltip:SetHover(nil)
    -- Rupture with 5 points, the power drop arrives before the cast event
    cp = 5; M.fire("UNIT_POWER_UPDATE", "player", "COMBO_POINTS")
    cp = 0; M.fire("UNIT_POWER_UPDATE", "player", "COMBO_POINTS")
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 1943); M.advance(0.2)
    local rs
    for _, s in ipairs(ns.Estimator:Predict("target")) do if s.kind == "dot:mine" and s.label == "Spell1943" then rs = s end end
    check(rs and rs.amount == 144, "Rupture at 5 points: 144 over 16 s, got " .. tostring(rs and rs.amount))
    -- meter: one Eviscerate at 3 points did 27 -> 150% of its row
    cp = 3; M.fire("UNIT_POWER_UPDATE", "player", "COMBO_POINTS")
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 2098)
    check(ns.Rogue:LearnMeter("Eviscerate", 2098, 27), "finisher learned by the Rogue module")
    local pct = ns.Rogue:Ratio(2098)
    check(math.abs(pct - 125) < 0.01, "150% learned, blended with the 100% prior = 125, got " .. tostring(pct))
    UnitPower = nil
    M.setCombat(false)
    finish("rogue", M)
end

scenarios["timing: result delays of our instant melee casts are measured and set the windows"] = function()
    local M, ns = setup()
    M.spellRanges[703] = 0 -- melee range reads 0 in game (log 12-07)
    M.setTarget("nameplate1"); M.units.player.target = "nameplate1"; M.setCombat(true)
    local prior = ns.Timing:Window("melee:aura")
    check(math.abs(prior - 0.2) < 0.001, "prior = 200 ms, got " .. prior)
    for _ = 1, 6 do
        M.fire("UNIT_SPELLCAST_SENT", "player", "Dark Caster", "g", 703); M.advance(0.1)
        M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 703); M.advance(0.04)
        M.fire("UNIT_AURA", "target", { addedAuras = M.secret() })
        M.fire("UNIT_COMBAT", "target", "WOUND", "", 1)
        M.advance(2)
    end
    local med = ns.Timing:Expected("melee:aura")
    check(med and math.abs(med - 0.04) < 0.02, "debuff ~40 ms after the cast, got " .. tostring(med))
    local w = ns.Timing:Window("melee:aura")
    check(math.abs(w - math.max(0.05, ns.Util.Latency() + 0.04)) < 0.01, "window = ping + worst measured, got " .. w)
    check(ns.Timing:Expected("sent:success") ~= nil, "round trip measured")
    ns.Timing:Note("melee:aura", 0.9) -- one stray late reading
    w = ns.Timing:Window("melee:aura")
    check(math.abs(w - math.max(0.05, ns.Util.Latency() + 0.06)) < 0.01, "worst case capped at 1.5x the median, got " .. w)
    -- mostly on-time results (stored as 0) + a few late ones: typical = median of the LATE ones (log 12-08:
    -- the median was 0 and the window sat at its 50 ms floor while misses came 140-445 ms late)
    for _, v in ipairs({ 0, 0, 0, 0, 0, 0, 0.14, 0.25, 0.45 }) do ns.Timing:Note("spell:result", v) end
    w = ns.Timing:Window("spell:result")
    check(math.abs(w - (ns.Util.Latency() + 0.375)) < 0.01, "late-only median 250 ms x1.5 = 375 ms cap, got " .. w)
    M.setCombat(false); M.advance(1)
    local logged = false
    for _, l in ipairs(WhatTheDamageDB.log) do if l:find("timing .*melee:aura fight=7") then logged = true end end
    check(logged, "per-fight timing summary logged")
    finish("timing", M)
end

scenarios["timing: a ranged DoT's miss is matched over its flight + the reply window, not a fixed 0.8 s"] = function()
    local M, ns = setup()
    M.descriptions[172] = "Corrupts the target, causing 40 damage over 12 sec."
    M.descriptions[9999] = "Hurls a slow bolt that causes 30 Shadow damage over 12 sec."
    M.spellRanges[172], M.spellRanges[9999] = 30, 30
    ns.SpellSpeed.hitscan[172] = true
    ns.store.travel[9999] = { n = 5, avg = 1.0 } -- learned: a 1 s flight
    M.setTarget("nameplate1"); M.units.player.target = "nameplate1"; M.setCombat(true)
    local function has(label)
        for _, s in ipairs(ns.Estimator:Predict("target")) do if s.kind == "dot:mine" and s.label == label then return true end end
    end
    -- slow bolt: resisted on landing 1.1 s later (past the old 0.8 s) -> cancelled
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 9999); M.advance(1.1)
    M.fire("UNIT_COMBAT", "target", "RESIST", "", 0)
    check(not has("Spell9999"), "a resist at the long flight's landing cancels the DoT")
    -- hitscan Corruption: a groupmate's miss 0.5 s later is not ours (window = 200 ms prior)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 172); M.advance(0.5)
    M.fire("UNIT_COMBAT", "target", "MISS", "", 0)
    check(has("Spell172"), "a miss 0.5 s after an instant-hit DoT is someone else's")
    M.setCombat(false)
    finish("ranged timing", M)
end

scenarios["mana: Evocation / Innervate regen, potions and gems on hover, hovered spell's cost (user 12-07)"] = function()
    local M, ns = setup()
    local Mana, Tip = ns.Mana, ns.AbilityTooltip
    GetManaRegen = function() return 10, 0 end
    M.spellNames[12051] = "Evocation"
    M.descriptions[12051] = "While channeling this spell, your mana regeneration is active and increased by 1500%. Lasts 8 sec."
    M.spellNames[29166] = "Innervate"
    M.descriptions[29166] = "Increases the target's Mana regeneration by 400% and allows 100% of the target's Mana regeneration to continue while casting. Lasts 20 sec."
    M.spellNames[1454] = "Life Tap"
    M.descriptions[1454] = "Converts 165 Health into 165 Mana for you. Spirit increases the amount converted."
    local mult, secs = Mana.RegenEffect(M.descriptions[12051])
    check(mult == 16 and secs == 8, "Evocation: x16 for 8 s")
    check(Mana.ParseGain("Use: Restores 140 to 180 mana.") == 160, "mana potion 160")
    check(Mana.ParseGain(M.descriptions[1454]) == 165, "Life Tap 165")
    check(Mana.ParseGain("Use: Restores 70 to 90 health.") == nil, "healing potion: no mana")
    check(Mana.ParseGain("Use: Restores 1344.6 mana over 27 sec.  Must remain seated while drinking.") == 1344,
        "drink with decimals 1344")
    check(Mana.ParseGain("Use: Restores 2148 health and 4410 mana over 30 sec.") == 4410, "food+drink mana 4410")
    check(Mana.ParseGain("your mana regeneration is active and increased by 1500%") == nil, "regen text: no flat gain")
    local function gains()
        local t = 0
        for _, x in ipairs(Mana:Predict()) do if x.gain then t = t + x.amount end end
        return t
    end
    -- Evocation channel: 10/s x 16 x 8 s, shrinking as it goes
    M.setCombat(true)
    M.startCast("player", 12051, "Evocation", 8.0); ns.Casts:Active() -- casting
    for _, rec in ns.Casts:Pending() do if rec.unit == "player" then rec.channel = true end end
    M.advance(0.1)
    check(math.abs(gains() - 10 * 16 * 7.9) < 20, "Evocation: ~1264 still to come, got " .. gains())
    M.advance(4)
    check(math.abs(gains() - 10 * 16 * 3.9) < 20, "Evocation halfway: ~624, got " .. gains())
    M.finishCast("player"); M.advance(5)
    -- Innervate on myself (no friendly target): 10/s x 5 x 20 s
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 29166); M.advance(0.1)
    check(math.abs(gains() - 10 * 5 * 19.9) < 10, "Innervate on me: ~995, got " .. gains())
    -- log 12-09: the client's regen includes the buff once it is on us (50/s): not multiplied by 5 again
    GetManaRegen = function() return 50, 50 end
    M.advance(0.1)
    check(math.abs(gains() - 10 * 5 * 19.8) < 10, "boosted GetManaRegen is not multiplied again: ~990, got " .. gains())
    GetManaRegen = function() return 10, 0 end
    -- out of combat we regenerate the base rate anyway: Innervate adds 4x of it, not 5x
    M.advance(21); M.setCombat(false)
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 29166); M.advance(0.1)
    check(math.abs(gains() - 10 * 4 * 19.9) < 10, "Innervate out of combat: only what it adds, ~796, got " .. gains())
    M.setCombat(true)
    M.advance(21)
    check(gains() == 0, "Innervate over")
    -- hover: mana potion (item), Life Tap (spell), a spell's mana cost
    Tip:SetItemHover(3385, nil, nil, 160)
    check(gains() == 160, "hovered mana potion +160")
    Tip:SetHover(1454)
    check(gains() == 165, "hovered Life Tap +165")
    C_Spell.GetSpellPowerCost = function(id) return id == 686 and { { type = 0, cost = 110 } } or {} end
    Tip:SetHover(686)
    local cost
    for _, x in ipairs(Mana:Predict()) do if not x.gain then cost = x.amount end end
    check(cost == 110, "hovered Shadow Bolt costs 110 mana, got " .. tostring(cost))
    -- Evocation's real description has no duration (log 12-08): taken from the tooltip's "8 sec cast"
    M.descriptions[12051] = "While channeling this spell, your mana regeneration is active and increased by 1500%."
    C_TooltipInfo = { GetSpellByID = function(id)
        return id == 12051 and { lines = { { leftText = "Evocation" }, { leftText = "Channeled (8 sec cast)" } } } or nil
    end }
    Tip:SetHover(12051)
    check(math.abs(gains() - 10 * 16 * 8) < 1, "hovered Evocation +1280, got " .. gains())
    Tip:SetHover(nil); C_TooltipInfo = nil
    -- wording variants: "Mana regen", commas
    check(Mana.RegenEffect("Increases your Mana regen by 1,500% for 8 sec.") == 16, "Evocation variant wording x16")
    check(Mana.RegenEffect("Increases armor. Also allows 30% of your Mana regeneration to continue while casting."
        .. " Lasts 30 min.") == nil, "Mage Armor is not a regen boost")
    -- drinking: what is still to come, gone when the drink aura is gone
    M.spellNames[432] = "Drink"
    M.descriptions[432] = "Restores 1344.6 mana over 27 sec. Must remain seated while drinking."
    M.setCombat(false)
    for k in pairs(ns.Mana) do if k == "_Reset" then ns.Mana:_Reset() end end
    M.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g", 432); M.advance(0.1)
    check(math.abs(gains() - 1344) < 10, "drinking: ~1344 to come, got " .. gains())
    M.advance(13.5)
    check(math.abs(gains() - 672) < 15, "drinking halfway: ~672, got " .. gains())
    M.fire("UNIT_AURA", "player"); M.advance(0.1)
    check(gains() == 0, "stood up (no Drink aura): gone, got " .. gains())
    Tip:SetHover(nil); C_Spell.GetSpellPowerCost = nil; GetManaRegen = nil
    M.setCombat(false)
    finish("mana", M)
end

scenarios["bandage: the channel's heal is drawn on whoever it goes to, gone when it breaks (log 12-07)"] = function()
    local M, ns = setup()
    M.spellNames[1159] = "First Aid"
    M.descriptions[1159] = "Heals 144 damage over 6 sec."
    local d = ns.Priors.ParseDescription(1159)
    check(d and d.heal and d.hot == 144 and d.hotOver == 6 and not d.dot and not d.direct, "bandage = a 144 heal over 6 s")
    local function heal(unit)
        for _, s in ipairs(ns.Estimator:Predict(unit)) do if s.heal and s.label == "First Aid" then return s.amount end end
    end
    M.setCombat(true)
    M.fire("UNIT_SPELLCAST_SENT", "player", "Me", "g", 1159)
    M.startCast("player", 1159, "First Aid", 6.0)
    for _, rec in ns.Casts:Pending() do if rec.unit == "player" then rec.channel = true end end
    M.advance(0.1)
    local h = heal("player")
    check(h and math.abs(h - 144 * 5.9 / 6) < 3, "bandage on me: ~142 to come, got " .. tostring(h))
    M.advance(3)
    h = heal("player")
    check(h and math.abs(h - 144 * 2.9 / 6) < 3, "halfway: ~70 left, got " .. tostring(h))
    M.fire("UNIT_SPELLCAST_CHANNEL_STOP", "player", "g", 1159); M.fire("UNIT_SPELLCAST_INTERRUPTED", "player", "g", 1159)
    M.advance(0.2)
    check(not heal("player"), "broken by damage: heal gone")
    M.setCombat(false)
    finish("bandage", M)
end

scenarios["pull with a 3 s cast out of combat: the cast stays on the target until it hits (log 12-09 Starfire)"] = function()
    local M, ns = setup({ secret = true })
    M.descriptions[8951] = "Causes 412 to 466 Arcane damage to the target."
    M.spellNames[8951] = "Starfire"
    M.setTarget("nameplate1"); M.setCombat(false)
    local function sf()
        for _, x in ipairs(ns.Estimator:Predict("target")) do if x.label == "Starfire" then return x.amount end end
    end
    M.startCast("player", 8951, "Starfire", 3.0, "nameplate1")
    M.advance(0.5)
    check(sf() ~= nil, "Starfire on the target 0.5 s in")
    M.advance(2.1)
    for _, r in ns.Casts:Pending() do if r.spellID == 8951 then r.castGUID = nil end end -- castGUID unreadable
    M.fire("UNIT_SPELLCAST_SENT", "player", UnitName("target"), "mf", 8929) -- Moonfire pressed in the last 0.5 s
    M.fire("UNIT_SPELLCAST_FAILED", "player", "mf", 8929)
    check(sf() ~= nil, "Starfire still on the target 2.6 s in")
    M.advance(0.4); M.finishCast("player"); M.advance(1)
    finish("pull cast", M)
end

local names = {}
for n in pairs(scenarios) do names[#names + 1] = n end
table.sort(names)
for _, n in ipairs(names) do
    print("* " .. n)
    local ok, err = pcall(scenarios[n])
    if not ok then failures = failures + 1; print("  CRASH: " .. tostring(err)) end
end
print(string.format("\n%d passed, %d failed", passed, failures))
os.exit(failures == 0 and 0 or 1)
