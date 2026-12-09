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
    -- a name the client hadn't loaded yet ("Unknown"): can't be predicted again by name, don't learn it
    if ns.Units.IsUnknownName(name) then return end
    local amount = S.Num(d.amount) or S.Num(sp.totalAmount)
    if not amount or amount <= 0 then return end
    amount = fullAmount(sp, amount, "taken")
    local class = S.Str(d.classification) or "normal"
    local isPlayer = S.Bool(d.isMob) == false or nil
    -- our own damage to ourselves (Life Tap, Hellfire, falling): not an enemy
    if isPlayer and name and ((name:gsub(" ", "-", 1)) == ns.Util.FullName("player") or name == S.Str(UnitName("player"))) then
        return
    end
    if name and name ~= "" and isPlayer then
        -- an enemy player (battlegrounds: often hit us from beyond nameplate range, so never remembered)
        local p = ns.Units:NotePlayerFromMeter(name, S.Str(d.unitClassFilename))
        -- class unknown (secret when their plate was read, not in the meter entry): the class whose spell it is
        if p and not p.class and id ~= MELEE_SPELL then p.class = ns.EnemyPower:ClassOf(id) end
    end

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
        -- also when its spells hit us per the meter: names are secret in instance combat, so castsBy misses it
        -- there (Deadmines 12-09: Defias Evoker's Flamestrike, then "melee 5 x 35 hits")
        local meterSpells = fctx and fctx.spellsBy and fctx.spellsBy[name]
        if (castsBy[name] or meterSpells) and not (fctx and fctx.onlyMelee) then
            ns.Log:Info("learn", "melee", name, "skipped: caster (" .. (castsBy[name] and (castsBy[name] .. " casts")
                or (meterSpells .. " spells on the meter")) .. "), hits not countable")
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
            zone = S.Str(GetRealZoneText()), form = ns.Mitigation:Form(), player = isPlayer }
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
                local fk = "plrfight:" .. pk .. ":" .. id
                local before = ns.store.samples[fk] and ns.store.samples[fk].idx
                ns.Samples:Add(fk, amount, 1, meta)
                -- the fight's length next to its total (same ring slot): caps how many casts fit in it
                local fe = ns.store.samples[fk]
                if fe and type(fe.ring) == "table" and #fe.ring > 0 and fe.idx ~= before then
                    fe.secs = fe.secs or {}
                    fe.secs[fe.idx] = math.floor(fightDuration * 10 + 0.5) / 10
                end
                ns.Log:Info("learn", "plrfight:" .. name .. ":" .. id, spellName or "?", "perFight=" .. amount, "casts not countable")
            end
        end
        local key = "rate:name:" .. name .. ":" .. id
        ns.Samples:Add(key, amount / fightDuration, 1, { name = name, kind = "rate", srcName = name,
            classification = class, player = isPlayer, zone = S.Str(GetRealZoneText()) })
        ns.Log:Info("learn", key, "dps=" .. math.floor(amount / fightDuration + 0.5))
    end
end

--- Is `perCast` believable for one cast of our spell `id`? Reactive spells (Thorns) never are; anything
--- above MAX_TOOLTIP_RATIO x the tooltip is a miscount (procs, missed casts, merged ranks). Logs why not.
local function plausibleOwn(key, id, perCast, name)
    if ns.Priors:IsReactive(id) then
        ns.Log:Info("learn", key, name or "?", "skipped: reactive spell (hits attackers / procs), total / casts isn't one hit")
        return false
    end
    local tip = ns.Casts:OwnTooltipAvg(id) or ns.Priors:TooltipTotal(id)
    if tip and tip > 0 and perCast > ns.Priors.MAX_TOOLTIP_RATIO * tip then
        ns.Log:Warn("learn", key, name or "?", string.format("rejected: %.0f per cast is %.1fx its tooltip %.0f",
            perCast, perCast / tip, tip))
        return false
    end
    return true
end
ns.DamageMeter.PlausibleOwn = plausibleOwn

--- Our own damage: meter total per spell / how many times we landed it this fight = per cast.
--- Our healing: meter HealingDone total per spell / our casts of it = healing per cast.
local function learnHeal(sp)
    local S = ns.Secret
    local id, amount = S.Num(sp.spellID), S.Num(sp.totalAmount)
    -- every heal we cast (direct ones too: Holy Light, Lay on Hands), so the explorer lists them; only
    -- HoTs are drawn (OwnHots). Procs with no cast of their own (casts = 0) are skipped below.
    if not id or not amount or amount <= 0 then return end
    amount = fullAmount(sp, amount, "heal")
    local casts = ns.Casts:OwnCount(id)
    if casts <= 0 and ns.Priors.RANGED_AUTO[id] then
        -- the meter lists wand Shoot (5019) as Auto Shot (75): count every ranged auto we fired
        for rid in pairs(ns.Priors.RANGED_AUTO) do casts = casts + ns.Casts:OwnCount(rid) end
    end
    if casts <= 0 then return end
    local info = C_Spell.GetSpellInfo(id)
    if not plausibleOwn("myheal:" .. id, id, amount / casts, info and info.name) then return end
    ns.Samples:Add("myheal:" .. id, amount / casts, 1, { name = info and info.name, kind = "myheal" })
    ns.Log:Info("learn", ns.Samples:WriteKey("myheal:" .. id), info and info.name or "?", "perCast=" .. math.floor(amount / casts + 0.5),
        "total=" .. amount, "casts=" .. casts)
end

--- One fight's real weapon hit `hit` on mobs of `level`: learned as % of the character sheet, per level band
--- (mob armor) and over all levels. (Player fights never get here.)
--- `mob` (one mob name, all hits on it): also learned per mob name (its own armor, log 12-09: spiders and
--- ghosts took 75-80% of the sheet where the level curve said 56%).
function ns.DamageMeter:LearnWeapon(ranged, hit, level, what, wand, mob)
    local sheet = ns.Priors:SheetWeaponHit(ranged)
    if not sheet or sheet <= 0 then return end
    local kind = wand and "wand" or ranged and "ranged" or "melee"
    local pct = 100 * hit / sheet
    local band = ns.Priors.WeaponBand(level)
    local meta = { name = (wand and "Wand" or ranged and "Ranged" or "Melee") .. " weapon vs armor", kind = "myweap" }
    ns.Samples:Add("myweappct:" .. kind, pct, 1, meta)
    if band then ns.Samples:Add("myweappct:" .. kind .. ":" .. band, pct, 1, meta) end
    if mob and not wand then
        ns.Samples:Add("myweapmob:" .. kind .. ":" .. mob, pct, 1,
            { name = (ranged and "Ranged" or "Melee") .. " weapon vs " .. mob, kind = "myweap", mob = mob })
    end
    -- relative to the armor curve at this level: used at mob levels with no data of their own
    if level and level > 0 then
        local f = wand and 1 or ns.Mitigation:MobArmorFactor(level)
        if f > 0 then ns.Samples:Add("myweapeff:" .. kind, pct / f, 1, meta) end
    end
    ns.Log:Info("learn", "myweappct:" .. kind, what or "?", string.format("hit=%.1f sheet=%.1f -> %d%% band=%s mob=%s",
        hit, sheet, pct, tostring(band), tostring(mob)))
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
            -- boosted stretches of the fight (Bestial Wrath) learned as the plain hit
            amount = amount / (ns.Classes:Call("PetFightMult", fightDuration) or 1)
            ns.Samples:Add("mypet:melee", amount / hits, 1, { name = "Pet attack", kind = "mycast" })
            ns.Log:Info("learn", "mypet:melee", from, string.format("perHit=%.1f total=%d hits~%.1f", amount / hits, amount, hits))
        end
        return
    end
    if id == MELEE_SPELL and amount and amount > 0 then
        -- our melee autos: total / swings counted by the swing timer (on-next-swing abilities are
        -- listed under their own ID and not counted)
        -- dual wield: the meter's one "Attack" total is both hands; weight each hand's sheet by its swings,
        -- so what is learned is a MAIN-hand hit (the off-hand is predicted from it x its own sheet)
        local swings, level, pvp, offSwings, mob = ns.Swing:FightSwings()
        if swings > 0 and not pvp then
            local per = amount / swings
            local mainSheet, offSheet = ns.Priors:SheetWeaponHit(false), ns.Priors:SheetOffHand()
            if (offSwings or 0) > 0 and mainSheet and offSheet and mainSheet > 0 then
                local nMain = swings - offSwings
                per = amount * mainSheet / (mainSheet * nMain + offSheet * offSwings)
            end
            ns.DamageMeter:LearnWeapon(false, per, level, (offSwings or 0) > 0 and "Auto Attack (both hands)" or "Auto Attack", nil, mob)
        end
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
    -- class quirks (Classes/*): Paladin judgements / seal procs are learned by the Paladin module (English names)
    if ns.Classes:Call("LearnMeter", ns.Util.EnName(id) or sname, id, amount) then return end
    local casts = ns.Casts:OwnCount(id)
    if casts <= 0 and sname then
        -- the meter lists some spells under an effect ID, not the one we cast (Consecration): match by name
        local castId, n = ns.Casts:OwnCastIdByName(sname)
        if castId and castId ~= id then
            ns.Log:Info("learn", "my:" .. id, sname, "meter ID -> our cast " .. castId)
            id, casts = castId, n
        end
    end
    if ns.Priors:IsReactive(id) then return end -- Thorns & co: never per cast (plausibleOwn), no log spam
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
        -- shown as "per cast, all targets" (myarea:), never used for one target's bar
        ns.Samples:Add("myarea:" .. id, amount / casts, 1, { name = info and info.name, kind = "mycast" })
        ns.Log:Info("learn", "myarea:" .. id, info and info.name or "?", string.format(
            "area spell: per cast over all targets %.0f (total %d, casts %d), not used for one target", amount / casts, amount, casts))
        -- per cast within 1.5x the tooltip = one target's worth (two targets would be ~2x): also the per target
        -- value the bar uses (Consecration did ~64 on one target vs a 48 tooltip, user 12-03)
        local tip = ns.Priors:ForOwnSpell(id)
        if not (tip and tip > 0 and amount / casts <= tip * 1.5) then return end
        ns.Log:Info("learn", "my:" .. id, info and info.name or "?", "area spell on one target (<= 1.5x tooltip)")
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
    if not plausibleOwn("my:" .. id, id, perCast, info and info.name) then return end
    ns.Samples:Add("my:" .. id, perCast, 1, { name = info and info.name, kind = "mycast" })
    -- weapon-based (Raptor Strike = weapon hit + bonus, Auto Shot = weapon hit): learn the WEAPON part,
    -- shared by every such spell; a % of (bonus + weapon) went wrong whenever the weapon hit was unknown
    -- (not from partial-weapon strikes: Holy Strike's 25% weapon share x4 blows its noise up 4x)
    if ns.Priors:IsWeaponBased(id) and ns.Priors:WeaponMult(id) >= 0.75 then
        local ranged = ns.Priors:IsRangedWeapon(id)
        -- (Holy Strike: bonus + 29% of a weapon hit -> divide the rest back up to a whole weapon hit)
        local w = (perCast - (ns.Priors.RANGED_AUTO[id] and 0 or (ns.Priors:ForOwnSpell(id) or 0))) / ns.Priors:WeaponMult(id)
        if w > 0 then ns.DamageMeter:LearnWeapon(ranged, w, ns.Casts:OwnVictimLevel(id), info and info.name, ns.Priors:IsWand(id),
            ns.Casts:OwnVictimName(id)) end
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

-- Meter totals are per SESSION, and a session can span many of our fights (battlegrounds: the whole match,
-- log 12-02 WSG 80s/548s vs ~10s fights). Learning the running total each fight re-counted earlier fights
-- (enemy rates inflated, ally per second tiny and repeated). So each entry's last total is kept and only
-- the change since the previous read is learned. A new session (shorter than the last read's, or no
-- longer than this fight) starts from zero. An entry first seen in a long session whose start we didn't
-- read (after a /reload mid-battleground) is only remembered: false = "baseline, learn nothing".
local snaps, snapDur, snapStart, fresh = {}, nil, nil, false
--- Track the meter session across reads. A session is identified by its START time (now - duration):
--- a different start = a new session. In groups the meter starts when ANYONE pulls, so a new session is
--- often longer than our fight (Deadmines 69s vs our 34s) and still belongs wholly to this pull: `fresh`.
--- Only a long session we never saw start (after /reload mid-battleground) is a baseline.
local function newSession(dur, fightDuration)
    if not dur then wipe(snaps); snapDur, snapStart, fresh = nil, nil, true; return end -- every read stands alone
    local start = GetTime() - dur
    if not snapStart or math.abs(start - snapStart) > 5 then
        wipe(snaps)
        -- we saw the previous session end, or this one is just our fight: all of it is new
        fresh = snapStart ~= nil or (fightDuration ~= nil and dur <= fightDuration + 4)
        snapStart = start
    else
        fresh = false
    end
    snapDur = dur
end
ns.DamageMeter.SessionFresh = function() return fresh, snapDur end

--- Amount of meter entry `sp` (with overkill) added since the last read; false when first seen in a long
--- session whose start we didn't see, nil when unreadable. `scope` separates meter types / sources.
local function meterDelta(scope, sp, fightDuration)
    local S = ns.Secret
    local id, total = S.Num(sp.spellID), S.Num(sp.totalAmount)
    if not id or not total then return nil end
    local d = sp.combatSpellDetails
    local who = type(d) == "table" and not S.Is(d) and S.Str(d.unitName) or S.Str(sp.creatureName) or ""
    local full = total + math.max(0, S.Num(sp.overkillAmount) or 0)
    local key = scope .. "|" .. id .. "|" .. who
    local last = snaps[key]
    snaps[key] = full
    if last then return math.max(0, full - last) end
    if fresh then return full end
    -- first sight in a session we joined late: its start isn't ours to learn
    if snapDur and fightDuration and snapDur > fightDuration + 4 then return false end
    return full
end
ns.DamageMeter.Delta = meterDelta
ns:On("PLAYER_ENTERING_WORLD", function() wipe(snaps); snapDur = nil end)

--- A view of `sp` whose amounts are only this fight's (`amount`, overkill folded in). amountPerSecond is
--- dropped when it describes a longer session (it would give a wrong active time).
local function fightView(sp, amount)
    local S = ns.Secret
    if amount == S.Num(sp.totalAmount) then return sp end
    local v = setmetatable({ totalAmount = amount, overkillAmount = 0, amountPerSecond = false }, { __index = sp })
    local d = sp.combatSpellDetails
    if type(d) == "table" and not S.Is(d) then
        v.combatSpellDetails = setmetatable({ amount = amount }, { __index = d })
    end
    return v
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
    -- (a session longer than our fight, log 12-01 05:31 / 12-02 WSG: only the change since the last read
    -- is learned, see meterDelta; before that, own damage was skipped and enemy rates double-counted)
    -- this fight's part of each entry (computed once, now: the next read moves the snapshot)
    local amounts, baseline = {}, 0
    for i, sp in ipairs(spells) do
        amounts[i] = meterDelta(typeName, sp, fightDuration)
        if amounts[i] == false then baseline = baseline + 1 end
    end
    local function thisFight(i) return amounts[i] and amounts[i] > 0 end
    if fctx then
        -- fight-wide melee context for hit counting (see learnTaken); only entries that grew this fight
        local onlyMelee, meleeTotal, any = true, 0, false
        for i, sp in ipairs(spells) do
            if thisFight(i) then
                any = true
                if ns.Secret.Num(sp.spellID) ~= MELEE_SPELL then onlyMelee = false else meleeTotal = meleeTotal + amounts[i] end
            end
        end
        onlyMelee = onlyMelee and any
        fctx.onlyMelee, fctx.meleeTotal = onlyMelee and fctx.unreadable == 0, meleeTotal
        -- distinct non-melee spells per source: one spell = all that source's casts were it
        local spellsBy = {}
        for i, sp in ipairs(spells) do
            local sid, d = ns.Secret.Num(sp.spellID), sp.combatSpellDetails
            local who = type(d) == "table" and not ns.Secret.Is(d) and ns.Secret.Str(d.unitName)
            if thisFight(i) and sid and sid ~= MELEE_SPELL and who then spellsBy[who] = (spellsBy[who] or 0) + 1 end
        end
        fctx.spellsBy = spellsBy
        -- this fight's damage per source + ability, for Calibrate (per-hit values from the hit count)
        local entries = {}
        -- our own spell reflected back at us (meter lists US as the source, user 12-06): never an enemy player
        -- to calibrate (pow:plr:<own character> was learned). Flagged `self`: Calibrate counts its hits from
        -- our learned per cast, else the fight is skipped (unknown source)
        local me = (ns.Util.FullName("player") or ""):gsub("-", " ", 1)
        for i, sp in ipairs(spells) do
            local sid, d = ns.Secret.Num(sp.spellID), sp.combatSpellDetails
            local who = type(d) == "table" and not ns.Secret.Is(d) and ns.Secret.Str(d.unitName)
            if thisFight(i) and sid and who and who ~= "" then
                local self = who:gsub("-", " ", 1) == me or who == ns.Secret.Str(UnitName("player"))
                entries[#entries + 1] = { name = who, id = sid, amount = amounts[i],
                    player = not self and ns.Secret.Bool(d.isMob) == false, self = self or nil }
            end
        end
        fctx.entries = entries
    end
    local saved = {}
    for i, sp in ipairs(spells) do
        local id = ns.Secret.Num(sp.spellID)
        local info = id and C_Spell.GetSpellInfo(id)
        ns.Log:Info("fight", typeName, "#" .. i, info and info.name or "?", "id=", sp.spellID,
            "total=", sp.totalAmount, "from=", sp.creatureName)
        if i == 1 and ns.db.debug then dumpTable(typeName .. ".spell1", sp) end
        -- learning (sample writes, logging) runs in the background queue, a few entries per frame
        if learn and thisFight(i) then
            local view = fightView(sp, amounts[i])
            ns.Util.Queue(function() learn(view, fightDuration, fctx) end)
        end
        saved[#saved + 1] = { id = id, total = ns.Secret.Num(sp.totalAmount), from = ns.Secret.Str(sp.creatureName) }
    end
    if baseline > 0 then
        ns.Log:Info("learn", typeName, baseline .. " entries first seen mid-session: kept as baseline, not learned")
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

--- Rank the group by the meter's session totals (battlegrounds: the whole match so far) and save each
--- member's standing: { dmg, heal = rank or nil, n, zone, pvp, match, t }. Ours goes to store.myStanding.
--- `match` = zone + session start, so standings from one match are compared with each other only.
function ns.DamageMeter.Standings(board, sessionType)
    if #board < 2 then return end
    local S = ns.Secret
    local dur = C_DamageMeter.GetSessionDurationSeconds and S.Num(C_DamageMeter.GetSessionDurationSeconds(sessionType)) or 0
    local zone = S.Str(GetRealZoneText()) or "?"
    local _, kind = IsInInstance()
    local now = time()
    local match = zone .. "@" .. math.floor((now - dur) / 60)
    local function rank(field)
        local list = {}
        for _, b in ipairs(board) do if b[field] > 0 then list[#list + 1] = b end end
        table.sort(list, function(a, c) return a[field] > c[field] end)
        for i, b in ipairs(list) do b[field .. "Rank"] = i end
    end
    rank("dmg"); rank("heal")
    local me = ns.Util.FullName("player")
    for _, b in ipairs(board) do
        local st = { dmg = b.dmgRank, heal = b.healRank, n = #board, zone = zone, pvp = kind == "pvp" or nil,
            match = match, t = now, dmgTotal = b.dmg, healTotal = b.heal }
        if b.name == me then
            ns.store.myStanding = st
            -- per character too: the account-wide one showed on whichever character was logged in
            local chars = ns.store.chars or {}
            ns.store.chars = chars
            chars[me] = chars[me] or {}
            chars[me].standing = st
        else
            local p = ns.Units:Ally(b.name)
            if p then p.standing = st end
        end
    end
    ns.Log:Info("learn", "standings", zone, #board .. " players", "me: dmg #" .. tostring(ns.store.myStanding
        and ns.store.myStanding.match == match and ns.store.myStanding.dmg) .. " heal #" .. tostring(ns.store.myStanding
        and ns.store.myStanding.match == match and ns.store.myStanding.heal))
end

--- Allied players (party/raid/battleground): what each of their spells did since the last read (deltas,
--- see meterDelta): "ally:" / "allyheal:" = per second of our fight (kept only for the meter view),
--- "allyfight:" / "allyhealfight:" = the pull's total with its length (`e.secs`, Inspector -> per cast),
--- "allycast:" / "allyhealcast:" = per cast
--- when we counted their casts (party/raid UNIT_SPELLCAST_SUCCEEDED).
local function learnAllies(sessionType, fightDuration)
    local S = ns.Secret
    local n = GetNumGroupMembers and GetNumGroupMembers() or 0
    if n == 0 or not fightDuration or fightDuration < 3 then ns.Units:ResetAllyCasts(); return end
    local types = { { "DamageDone", "ally:", "allycast:", "allyfight:" },
        { "HealingDone", "allyheal:", "allyhealcast:", "allyhealfight:" } }
    local prefix = IsInRaid() and "raid" or "party"
    local me = ns.Util.FullName("player")
    -- per second over the pull: a new group session (someone pulled before us) runs longer than our fight
    local isFresh, sessDur = ns.DamageMeter.SessionFresh()
    local rateSecs = (isFresh and sessDur and sessDur > fightDuration) and sessDur or fightDuration
    -- meter session totals per group member (us too), ranked after the last member is read
    local board = {}
    local function total(guid, typeName)
        local dmType = Enum.DamageMeterType and Enum.DamageMeterType[typeName]
        local ok, src = pcall(C_DamageMeter.GetCombatSessionSourceFromType, sessionType, dmType, guid)
        return ok and type(src) == "table" and S.Num(src.totalAmount) or 0
    end
    ns.Util.Queue(function()
        local guid = S.Str(UnitGUID("player"))
        if guid and me then board[#board + 1] = { name = me, dmg = total(guid, "DamageDone"), heal = total(guid, "HealingDone") } end
    end)
    for i = 1, n do
        ns.Util.Queue(function()
            local unit = prefix .. i
            -- (UnitIsUnit is secret in battlegrounds: "not false" skipped EVERY member there; names decide)
            if not UnitExists(unit) or S.Bool(UnitIsUnit(unit, "player")) == true then return end
            local guid, name, realm = S.Str(UnitGUID(unit)), UnitName(unit)
            name, realm = S.Str(name), S.Str(realm)
            if not guid or not name then return end
            local full = (realm and realm ~= "") and (name .. "-" .. realm) or name
            if full == me then return end
            board[#board + 1] = { name = full, dmg = total(guid, "DamageDone"), heal = total(guid, "HealingDone") }
            local who = ns.Units:Ally(full)
            local learned, perCast, firstSight = 0, 0, 0
            local usage = {} -- [spellID] = this fight's amount (play style spec)
            for _, t in ipairs(types) do
                local dmType = Enum.DamageMeterType and Enum.DamageMeterType[t[1]]
                local ok, src = pcall(C_DamageMeter.GetCombatSessionSourceFromType, sessionType, dmType, guid)
                if ok and type(src) == "table" and type(src.combatSpells) == "table" then
                    for _, sp in ipairs(src.combatSpells) do
                        local id = S.Num(sp.spellID)
                        local amount = id and ns.DamageMeter.Delta(t[1] .. ":" .. guid, sp, fightDuration)
                        if amount == false then firstSight = firstSight + 1 end
                        if amount and amount > 0 then
                            local info = C_Spell.GetSpellInfo(id)
                            local det = sp.combatSpellDetails
                            local pet = type(det) == "table" and not S.Is(det) and S.Bool(det.isPet) or nil
                            local meta = { name = info and info.name, kind = "ally", srcName = full, level = who and who.level,
                                pet = pet }
                            ns.Samples:Add(t[2] .. full .. ":" .. id, amount / rateSecs, 1, meta)
                            -- the pull's total + its length: the Inspector turns it into per cast (casts that fit
                            -- the fight's length and the ability's cooldown/GCD), like enemy players' plrfight:
                            local fk = t[4] .. full .. ":" .. id
                            local before = ns.store.samples[fk] and ns.store.samples[fk].idx
                            ns.Samples:Add(fk, amount, 1, meta)
                            local fe = ns.store.samples[fk]
                            if fe and type(fe.ring) == "table" and #fe.ring > 0 and fe.idx ~= before then
                                fe.secs = fe.secs or {}
                                fe.secs[fe.idx] = math.floor(rateSecs * 10 + 0.5) / 10
                            end
                            -- their whole fight's damage -> spell power (casts must fit the fight: PlayerModel)
                            if t[4] == "allyfight:" and not pet then ns.PlayerModel:NoteFight(full, id, amount, rateSecs) end
                            learned = learned + 1
                            if not pet then usage[id] = (usage[id] or 0) + amount end
                            local casts = ns.Units:AllyCasts(full, id)
                            if casts > 0 then
                                local sane, est = ns.EnemyPower:AllySane(id, full, amount / casts)
                                if sane then
                                    ns.Samples:Add(t[3] .. full .. ":" .. id, amount / casts, 1, meta)
                                    if t[3] == "allycast:" then ns.EnemyPower:LearnAlly(full, who and who.level, id, amount / casts) end
                                    perCast = perCast + 1
                                else
                                    ns.Log:Info("learn", "ally", full, id, "perCast rejected",
                                        math.floor(amount / casts + 0.5), "model=" .. math.floor(est + 0.5), "casts=" .. casts)
                                end
                            end
                        end
                    end
                end
            end
            if who and ns.Spec.NoteUsage then ns.Spec:NoteUsage(who, full, usage) end
            if learned > 0 or firstSight > 0 then
                ns.Log:Info("learn", "ally", full, "spells=" .. learned, "perCast=" .. perCast,
                    "baseline=" .. firstSight, string.format("fight=%.0fs", fightDuration))
            end
        end)
    end
    ns.Util.Queue(function() ns.DamageMeter.Standings(board, sessionType) end)
    ns.Util.Queue(function()
        local unreadable = ns.Units:ResetAllyCasts()
        if unreadable > 0 then ns.Log:Info("learn", "allyCasts unreadable=" .. unreadable) end
    end)
end

local function read(fightDuration, fctx)
    if not C_DamageMeter then
        ns.Log:Warn("meter", "C_DamageMeter not available")
        return
    end
    local sessionEnum = Enum.DamageMeterSessionType
    ns.Log:Info("meter", "SessionType enum:", enumKeys(sessionEnum))
    local sessionType = sessionEnum and (sessionEnum.Current or sessionEnum.Last or 1) or 1
    newSession(C_DamageMeter.GetSessionDurationSeconds
        and ns.Secret.Num(C_DamageMeter.GetSessionDurationSeconds(sessionType)), fightDuration)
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
                -- after melee/casts were learned this fight: they count as known sources
                if fightDuration and fctx then ns.Calibrate:Fight(fctx) end
            end)
            return r
        end)(),
        done = readType("DamageDone", sessionType, learnDone, fightDuration),
        healed = readType("HealingDone", sessionType, learnHeal, fightDuration),
    }
    if fightDuration then learnAllies(sessionType, fightDuration) else ns.Units:ResetAllyCasts() end
    -- reset own cast counts only after the queued learnDone jobs have used them
    if fightDuration then ns.Util.Queue(function() ns.Casts:ResetOwnCounts() end) end
    local log = ns.store.meter
    log[#log + 1] = entry
    while #log > 30 do table.remove(log, 1) end
end

local combatStart
local readToken = 0 -- only the newest scheduled read runs (no double-learning one session)
local lastStart -- start of the fight that just ended (a quick re-entry continues it)
ns:On("PLAYER_REGEN_DISABLED", function()
    combatStart = (ns.Util.combatResumed and lastStart) or GetTime()
    readToken = readToken + 1 -- new pull: cancel a pending read of the previous session
end)
ns:On("PLAYER_REGEN_ENABLED", function()
    local fight = combatStart and (GetTime() - combatStart) or nil
    lastStart, combatStart = combatStart, nil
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

-- v12 cleanup (Config sets the flag; spell tooltips are only readable once logged in): drop own per-cast
-- data of reactive spells, learned as total / casts before plausibleOwn existed (Thorns 417 on a 17 tooltip)
ns:On("ID_LOGIN", function()
    if not ns.store.cleanReactive then return end
    ns.Util.Queue(function()
        local dropped = {}
        for key in pairs(ns.store.samples) do
            local id = tonumber(key:match("^my%a*:(%d+)"))
            if id and ns.Priors:IsReactive(id) then
                ns.store.samples[key] = nil
                dropped[#dropped + 1] = key
            end
        end
        ns.store.cleanReactive = nil
        ns.Samples:ClearCache()
        ns.Log:Info("learn", "v12 cleanup: dropped reactive-spell own data:", #dropped > 0 and table.concat(dropped, " ") or "none")
    end)
end)
