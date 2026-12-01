-- DamageMeter: reads Blizzard's C_DamageMeter per-spell breakdown after combat, for
-- damage TAKEN (incoming learning) and damage DONE (our outgoing spells).
-- This is the sanctioned data source on Midnight/Forever (Details uses it). For now it dumps
-- fields + secrecy so the learner can be designed around real data, and saves readable totals.
local _, ns = ...

local function dumpTable(prefix, t, depth)
    depth = depth or 0
    if type(t) ~= "table" or depth > 1 then return end
    for k, v in pairs(t) do
        if type(v) == "table" and not ns.Secret.Is(v) then
            ns.Log:Info("meter", prefix .. "." .. tostring(k) .. " = {table}")
            dumpTable(prefix .. "." .. tostring(k), v, depth + 1)
        else
            ns.Log:Info("meter", prefix .. "." .. tostring(k) .. " =", v)
        end
    end
end

local function enumKeys(e)
    if type(e) ~= "table" then return "nil" end
    local out = {}
    for k, v in pairs(e) do out[#out + 1] = k .. "=" .. tostring(v) end
    table.sort(out)
    return table.concat(out, " ")
end

ns.DamageMeter = { doneIDs = {} }

--- School of a damage-taken entry: a school field on the meter entry if it has one, else the tooltip.
--- First miss per spell (dev mode) logs the tooltip text + entry fields, to find where Forever keeps it.
local schoolMissLogged = {}
function ns.DamageMeter.SchoolOfEntry(sp, id)
    local S = ns.Secret
    local mask = S.Num(sp.school) or S.Num(sp.spellSchool) or S.Num(sp.damageSchool)
        or (type(sp.combatSpellDetails) == "table" and not S.Is(sp.combatSpellDetails)
            and (S.Num(sp.combatSpellDetails.school) or S.Num(sp.combatSpellDetails.spellSchool)))
    local school = ns.Priors.SchoolFromMask(mask) or ns.Priors:SchoolOf(id)
    if not school and ns.db.devMode and id and not schoolMissLogged[id] then
        schoolMissLogged[id] = true
        ns.Log:Info("meter", "school unknown for", id, "tooltip=" .. tostring(ns.Priors:DescriptionText(id)))
        dumpTable("school-miss." .. id, sp)
    end
    return school
end

local MELEE_SPELL = 6603 -- "Attack"
local ASSUMED_SWING = 2.0  -- mob swing speed is secret in combat; 2.0s is the common default
local READ_DELAY = 5       -- meter totals lag behind combat end (1.5s read got 148, later 507)

--- Learn from one damage-taken entry (one entry per spell+source mob). Confirmed fields (71139):
--- spellID, totalAmount, amountPerSecond, combatSpellDetails = { unitName, classification, amount, ... }.
--- No hit counts. total / amountPerSecond = that source's ACTIVE time (first..last hit), e.g.
--- 144 @ 57.78/s = 2.5s -> 2 swings; 62 @ 3100/s = 0.02s -> 1 swing. GetSessionDurationSeconds is
--- useless (0-2s) and whole-fight length overcounts swings (mobs idle, die, get CC'd).
--- Mob names are secret in instance combat, so melee is stored under two keys:
---   melee:name:<mob>               (browsing / open world)
---   melee:zone:<zone>:<class>      (usable in instance combat: zone + classification readable)
--- Every non-melee spell seen here is remembered as "damaging" (lets Dots tell real DoTs from
--- harmless debuffs like Infected Wound).
--- Meter total for one spell entry, plus what it left out:
---  * damage: overkillAmount (the killing blow's damage beyond the target's remaining health), so a
---    kill doesn't drag the per-cast average down
---  * healing: there is no overhealing field. A heal can't overkill, so a nonzero overkillAmount on a
---    HealingDone entry can only be overhealing and is added back too (unconfirmed: logged in devMode).
--- UNCONFIRMED whether totalAmount already includes overkill; the devMode line shows both to check.
local function fullAmount(sp, amount, what)
    local over = ns.Secret.Num(sp.overkillAmount)
    if not over or over <= 0 then return amount end
    if ns.db.devMode then
        ns.Log:Info("meter", what, "overkill", "id=" .. tostring(ns.Secret.Num(sp.spellID)), "total=" .. tostring(amount),
            "overkill=" .. over)
    end
    return amount + over
end
ns.DamageMeter.FullAmount = fullAmount

local function learnTaken(sp, fightDuration, fctx)
    local S = ns.Secret
    local id = S.Num(sp.spellID)
    local d = sp.combatSpellDetails
    if not id or type(d) ~= "table" or S.Is(d) then return end
    local name = S.Str(d.unitName)
    local amount = S.Num(d.amount) or S.Num(sp.totalAmount)
    if not amount or amount <= 0 then return end
    amount = fullAmount(sp, amount, "taken")
    local class = S.Str(d.classification) or "normal"

    if id ~= MELEE_SPELL then
        ns.store.damaging[id] = true
        local agg = ns.DamageMeter.castAgg
        if agg then
            agg.total = agg.total + amount
            if name and name ~= "" then
                agg.byName[name] = (agg.byName[name] or 0) + amount
                -- damage school per mob, so cast samples get the right defense (armor vs resistance)
                local school = ns.DamageMeter.SchoolOfEntry(sp, id) or "?"
                agg.schools[name] = agg.schools[name] or {}
                agg.schools[name][school] = true
            end
            agg.allSchools[ns.DamageMeter.SchoolOfEntry(sp, id) or "?"] = true
        end
    end
    if not name or name == "" then return end

    if id == MELEE_SPELL then
        -- a mob that cast at us spent the fight casting: its few melee hits can't be counted
        -- (log14: Bloodsail Mage, 40 melee over 29s of Fireballs -> "16 hits of 3")
        local _, castsBy = ns.Casts:EnemyCounts()
        if castsBy[name] and not (fctx and fctx.onlyMelee) then
            ns.Log:Info("learn", "melee", name, "skipped: caster (" .. castsBy[name] .. " casts), hits not countable")
            return
        end
        -- Hit count is unknown. total/amountPerSecond = active time, BUT amountPerSecond is
        -- total / METER session length, which is sometimes bogus (12s fight reported as 314s).
        --  * active time plausible (<= our fight +20%): trust it -> hits by time
        --    (log: 144 @ 57.78/s = 2.5s -> 2 hits of 72; 296 in 6.9s -> 4 hits of 74)
        --  * bogus: fewer of (time capped by fight, total / prior hit) = bigger hits = safer warning
        local aps = S.Num(sp.amountPerSecond)
        local active = (aps and aps > 0) and (amount / aps) or nil
        local plausible = active and (not fightDuration or active <= fightDuration * 1.2)
        local hits, method
        local byWounds = fctx and fctx.onlyMelee and fctx.wounds > 0 and fctx.meleeTotal > 0
        if byWounds then
            -- only melee hit us this fight: every WOUND was a swing that landed
            hits = math.max(1, math.floor(amount / (fctx.meleeTotal / fctx.wounds) + 0.5))
            method = "(by wounds " .. fctx.wounds .. ", avoided " .. fctx.avoided .. ")"
        elseif plausible then
            hits = math.floor(active / ASSUMED_SWING + 0.5) + 1
            method = "(by time)"
        else
            local capped = fightDuration or ASSUMED_SWING
            local byTime = math.floor(capped / ASSUMED_SWING + 0.5) + 1
            local prior = ns.Priors:Estimate("melee", UnitLevel("player"), class)
            hits = math.min(byTime, math.max(1, math.floor(amount / prior + 0.5)))
            method = "(meter time bogus, conservative)"
        end
        local perHit = amount / hits
        local seenMob = ns.Units:Seen(name)
        local armor = ns.Mitigation:PlayerArmor()
        local meta = { name = "Melee", kind = "melee", srcName = name, classification = class,
            level = seenMob and seenMob.level, plevel = S.Num(UnitLevel("player")), armor = armor,
            zone = S.Str(GetRealZoneText()), form = ns.Mitigation:Form() }
        if ns.db.devMode and seenMob and armor then
            local fitted = ns.Priors:FittedMelee(seenMob.level, class)
            local dr = ns.Mitigation:ArmorDR(armor, seenMob.level)
            ns.Log:Info("armor", "check", name, "lvl=" .. seenMob.level, "armor=" .. armor,
                string.format("dr=%.1f%%", dr * 100), "learned=" .. math.floor(amount / hits + 0.5),
                "curve=" .. (fitted and math.floor(fitted * (1 - dr) + 0.5) or "n/a"))
        end
        ns.Samples:Add("melee:name:" .. name, perHit, 1, meta)
        ns.Samples:Add(ns.Samples:ZoneMeleeKey(class), perHit, 1, meta)
        ns.Log:Info("learn", "melee", name, class, "perHit=" .. math.floor(perHit + 0.5),
            "total=" .. amount, string.format("active=%s hits=%d %s", tostring(active and math.floor(active * 10) / 10), hits,
                method))
    elseif fightDuration and fightDuration >= 3 then
        local plr = ns.Units:Player(name)
        if plr then
            -- per enemy player: per cast when their casts of it on us can be counted, else per fight
            local spellName = (C_Spell.GetSpellInfo(id) or {}).name
            local only = fctx and fctx.spellsBy and fctx.spellsBy[name] == 1
            local casts = ns.Casts:EnemySpellCasts(name, id, only)
            local meta = { name = spellName, kind = "player", srcName = name, level = plr.level }
            local pk = ns.Units:PlayerKey(name) -- per spec once known
            if casts then
                ns.Samples:Add("plr:" .. pk .. ":" .. id, amount / casts, 1, meta)
                local school = ns.Priors:SchoolOf(id)
                ns.EnemyPower:Learn(name, plr.class, plr.level, id, amount / casts,
                    ns.Mitigation:DefenseAdjust({ school = school, resist = 0, armor = 0 }, plr.level))
                ns.Log:Info("learn", "plr:" .. name .. ":" .. id, spellName or "?", "perCast=" .. math.floor(amount / casts + 0.5),
                    "casts=" .. casts)
            else
                ns.Samples:Add("plrfight:" .. pk .. ":" .. id, amount, 1, meta)
                ns.Log:Info("learn", "plrfight:" .. name .. ":" .. id, spellName or "?", "perFight=" .. amount, "casts not countable")
            end
        end
        local key = "rate:name:" .. name .. ":" .. id
        ns.Samples:Add(key, amount / fightDuration, 1, { name = name, kind = "rate", srcName = name, classification = class })
        ns.Log:Info("learn", key, "dps=" .. math.floor(amount / fightDuration + 0.5))
    end
end

--- Our own damage: meter total per spell / how many times we landed it this fight = per cast.
--- Our healing: meter HealingDone total per spell / our casts of it = healing per cast.
local function learnHeal(sp)
    local S = ns.Secret
    local id, amount = S.Num(sp.spellID), S.Num(sp.totalAmount)
    if not id or not amount or amount <= 0 or not ns.Priors:OwnHot(id) then return end
    amount = fullAmount(sp, amount, "heal")
    local casts = ns.Casts:OwnCount(id)
    if casts <= 0 and ns.Priors.RANGED_AUTO[id] then
        -- the meter lists wand Shoot (5019) as Auto Shot (75): count every ranged auto we fired
        for rid in pairs(ns.Priors.RANGED_AUTO) do casts = casts + ns.Casts:OwnCount(rid) end
    end
    if casts <= 0 then return end
    local info = C_Spell.GetSpellInfo(id)
    ns.Samples:Add("myheal:" .. id, amount / casts, 1, { name = info and info.name, kind = "myheal" })
    ns.Log:Info("learn", ns.Samples:WriteKey("myheal:" .. id), info and info.name or "?", "perCast=" .. math.floor(amount / casts + 0.5),
        "total=" .. amount, "casts=" .. casts)
end

--- One fight's real weapon hit `hit` on mobs of `level`: learned as % of the character sheet, per level band
--- (mob armor) and over all levels. (Player fights never get here.)
function ns.DamageMeter:LearnWeapon(ranged, hit, level, what)
    local sheet = ns.Priors:SheetWeaponHit(ranged)
    if not sheet or sheet <= 0 then return end
    local kind = ranged and "ranged" or "melee"
    local pct = 100 * hit / sheet
    local band = ns.Priors.WeaponBand(level)
    local meta = { name = (ranged and "Ranged" or "Melee") .. " weapon vs armor", kind = "myweap" }
    ns.Samples:Add("myweappct:" .. kind, pct, 1, meta)
    if band then ns.Samples:Add("myweappct:" .. kind .. ":" .. band, pct, 1, meta) end
    ns.Log:Info("learn", "myweappct:" .. kind, what or "?", string.format("hit=%.1f sheet=%.1f -> %d%% band=%s",
        hit, sheet, pct, tostring(band)))
end

local function learnDone(sp, fightDuration)
    local S = ns.Secret
    local id, amount = S.Num(sp.spellID), S.Num(sp.totalAmount)
    local from = S.Str(sp.creatureName)
    local me = UnitName("player")
    if id == MELEE_SPELL and amount and amount > 0 and from and from ~= "" and from ~= me then
        -- our pet's melee (listed as Attack from <pet name>): per hit = total / (fight time / pet speed)
        local speed = ns.Swing:PetSpeed()
        if speed and fightDuration and fightDuration > 3 then
            local hits = fightDuration / speed
            ns.Samples:Add("mypet:melee", amount / hits, 1, { name = "Pet attack", kind = "mycast" })
            ns.Log:Info("learn", "mypet:melee", from, string.format("perHit=%.1f total=%d hits~%.1f", amount / hits, amount, hits))
        end
        return
    end
    if id == MELEE_SPELL and amount and amount > 0 then
        -- our melee autos: total / swings counted by the swing timer (on-next-swing abilities are
        -- listed under their own ID and not counted)
        local swings, level, pvp = ns.Swing:FightSwings()
        if swings > 0 and not pvp then ns.DamageMeter:LearnWeapon(false, amount / swings, level, "Auto Attack") end
        return
    end
    if not id or id == MELEE_SPELL or not amount or amount <= 0 then return end
    amount = fullAmount(sp, amount, "done")
    -- a channel's hits (Arcane Missiles: meter lists the missile 8419, we cast 8416):
    -- learn damage per second of channeling on the channel's ID
    local parent = ns.Casts:ChannelOf(id)
    local ch = parent and ns.Casts:OwnChannel(parent)
    if ch and ch.casts > 0.2 then
        -- per WHOLE cast: a proc halves the channel, not its damage
        local pinfo = C_Spell.GetSpellInfo(parent)
        local full = amount / ch.casts
        ns.Samples:Add("mychanfull:" .. parent, full, 1, { name = pinfo and pinfo.name, kind = "mycast" })
        ns.Log:Info("learn", ns.Samples:WriteKey("mychanfull:" .. parent), pinfo and pinfo.name or "?",
            string.format("perCast=%d", full + 0.5),
            "total=" .. amount, string.format("casts=%.2f channeled=%.1fs hits=%d", ch.casts, ch.secs, ch.ticks))
        return
    end
    local sname = (C_Spell.GetSpellInfo(id) or {}).name
    local judged = ns.Judgement.SealOfMeterName(sname)
    if judged and ns.Casts:OwnCount(id) <= 0 then
        -- "Judgement of Righteousness": per Judgement cast made with that seal (we cast Judgement, 20271)
        local casts = ns.Judgement:FightJudgements(judged)
        if casts > 0 then
            ns.Samples:Add("myjudge:" .. judged, amount / casts, 1, { name = sname, kind = "mycast" })
            ns.Log:Info("learn", "myjudge:" .. judged, string.format("perCast=%.1f total=%d casts=%d", amount / casts, amount, casts))
        else
            ns.Log:Info("learn", "myjudge:" .. judged, "skipped: no Judgement cast with that seal counted", "total=" .. amount)
        end
        return
    end
    if sname and sname:find("^Seal of") and ns.Casts:OwnCount(id) <= 0 then
        -- seal damage on our melee hits: per hit = total / (auto swings + weapon strikes)
        local swings, _, pvp = ns.Swing:FightSwings()
        local hits = swings + ns.Casts:OwnMeleeStrikes()
        -- without our Judgement of the Crusader's bonus (added back when it is up)
        local jHits, jBonus = ns.Judgement:FightCrusaderHits()
        if ns.Swing.EVERY_HIT_SEALS[sname] then amount = math.max(0, amount - jHits * jBonus) end
        if hits > 0 and not pvp then
            ns.Samples:Add("myseal:" .. sname, amount / hits, 1, { name = sname, kind = "mycast" })
            ns.Log:Info("learn", "myseal:" .. sname, string.format("perHit=%.1f total=%d hits=%d (swings %d)",
                amount / hits, amount, hits, swings))
        end
        return
    end
    local casts = ns.Casts:OwnCount(id)
    if casts <= 0 then
        ns.Log:Info("learn", "my:" .. id, (C_Spell.GetSpellInfo(id) or {}).name or "?", "skipped: no cast of it counted",
            "total=" .. amount)
        return
    end
    local info = C_Spell.GetSpellInfo(id)
    -- Ranks: each rank has its own spell ID. If we also cast OTHER ranks of this spell this fight
    -- (e.g. downranked Frostbolt) and the meter only lists this ID, it may have merged the ranks:
    -- total / casts would blend two ranks into one wrong value, so skip learning this spell.
    if info and info.name and ns.Casts:OwnOtherRanks(id, info.name) and not ns.DamageMeter.doneIDs[id .. ":solo"] then
        ns.Log:Info("learn", "my:" .. id, info.name, "skipped: several ranks cast this fight, meter can't split them")
        return
    end
    if ns.Priors:IsArea(id) then
        -- one cast hits a whole pack: total / casts is several targets' worth (log 13:11 Flamestrike learned
        -- 566 per cast, ~3x one target). The target's own HP drop is secret, so area spells use the tooltip.
        ns.Log:Info("learn", "my:" .. id, info and info.name or "?", "skipped: area spell, meter total covers every target hit")
        return
    end
    local perCast = amount / casts
    -- DoTs cut short (mob died, recast): scale up to the whole cast's damage, which is what the bar shows
    local cov = ns.Casts:OwnDotCoverage(id)
    if cov < 1 then
        if cov < 0.35 then
            ns.Log:Info("learn", "my:" .. id, info and info.name or "?",
                string.format("skipped: DoT ran only %d%% of its damage", cov * 100))
            return
        end
        ns.Log:Info("learn", "my:" .. id, info and info.name or "?", string.format("DoT cut short: %d%% done, per cast %.0f -> %.0f",
            cov * 100, perCast, perCast / cov))
        perCast = perCast / cov
    end
    -- physical spell that only hit enemy players of one armor group this fight: learn that group's armor
    -- as a ratio to our usual per cast, and keep it out of "my:" (that stays the mob baseline)
    local vs = ns.db.pvpArmor and ns.Priors:SchoolOf(id) == "Physical" and ns.Casts:OwnVictims(id)
    if vs and vs ~= "npc" then
        local base = ns.Samples:Get("my:" .. id)
        local mean, n = ns.Samples:Mean("my:" .. id, ns.db.sampleWindow)
        if base and mean and n >= 3 then
            ns.Samples:Add("armor:grp:" .. vs, 100 * perCast / mean, 1, -- percent: samples are whole numbers
                { name = vs, kind = "grouparmor" })
            ns.Log:Info("learn", "armor:grp:" .. vs, info and info.name or "?", string.format("ratio=%.2f", perCast / mean))
            return
        end
        -- no mob baseline yet: store it as a mob-equivalent hit using the class prior
        local f = ns.Mitigation:GroupArmorPrior(vs, ns.Secret.Num(UnitLevel("player")), ns.Secret.Num(UnitLevel("player")))
        perCast = perCast / f
    end
    -- magic spell that only hit enemy players of one class: learn that class's "taken" modifier
    if ns.db.pvpArmor and ns.Priors:SchoolOf(id) ~= "Physical" then
        local cls, lvl = ns.Casts:OwnVictimClass(id)
        if cls then
            local mean, n = ns.Samples:Mean("my:" .. id, ns.db.sampleWindow)
            if mean and n >= 3 then
                ns.EnemyPower:LearnTaken(cls, lvl, perCast / mean)
                ns.Log:Info("learn", "mod:taken:" .. cls, info and info.name or "?", string.format("ratio=%.2f", perCast / mean))
            end
            return -- keep player fights out of the mob baseline
        end
    end
    ns.Samples:Add("my:" .. id, perCast, 1, { name = info and info.name, kind = "mycast" })
    -- weapon-based (Raptor Strike = weapon hit + bonus, Auto Shot = weapon hit): learn the WEAPON part,
    -- shared by every such spell; a % of (bonus + weapon) went wrong whenever the weapon hit was unknown
    -- (not from partial-weapon strikes: Holy Strike's 25% weapon share x4 blows its noise up 4x)
    if ns.Priors:IsWeaponBased(id) and ns.Priors:WeaponMult(id) >= 0.75 then
        local ranged = ns.Priors:IsRangedWeapon(id)
        -- (Holy Strike: bonus + 29% of a weapon hit -> divide the rest back up to a whole weapon hit)
        local w = (perCast - (ns.Priors.RANGED_AUTO[id] and 0 or (ns.Priors:ForOwnSpell(id) or 0))) / ns.Priors:WeaponMult(id)
        if w > 0 then ns.DamageMeter:LearnWeapon(ranged, w, ns.Casts:OwnVictimLevel(id), info and info.name) end
    end
    -- also as % of the tooltip at cast time: the tooltip moves with buffs and mana, and real hits can be
    -- far off it (log22: Arcane Wrath did ~1.5x its tooltip)
    local tip = ns.Casts:OwnTooltipAvg(id)
    if tip and tip > 0 then
        ns.Samples:Add(ns.Priors:RatioKey(id), 100 * perCast / tip, 1, { name = info and info.name, kind = "myratio" })
    end
    ns.Log:Info("learn", ns.Samples:WriteKey("my:" .. id), info and info.name or "?", "perCast=" .. math.floor(amount / casts + 0.5),
        "total=" .. amount, "casts=" .. casts)
end

--- Which of our spells the meter listed separately this read (so ranks it splits are fine).
local function noteDoneIDs(spells)
    local ids = {}
    local byName = {}
    for _, sp in ipairs(spells) do
        local id = ns.Secret.Num(sp.spellID)
        local info = id and C_Spell.GetSpellInfo(id)
        if info and info.name then byName[info.name] = (byName[info.name] or 0) + 1 end
        if id then ids[id] = info and info.name or true end
    end
    -- a rank is "solo" when the meter listed several IDs for its name, i.e. it splits ranks
    -- (collect first: adding keys to `ids` while iterating it with pairs() is undefined in Lua)
    local solo = {}
    for id, name in pairs(ids) do
        if type(name) == "string" and byName[name] > 1 then solo[#solo + 1] = id .. ":solo" end
    end
    for _, k in ipairs(solo) do ids[k] = true end
    ns.DamageMeter.doneIDs = ids
end

local function readType(typeName, sessionType, learn, fightDuration, fctx)
    local dmType = Enum.DamageMeterType and Enum.DamageMeterType[typeName]
    if not dmType then
        ns.Log:Warn("meter", "no Enum.DamageMeterType." .. typeName)
        return nil
    end
    local ok, src = pcall(C_DamageMeter.GetCombatSessionSourceFromType, sessionType, dmType, UnitGUID("player"))
    if not ok or type(src) ~= "table" then
        ns.Log:Warn("meter", typeName, "GetCombatSessionSourceFromType failed:", src)
        return nil
    end
    local spells = src.combatSpells or {}
    if typeName == "DamageDone" then noteDoneIDs(spells) end
    local meterDuration
    if C_DamageMeter.GetSessionDurationSeconds then
        meterDuration = ns.Secret.Num(C_DamageMeter.GetSessionDurationSeconds(sessionType))
    end
    ns.Log:Info("fight", typeName, "total=", src.totalAmount, "spells=", #spells,
        "meterDuration=", meterDuration, "ourFight=", fightDuration)
    if typeName == "DamageDone" and learn and meterDuration and fightDuration and meterDuration > fightDuration + 4 then
        -- the meter's session spans more than our fight (log 12-01 05:31: 14s vs 5.6s, two pulls merged):
        -- its totals include casts we already counted and reset -> per cast 2-3x too high. Skip.
        ns.Log:Info("learn", "own damage skipped: meter session longer than our fight",
            string.format("%.0fs vs %.1fs", meterDuration, fightDuration))
        learn = nil
    end
    if fctx then
        -- fight-wide melee context for hit counting (see learnTaken)
        local onlyMelee, meleeTotal = #spells > 0, 0
        for _, sp in ipairs(spells) do
            local sid, tot = ns.Secret.Num(sp.spellID), ns.Secret.Num(sp.totalAmount)
            if sid ~= MELEE_SPELL then onlyMelee = false elseif tot then meleeTotal = meleeTotal + tot end
        end
        fctx.onlyMelee, fctx.meleeTotal = onlyMelee and fctx.unreadable == 0, meleeTotal
        -- distinct non-melee spells per source: one spell = all that source's casts were it
        local spellsBy = {}
        for _, sp in ipairs(spells) do
            local sid, d = ns.Secret.Num(sp.spellID), sp.combatSpellDetails
            local who = type(d) == "table" and not ns.Secret.Is(d) and ns.Secret.Str(d.unitName)
            if sid and sid ~= MELEE_SPELL and who then spellsBy[who] = (spellsBy[who] or 0) + 1 end
        end
        fctx.spellsBy = spellsBy
    end
    local saved = {}
    for i, sp in ipairs(spells) do
        local id = ns.Secret.Num(sp.spellID)
        local info = id and C_Spell.GetSpellInfo(id)
        ns.Log:Info("fight", typeName, "#" .. i, info and info.name or "?", "id=", sp.spellID,
            "total=", sp.totalAmount, "from=", sp.creatureName)
        if i == 1 and ns.db.debug then dumpTable(typeName .. ".spell1", sp) end
        -- learning (sample writes, logging) runs in the background queue, a few entries per frame
        if learn then ns.Util.Queue(function() learn(sp, fightDuration, fctx) end) end
        saved[#saved + 1] = { id = id, total = ns.Secret.Num(sp.totalAmount), from = ns.Secret.Str(sp.creatureName) }
    end
    return saved
end

--- After all DamageTaken entries are learned: non-melee damage / enemy casts landed on us.
--- Includes enemy DoT ticks too (can't separate them), so it errs high (a safer warning).
--- One known school -> its name and the player's defense against it now; several -> "mixed";
--- none known -> nil. Unknown ("?") entries say nothing either way.
local function schoolMeta(set, meta)
    local only, n = nil, 0
    for s in pairs(set or {}) do
        if s ~= "?" then only = s; n = n + 1 end
    end
    if n ~= 1 then meta.school = n > 1 and "mixed" or nil; return meta end
    meta.school = only
    if only == "Physical" then meta.armor = ns.Mitigation:PlayerArmor()
    else meta.resist = ns.Mitigation:PlayerResist(only) end
    return meta
end

local function learnEnemyCasts(agg)
    local count, byName = ns.Casts:EnemyCounts()
    if count == 0 or agg.total <= 0 then return end
    for name, n in pairs(byName) do
        local dmg = agg.byName[name]
        if dmg and dmg > 0 then
            local meta = schoolMeta(agg.schools[name], { name = "Enemy cast", kind = "enemycast", srcName = name })
            ns.Samples:Add("cast:name:" .. name, dmg / n, 1, meta)
            ns.Log:Info("learn", "cast:name:" .. name, "perCast=" .. math.floor(dmg / n + 0.5), "casts=" .. n,
                "school=" .. tostring(meta.school), "resist=" .. tostring(meta.resist), "armor=" .. tostring(meta.armor))
        end
    end
    local zoneKey = "cast:zone:" .. tostring(GetRealZoneText() or "?")
    ns.Samples:Add(zoneKey, agg.total / count, 1, schoolMeta(agg.allSchools, { name = "Enemy cast", kind = "enemycast" }))
    ns.Log:Info("learn", zoneKey, "perCast=" .. math.floor(agg.total / count + 0.5), "casts=" .. count, "dmg=" .. agg.total)
end

local function read(fightDuration, fctx)
    if not C_DamageMeter then
        ns.Log:Warn("meter", "C_DamageMeter not available")
        return
    end
    local sessionEnum = Enum.DamageMeterSessionType
    ns.Log:Info("meter", "SessionType enum:", enumKeys(sessionEnum))
    local sessionType = sessionEnum and (sessionEnum.Current or sessionEnum.Last or 1) or 1
    local entry = {
        t = time(), zone = GetRealZoneText(),
        version = ns.version, build = ns.build,
        taken = (function()
            -- aggregate is filled by the queued learnTaken jobs, consumed by a job queued after them
            local agg = { total = 0, byName = {}, schools = {}, allSchools = {} }
            ns.Util.Queue(function() ns.DamageMeter.castAgg = agg end)
            local r = readType("DamageTaken", sessionType, learnTaken, fightDuration, fctx)
            ns.Util.Queue(function()
                ns.DamageMeter.castAgg = nil
                if fightDuration then learnEnemyCasts(agg) end
            end)
            return r
        end)(),
        done = readType("DamageDone", sessionType, learnDone, fightDuration),
        healed = readType("HealingDone", sessionType, learnHeal, fightDuration),
    }
    -- reset own cast counts only after the queued learnDone jobs have used them
    if fightDuration then ns.Util.Queue(function() ns.Casts:ResetOwnCounts() end) end
    local log = ns.store.meter
    log[#log + 1] = entry
    while #log > 30 do table.remove(log, 1) end
end

local combatStart
local readToken = 0 -- only the newest scheduled read runs (no double-learning one session)
ns:On("PLAYER_REGEN_DISABLED", function()
    combatStart = GetTime()
    readToken = readToken + 1 -- new pull: cancel a pending read of the previous session
end)
ns:On("PLAYER_REGEN_ENABLED", function()
    local fight = combatStart and (GetTime() - combatStart) or nil
    combatStart = nil
    -- snapshot now: hits after combat ends belong to nothing
    local f = ns.Misses and ns.Misses.fight
    local hits = f and { wounds = f.wounds, avoided = f.avoided, unreadable = f.unreadable } or nil
    readToken = readToken + 1
    local mine = readToken
    C_Timer.After(READ_DELAY, function()
        if mine ~= readToken or InCombatLockdown() then return end
        ns.Util.Queue(function()
            -- the queue pauses in combat: if another pull started meanwhile, "Current" is a different fight
            if mine ~= readToken then return end
            read(fight, hits)
        end)
    end)
end)

ns.DamageMeter.Read = read
