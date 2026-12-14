# WoW Forever addon development — working notes

## Source of truth for abilities (check FIRST, never guess)
- `reference/forever/spells.tsv` = every Forever ability/talent: ID, name, class, tree, kind, rank, tooltip text
  (e.g. Holy Strike = "N% weapon damage plus an additional X to Y as Holy damage"). `reference/forever/classes/*.md`
  per class. Grep it before assuming how any spell works; only when it doesn't say, search the web.

## Target client (verify each beta build)
- WoW Forever runs on the **modern Retail (Midnight) client**, not Classic. Guides describe it as
  "Mainline's 12.1.5-era architecture" with an API "one-for-one" with retail.
- One guide quotes interface number **16001** — unconfirmed. Check in game: `/dump select(4, GetBuildInfo())`
  and put that in `## Interface:` in the .toc.
- Classic/Era addons will not load. Build against the Mainline API only.
- The API changes with every beta build. Re-check anything in this file after a client patch.

## Addon restrictions (the most important constraint)
Blizzard has said Forever uses the **same restrictions as retail Midnight**:
- Combat-relevant data is a **"secret value"**. Addon code can pass it to Blizzard widgets
  (for example `StatusBar:SetValue`, `FontString:SetText`) to *display* it, but cannot read it,
  compare it, do arithmetic with it, or store it.
- In Midnight, `COMBAT_LOG_EVENT_UNFILTERED` is **not delivered to addons**. Assume there is no combat log.
- Unit health, names, creature IDs, and enemy cast spell/target can be secret in combat.
- `UNIT_SPELLCAST_*` events still fire for enemies, but without readable payloads.
- Aura data for units other than the player is heavily restricted.
- Things that are still unrestricted: quest/map/bag/UI-layout addons, anything out of combat, and Blizzard's own
  heal-prediction and damage-meter data.
- Use `issecretvalue(x)` (Midnight API) to guard every read. Never `if hp < x` on a possibly secret value.

## GOAL: damage per hit / per cast (user, 12-03)
- Damage per second and per-fight totals are USELESS to the player as end results. The goal for every source
  (mobs, enemy players, allies, us) is what ONE hit, or more precisely ONE cast, does. Per second / per fight
  data is only raw material to derive per cast (casts per fight capped by cooldown/GCD and fight length,
  model per hit). Never show a /s or /fight number as the answer; store totals with their fight length.
- Allies: `allyfight:`/`allyhealfight:` (total + `e.secs`) since 12-03 -> `Inspector.PerHitRow`; older ally data is
  per second only and shows the faded model hit.

## Midnight limits -> WhatTheDamage workarounds (read before touching combat code)
Observed in game logs unless marked UNCONFIRMED. Details are in the feature sections further down.

| Can't do / can't read (in combat) | What we do instead |
|---|---|
| No combat log (CLEU), so no per-hit amounts or sources | Learn after combat from `C_DamageMeter` totals / our cast counts (Source/DamageMeter.lua). During combat: predict from learned data only |
| Unit health is secret (player, target, party) | Segments are StatusBars fed the secret max HP, so the client sizes them. `UNIT_HEALTH` still FIRES: we use its timing as "a hit landed" |
| `UNIT_HEALTH`/`UNIT_COMBAT` fire for ANYONE's damage (party, DoT ticks, autos) | Each target health change goes to ONE of our hits: oldest missile / our hitscan spell (Fire Blast) / our projectile, by closest expected time. Missiles also need a plausible timing (flight bounds, spacing, mob-movement drift) (Track/Casts `onHealth`, `plausibleHit`) |
| No distance to enemies | `Range:Band`: smallest of OUR spells' ranges that `IsSpellInRange` says true (bands 20/30/far, coarse: 0-20 yd = 0.1-1.1s of missile flight). `rangeSpells` is account-wide: skip other characters' spells (nil) |
| Projectile flight time unknown | Learned per spell and band (cast end -> next target `UNIT_HEALTH`). Missiles: each channel measures its own flight from its hits; hard bounds from its own shortest/longest flights (startup + range/speed) |
| Names, GUIDs, `UnitIsUnit` secret in instance combat | Nameplate FRAMES are comparable: casts/DoTs are tied to `C_NamePlate` frames (`Units:PlateOf`) |
| `UNIT_SPELLCAST_SENT` target name may be secret | Readable name -> `Units:ResolveName`; else pin to the current target at cast start when the spell fits it |
| Enemy cast spell ID / target can be secret | Spell name/mob name fallbacks (`npcSpells`), `targettarget` relation, priors by level |
| Aura reads on others refused while tainted; own HARMFUL auras too in combat (first refusal = no reads until combat ends) | Track our own DoTs/HoTs from our casts (OwnDots/OwnHots), rescan out of combat. Auras read before the refusal (player, target, focus: allies' DoTs, dungeon 12-08) run out on their own timers (`Auras` blockedState); target/focus change or death drops them. DoTs allies apply AFTER the refusal are never seen |
| `UnitArmor`, dodge/parry/block, `GetShieldBlock`, talents may be secret | Cached per shapeshift form / out of combat (`byForm`, saved spec); re-detect on `PLAYER_REGEN_ENABLED` |
| Weapon damage (`UnitDamage`/`UnitRangedDamage`) may be secret | Last readable value cached (`Priors:OwnWeaponHit`) |
| Readable in combat | `GetShapeshiftForm`/`GetShapeshiftFormInfo`, `UNIT_COMBAT` action/flag (WOUND/CRITICAL/RESIST, amount secret), our own `UNIT_SPELLCAST_*` payloads, `C_Item.IsEquippedItemType`. `IsSpellInRange` in combat: UNCONFIRMED |
| Missing on Forever | `GetShapeshiftFormID`, global `IsEquippedItemType`, `LEARNED_SPELL_IN_TAB` |
| Combat drops for a moment mid-pull (REGEN_ENABLED then DISABLED again, log 12-06), meter keeps one session | Re-entry within `Util.RESUME_WINDOW` (5 s = READ_DELAY) continues the fight: `ns.Util.combatResumed` (Core.lua, runs first); per-fight counters (own casts, wounds, swings, judgements, fight start) are kept |
| Alt/auto self-cast: SENT destination name may be unreadable | Unknown destination: helpful spells never count as "on the hostile target" (`relation` checks IsSpellHarmful). `Casts.SelfCast`: the player's self-cast binding (`IsModifiedClick("SELFCAST")`, read at SENT) or CVar `autoSelfCast` with no `UnitCanAssist` target -> a helpful cast goes to "player" (ownDest + OwnHots). OwnHots "friendly" = UnitCanAssist (friendly NPCs can't be healed). In-game readability of both UNCONFIRMED |
| Two of our hits in one frame = ONE target UNIT_HEALTH (log 12-08 Arcane Wrath + first missile): the missile queue ran one behind and learned 1-1.7 s flights | `onHealth`: a cast/hitscan claim also lands the oldest missile when it is within `SAME_FRAME_SLACK` (0.25 s) of its expected flight (no travel learned) |
| A bolt on a mob in melee lands 0.06-0.13 s after cast end, the 0-20 yd band median is ~0.8 s: the "too early = someone else's" rule refused it and the bolt stayed drawn (log 12-09 Arcane Wrath + Fire Blast) | `onHealth`: the too-early refusal is skipped when `Range:Near(unit)` (CheckInteractDistance 10 yd, in-combat readability UNCONFIRMED). Solo, no pet: a missile already past its usual flight may land right after the previous one (lag burst) |
| Two of our hits in one server update = ONE target UNIT_HEALTH, but each gets its own UNIT_COMBAT WOUND (log 12-09 Arcane Blast + Arcane Wrath) | `onHealth`: a missile/hitscan claim also lands our bolt in flight when due or overdue (`alsoBolt`, no travel learned). Solo (`Casts.Alone`): a target WOUND with no UNIT_HEALTH within 0.05 s is handled as a health change |
| Parenting/anchoring our ghost to a nameplate made Blizzard's nameplate code run tainted in combat: ADDON_ACTION_BLOCKED UNKNOWN() ~15/s (log 12-09) | Plate ghosts stay children of UIParent, ANCHORED (SetAllPoints) to the plate health bar. Nameplate geometry can't be measured (`GetLeft`: "Can't measure restricted regions", log 12-09), so following by coordinates is impossible. Anchoring alone not causing the block is UNCONFIRMED. The mock errors on SetParent to a plate. Blocked actions: first one logged per combat + a count at combat end |
| Point-blank rule took a pet/DoT health change at +0.00 s as our Shadow Bolt; the segment dropped before the bolt hit (log 12-14) | `onHealth`: the `Range:Near` exception needs >= `NEAR_MIN_FLIGHT` (0.04 s) after cast end |
| NAME_PLATE_UNIT_REMOVED for ANY plate hid plate:target until the next redraw (log 12-14 BLANK "ghost hidden" 50-140 ms) | plate:target detaches only when the removed plate's health bar is the one it follows (unknown -> detach) |
| Non-damaging harmful spells (Counterspell) were offered as hitscan hit claimants and stole a bolt's landing (log 12-08) | `Casts` `noteHitscan` only for spells whose description says "damage" |
| Pinned (in-flight) segments vs other people's damage | A target UNIT_HEALTH not credited to one of our hits fires `ID_FOREIGN_HEALTH` -> Overlay re-takes the HP snapshot (else the chain + a hardcast behind it lagged) |
| Hitscan spells (no projectile, e.g. Moonfire): their hit's target UNIT_HEALTH often never reaches us, a later one taught a fake 0.5-1.5 s flight (counting a health change "at cast" found 0 of 6, log 12-06) | `Data/SpellSpeed.lua` (GENERATED by `tools/spec/spellspeed.lua` from wago.tools SpellMisc of product `wowf` = Forever): `hitscan[id]` (player abilities, speed 0) never wait for a hit; `speed[id]` projectiles never count as hitscan, and give the flight (distance / speed) until 3 flights are learned. Re-run after a client patch |
| UNIT_COMBAT DODGE/PARRY/BLOCK on the target come from ANY attacker (our pet, groupmates), log 12-06: a pet parry cancelled our Immolate | Misses: those actions only cancel a physical own DoT (`OwnDots:IsPhysical`) and never drop spells in flight; MISS/RESIST/IMMUNE still cancel (a pet MISS can still hit us wrongly) |
| A target MISS right after a melee DoT (Garrote) is usually our auto swing (same moment, log 12-07); SUCCEEDED fires before hit/miss is decided | Target UNIT_AURA still fires in combat with a SECRET addedAuras list: an addition within `Timing:Window("melee:aura")` of a melee own DoT (`d.melee`) = it landed, misses ignored; a miss and no addition by then = cancelled (`OwnDots:Cancel` waits) |
| Absorb shields: `UnitGetTotalAbsorbs` is secret in combat | Overlay: a hidden StatusBar holding the absorb extends right from the HP edge; the damage chain starts at its end, so only damage past the shield reaches HP (log 12-07 Sacrifice) |
| Caster mobs (Deadmines 12-09: Evoker casting every ~10 s at range showed melee between casts, learned 5 x 35 hits) | `Providers/Melee`: a mob that HARDCASTS (UNIT_SPELLCAST_START/CHANNEL_START on its plate) is a caster for the fight: melee only within 10 yd (CheckInteractDistance 3; unreadable = at range, UNCONFIRMED in combat), never while casting or SWING/2 after (replaced the 6 s grace; instants change nothing). Learning: a mob whose spells are on the meter this fight (`fctx.spellsBy`, names secret at cast time) is a caster too, melee not learned |
| Mob heals go to the lowest-health mob (user 12-07), enemy health secret in combat | Enemy heal (tooltip "Heals ... N to M") drawn on the caster only when it is the only hostile plate in combat, else nothing (`enemyHeal`, Providers/Casts) |
| A mob's nameplate leaves the screen for 0.2-1.5 s mid-fight (log 12-10): incoming melee/enemy-player hits were read from plates only, so they vanished from our bar | `Units:AttackerUnits()` = nameplates + target/focus while plateless (Providers/Melee, Players) |
| Same DoT on several targets (BG, log 12-13): the next cast was taken as a refresh, "39% done" scaled per cast x2.5 | `Casts:OwnDotCoverage`: a later cast cuts an earlier one short only on the same known victim (`ownLanded.victim` = destGUID / destPlate) |
| Enemy melee row on our bar blinked every ~0.3 s (BG 12-13, target/plate reads flipping) | `Providers/Melee` holds an attacker 1 s after last seen attacking (`attacksHeld`), dropped on death. Flicker log lines say "(target changed)" when the drop followed PLAYER_TARGET_CHANGED |
| Group heals (Wild Growth "the target and their party") drew only on the target (user 12-13) | `OwnHots`: tooltip "and their party" -> the HoT also on the recipient's party (raid: its subgroup via UnitInRaid/GetRaidRosterInfo; UnitInRange readable false skipped). "Within N yd of target" not checkable; front-loaded tick shape not modelled; in-game UNCONFIRMED |
| SENT names players "Name Surname" (Forever surname = realm), ResolveName stripped only "-Realm": heals resolved to nobody and went to the target at LANDING (BG 12-13 Regrowth) | `Units:ResolveName` also matches the first word for PLAYER units. `ownDest` pins the friendly target at cast start (`rec.startFriendTok/GUID`); OwnHots uses it before self-cast/live target, and a GUID-less "target" pin is void once the target changed (drawn nowhere). Tests cover friendly<->enemy switches with secret names/GUIDs |
| Player frame rect misreported after a character switch | `Overlay` learns the move (`db.rectFix`) + dev `nudge` settings |

Rule of thumb: never assume a value is readable; find an EVENT (timing) or an out-of-combat cache, and prefer
learning from post-combat meter data. Add new findings to this table.

## Tooling
- **Editor:** VS Code + the *WoW API* extension (Ketho's `vscode-wow-api`). It provides LuaLS annotations and
  autocompletion for Mainline. Set its flavor to Mainline.
- **Language server:** LuaLS (sumneko), Lua 5.1 semantics.
- **Linting:** `luacheck` with a WoW globals `.luacheckrc`.
- **Libraries** (embed them in `Libs/`, using the Forever/Mainline builds): Ace3 (AceAddon, AceDB, AceConfig,
  AceConfigDialog, AceGUI, AceConsole), LibStub, CallbackHandler, LibSharedMedia-3.0, LibDataBroker +
  LibDBIcon (minimap button), LibSerialize + LibDeflate (export strings).
- **Packaging:** BigWigsMods `packager` (GitHub Action) uses a `.pkgmeta` file. Publish to CurseForge/Wago with
  the "WoW Forever" game version selected.
- **In-game debugging:** `/dump`, `/fstack`, `/etrace` (event trace), `/tinspect`, BugSack + BugGrabber,
  `/console scriptErrors 1`, `/reload`.
- **API reference:** warcraft.wiki.gg (Mainline pages, plus the Patch 12.0 API changes / secret values pages).
  In-game: `/api` (Blizzard_APIDocumentation).

## Addon folder location
`<WoW install>/_forever_/Interface/AddOns/<AddonName>/`. The flavor folder name may differ; check the install
directory. CurseForge/Wago pick it automatically.

## Confirmed on this machine
- Install: `E:\World of Warcraft\_forever_\`, interface 16001.
- Details ships `parser_nocleu.lua` and uses `C_DamageMeter` (GetCombatSessionSourceFromType(sessionType,
  Enum.DamageMeterType.DamageTaken, guid) -> combatSpells[] {spellID,totalAmount,creatureName,isAvoidable,...}).
  This confirms there is no CLEU and that the damage meter is the sanctioned data source.

## WhatTheDamage addon
- Source: `WhatTheDamage/`. Deploy with `deploy.bat` (copies with robocopy /MIR) or `deploy.bat link` (junction). Then `/reload`.
- Logs, probes and samples are saved in `E:\World of Warcraft\_forever_\WTF\Account\*\SavedVariables\WhatTheDamage.lua`
  (written on /reload or logout). Read that file directly; the user doesn't need to paste it.
- Learning model: during combat, predict from the DB only. Learn from HP deltas when health is readable, and
  from the post-combat C_DamageMeter damage-taken breakdown.
- Module layers: Util (Secret, Log) -> Data -> Config -> Track (Units, Health, Casts, Auras) -> Model
  (Mitigation, Samples, Attribution, Colors, Estimator + Model/Providers/*) -> Source (DamageMeter) -> UI.
- To add a new kind of predicted damage, add a provider file that calls `ns.Estimator:Register{ Collect = ... }`.
- Bars: our own "ghost" StatusBar positioned by coordinates over each Blizzard bar (never anchored to it).
  Segments are reverse-fill StatusBars that get secret max HP straight from the API, so the client
  computes their width. Modules talk through `ns:On/ns:Fire`
  "ID_*" events. Only Util/Secret.lua touches raw secret values.

## Name
- Released as **WhatTheDamage?** (folder/toc `WhatTheDamage`, slash `/wtd`, `/idmg` kept as an alias).
  It was called IncomingDamage until 2026-11-29. Old SavedVariables (`IncomingDamage.lua`) were migrated to
  `WhatTheDamage.lua` with the variables renamed; the old files are left in WTF as a fallback. Old backups
  in `data/backups/` and old logs still use the old name.

## Damage model context (armor, levels, zones)
- Melee samples store the context they were learned in: mob `level` (from `Units:Seen(name)`, remembered from
  nameplates because the meter only gives names), `plevel`, the player's `armor`, `zone`, `classification`.
- Armor: `Mitigation:ArmorDR` uses the **Classic formula, unconfirmed for Forever** (armor/(armor+400+85*L) below 60,
  467.5*L-22167.5 from 60, cap 75%). It applies only to melee. `ArmorAdjust` rescales a sample learned at another
  armor value (shared/seed data). Samples without `armor` (old or own) are used as is. Toggle: `armorModel`
  (Developer > Experimental). devMode logs `armor check` lines (learned vs curve) to validate the formula in game.
- `Seed.meleeCurve[classification] = { perLevel, n }` is fitted by build-seed from samples with level+armor and
  replaces the constant melee prior once n >= 5. The armor formula in build-seed.lua must match Mitigation.lua.
- `npcSpells[mobName][spellID] = tooltip damage` is recorded when an enemy cast has a readable ID. It's the prior
  when the ID is secret but the name isn't. It ships in the seed.
- Readable in combat (log14): `GetShapeshiftForm()` index. Secret in combat: `UnitArmor`, dodge/parry/block chance,
  `GetShieldBlock`. Missing in Forever: `GetShapeshiftFormID`, global `IsEquippedItemType` (try `C_Item.`).
  So armor/avoidance are cached per form index in `WhatTheDamageCharDB.byForm` while readable (`Mitigation:PlayerArmor`).
- Melee hit counts: `ns.Misses.fight.wounds` (UNIT_COMBAT WOUND on player, action readable in combat). If only melee hit
  us, per hit = meter total / wounds. Mobs that cast at us get no melee sample (their few swings can't be counted).
- Forms are keyed by form **spell ID** (bear 5487, cat 768, travel 783; `GetShapeshiftFormInfo` 4th return, readable in
  combat), not the index. `C_Item.IsEquippedItemType("Shields")` works; the global one is missing.
- Damage schools: `Priors.ParseSchool` reads the school from the tooltip. Weapon-based text ("ranged/weapon damage",
  hunter shots, strikes) is Physical, and `weaponBased` means the number is a bonus: enemy prior = bonus + melee
  estimate. Cast samples store `school` ("mixed" if a mob used several) and `resist` or `armor` at learning time.
  `Mitigation:DefenseAdjust(e, level)` applies armor to Physical and resistance (Classic 0.75*R/(5*L), unconfirmed)
  to one magic school; mixed/unknown are unchanged.
- Enemy players: `Units` remembers seen enemy players (`WhatTheDamageDB.players`, by name; GUID stored, but the meter
  only gives names). `Model/EnemyPower.lua`: rank by level + base from the rank's tooltip (minus OUR spell power,
  Forever tooltips include the reader's) + caster spell power x coefficient; weapon abilities = their weapon hit x %
  or + flat bonus. Spell power = level curve (anchored on Forever weapon data, UNCONFIRMED) x class role, blended
  with our own spell power when same class/level. Learned: `sp:plr:<name>` (+1), `mod:done:<CLASS>:<band>` (% of
  estimate they really do: talents/buffs), `mod:taken:<CLASS>:<band>` (% of our mob per cast our magic does to them).
- `Data/SpellRanks.lua` is GENERATED by `tools/spellranks/import.lua` from PrettyTooltip's `Data/SpellParts.lua`
  (MIT, FallenShard; built from the Forever client tables). Re-run it after a client patch. Class mapping is ours.
- Sharing: `Source/Share.lua` (AceComm + LibSerialize + LibDeflate, prefix `WTD1`, protocol `PROTO`). It sends only
  entries we learned (`e.own`, or unflagged old ones), and skips `my`/`tick:`/`armor:grp:`. Received values are stored
  per sender in `e.peers[sender] = {r, t}` and never replace our ring. `Samples:ComputeMean` blends them: they halve
  in weight every 14 days, starter data counts as 30 days old, and their weight is capped at
  (window - own n) x 0.5, so they drop out once our own data fills the window.
  The first own `Add` on a seeded/shared entry starts a fresh own ring (starter values move to `peers["(starter data)"]`).
  Receive limits (bad actors): 64 KB and 600 keys per message, 60 msgs / 600 KB per sender per 10 min (then blocked
  for the session), 200 msgs total per 10 min, 10000 new keys per sender per session, one message decoded per frame.
  Whispers only from friends/guild/group/share partner unless `share.accept.strangers`.
  Nothing is sent in combat, and received data is processed after combat. Addon-message limits in Midnight
  instances are UNCONFIRMED.
- Meter names players "Name Surname"; we save "Name-Surname" (`Units` lookup handles both, log 12-02 WSG). Enemy players
  the meter reports (`isMob=false`, `unitClassFilename`) but we never saw on a plate are saved without a level
  (`Units:NotePlayerFromMeter`). Allies (party/raid/BG, friendly plates) go to `WhatTheDamageDB.allies`; after each fight
  their meter DamageDone/HealingDone per spell is learned per second of the session as `ally:`/`allyheal:<name>:<id>`
  (Explorer "Allied players", not shared). Per-guid meter queries for group members: UNCONFIRMED.
  Ally casts are counted from party/raid UNIT_SPELLCAST_SUCCEEDED (readable ID in BG combat UNCONFIRMED, logged
  `allyCasts unreadable=N`): when the meter session is this fight, per cast = `allycast:`/`allyhealcast:`, and
  spell-power spells solve `sp:ally:<name>` (`EnemyPower:LearnAlly`). Explorer Predicts for allies =
  `EnemyPower:AllyEstimate` (tooltip base + learned SP, else the class/level gear guess).
  Guards: a measured ally per cast outside 1/3..3x the model is dropped (`AllySane`, miscounted casts); ally SP is
  capped at 3x the gear guess + 50; Samples' own median outlier guard (0.5-2x, after 4 samples) applies on top.
- Gear curves (EnemyPower, player data 2026-12-02, other levels interpolated/UNCONFIRMED): spell power (sheet) ~250 at
  level 45 for a pure caster (user 12-07; inspected item SP reads ~0.6x the sheet), healing power = 1.4x spell power, attack power ~350 at 40. Weapon hit prior = (0.75 x level weapon dps
  + AP/14) x 2.8 s (replaced the mob-melee x class multiplier guess; affects enemy players too).
- Meter sessions can span many fights (battlegrounds: the whole match). `DamageMeter` keeps each entry's last total
  (`meterDelta`, per type/source/spell/name) and learns only the change since the previous read; a session no longer
  than the fight starts fresh; an entry first seen mid-session (after /reload in a BG) is a baseline only.
  Applies to taken, done, healing and allies (before 12-02: enemy rates re-counted earlier fights, v11 dropped ally:).
- Samples from player sources carry `player = true`; `build-seed` skips them, plr/ally keys, names in the SV's
  players/allies and `tools/seed/exclude-names.txt` (players learned before the flag). Never ship player names.
- Meter standings (`DamageMeter.Standings`): after each group fight everyone (us too) is ranked by the meter's session
  totals for damage and healing; saved as `allies[name].standing` / `store.myStanding` = { dmg, heal, n, zone, pvp,
  match = zone@session start, t }. In battlegrounds the session is the match, so the last read = final standing.
  Inspector Allies tab sorts by it (newest match, best rank) and shows "#2 dmg" / "top 2 damage of 10 in WSG".
- Mind control (user 12-08): a charmed (`UnitIsCharmed`) or same-faction (`UnitFactionGroup`) attackable player is never noted as an enemy; at login a `players` entry that is also in `allies` and has no enemy data is dropped (was: groupmates with a standing only).
- UnitIsUnit(x, "player") is secret in battlegrounds: compare names (`Util.FullName`) to tell us apart.
- Meter sessions in groups start when ANYONE pulls (Deadmines 12-02: 69s session vs our 34s fight). Sessions are
  told apart by start time (now - duration, >5s apart = new); a new session is learned whole (`fresh`), only one we
  joined late without seeing it start (after /reload) is a baseline. Ally per second uses the session length then.
- Party/raid UNIT_SPELLCAST_SUCCEEDED in instance combat: barely delivered (5-20 per fight for 4 players, log
  12-02), so ally per-cast counts don't work there; allies have per second + model per hit only.
- Calibration (`Model/Calibrate.lua`): enemy players' casts can't be counted in battlegrounds, but hits on US can
  (Misses.fight.wounds). Per fight: k = sum(meter total_i x hitsPerCast_i / model_i) / (wounds - hits of known
  sources); model_i = EnemyPower:Raw after our armor/resist (`Cal.Defense`), hitsPerCast = 1 direct + DoT ticks,
  ranged autos = one ranged weapon hit. Learned per player as `pow:plr:<name>` (%) only when they were the only
  unknown source; 0.2 <= k <= 5; unreadable hits / unknown sources -> fight skipped (`calib` log lines).
  `EnemyPower:Estimate` uses the factor instead of the class DoneMod. Inspector shows their per-fight abilities as
  per cast "calibrated" rows. UNCONFIRMED: one UNIT_COMBAT WOUND per DoT tick.
- Own per-cast sanity (`DamageMeter` `plausibleOwn`, my: and myheal:): reactive spells (`Priors:IsReactive`, tooltip
  "attackers", "hits the caster", "strikes a "... Thorns, Lightning Shield, Retribution Aura) are never learned per
  cast; anything > `Priors.MAX_TOOLTIP_RATIO` (4) x the tooltip is rejected with a warning. v12 drops old reactive data.
- Holy Strike's weapon share is Holy (user, 12-03): `Priors:WeaponSchool(id)` = the "as <School> damage" of an
  "N% weapon damage" tooltip (only Holy Strike), its SchoolOf is Holy too, and `OwnWeaponHit(..., magic)` divides the
  mob armor factor back out. No Forever paladin tooltip scales with both AP and SP (only Death Mark, Revenge).
- The meter can list our spell under an effect ID (Consecration: cast 26573, meter 1280345): with no cast of the
  meter ID, `Casts:OwnCastIdByName` maps it to the one cast ID of that name this fight. Area spells are learned as
  `myarea:<id>` (per cast summed over all targets; Inspector only, never used for a target's bar).
- Inspector sections (`Breakdown`, classes only): Generic (autos 6603, RANGED_AUTO, pet, weapon %, anything not in
  the class's trees: trinkets/potions/procs), then one per talent tree via `Data/SpellTrees.lua` (GENERATED by
  `tools/spec/spelltrees.lua`: talent descriptions naming the ability, then its school, then heals -> healer tree,
  plus a small MANUAL list), then "Older ranks and weapons" (non-best ranks: highest rank level wins, then newest;
  `(older data)` rows). Order in a section: seen/calibrated before predicted, damage before heals, long area
  channels (`Inspector.IsLongChannel`) last, then biggest first. Mobs keep Damage/Healing/Predicted.
- Per hit for people (`Inspector.PerHitRow`): per-fight rows -> each saved fight / round(fight / model hit), "~",
  full colour (`estimated`); per-second rows -> model hit, faded (`modelOnly`). One row per ability (hit > fight >
  rate), the other measures in `others` (tooltip). `EP:Raw` falls back to the tooltip (+ weapon hit) for spells
  missing from SpellRanks (hunter shots, autos); direct-only ones x `EP:OwnTooltipRatio` (our myratio by spell name,
  n >= 3, 0.5-3x). plrfight samples keep the fight length per ring slot (`e.secs[idx]`); casts per fight are capped
  at 1 + secs / `EP.CastInterval` (max of cooldown, cast time, 1.5 s GCD; ranged autos 2 s).
- Other players' next hit (`Model/Providers/Players.lua`, `ns.PlayerHits:Next(kind, name, class, level)`, cached 20s,
  wiped after combat): main damage ability = biggest learned per fight > per second > per cast; amount = learned per
  cast, else AllyEstimate / EP:Estimate. Allies -> the mob they target (UnitIsUnit, else plate frames; target's plate
  skipped); enemy players (nameplates, UnitIsPlayer) -> player/party/raid unit they target (UnitIsUnit only: secret
  in BGs/instances = nothing drawn, UNCONFIRMED how often). Units casting are skipped (casts provider). Mob melee
  skips enemy players we have data for. Settings `showAllyHits`, `showEnemyPlayerHits` (also gates enemy casts on party frames).
- PLAYER MODEL (`Model/PlayerModel.lua`, user 12-04: everything feeds the player model, estimates read it):
  spec (`Units:SpecOf`: players or allies; `Spec:TokenForSpell` = Classic SIGNATURE list first ("n<Spec>"), then ANY
  talent of the class via `ns.TalentSpells` (generated in SpellTrees.lua) -> "r<tree>"; allies detected too) ->
  default build (`PM:DefaultBuild`: the tree's talent effects (class file), level order, full rank, points = level-9;
  UNCONFIRMED) -> per-SPELL multipliers (`PM:TalentMult` direct/periodic; dmg/heal/periodic/crit x0.5 (weapon x1)/
  critbonus x CRIT 10%). TalentMods is GENERATED by `tools/spec/talentmods.lua` (rules over max-rank descriptions;
  conditional effects skipped; prints unparsed damage talents). `EP:Raw` applies talents; `EP:Estimate` skips the
  class DoneMod/Calibrate scale when a profile exists; Learn/LearnAlly divide talents out before solving SP.
  Gear (`Track/Inspect.lua`): out of combat NotifyInspect on group/target/mouseover (CanInspect, every 30 min, one per
  3 s) -> item stats (GetItemStats keys + equip-effect tooltip text, max of the two) -> `p.gear` {sp, heal, ap, mhdps,
  rdps, ilvl}; gear.sp is the SpellPower prior, gear.heal the healing power, gear dps the weapon dps. UNCONFIRMED on Forever.
  Time budget (allies only): `PM:NoteFight` from allyfight -> `SolveBudget`: SP where sum(total_i/perCast_i(SP) x
  `EP.CastTime`_i (cast/channel time, min GCD; NOT cooldowns)) = busy share x fight secs. Busy per class from
  `tools/sim/backtest.lua` (our own logs: real casts x cast time / ourFight; 147 fights 12-04: Mage 0.73, Warlock 0.34,
  Paladin 0.18, Hunter 0.20, others 0.5 UNCONFIRMED; one fight's per cast typically off x1.47, averaged over fights);
  re-run it when more data exists; area/autos/heals out; skipped when idle (lower bound) or impossible.
  -> `sp:ally:` sample (`a.spFrom.budget`). Inspector "Stats and talents" button -> `PM:Page` sections drawn like the game's character stats pane (`Inspector:DrawModel`: gold headers, striped label/value rows, tooltips, two columns; `PM:Describe` = flat text for tests).
- Spec CONFIDENCE (user 12-07: assumptions over guarantees): `Units:SpecOf` -> token, conf 0-100, source. Talent
  spell seen = 95 (`Spec.CONF_TALENT`); play style (`Spec:NoteUsage`, meter damage+healing per ability -> SpellTrees
  tree, allies only, fades 0.8/fight) = lead share x (fights+1)/5, assumed from 35. Own: `Spec:Confidence()`.
  Show with `Spec:LabelConf` ("Feral (60% sure)").
- Stats per class (`EP.ROLE_SP`/`ROLE_AP`): SP only when ROLE_SP > 0 (hunter/warrior/rogue 0: their "s" rank
  coefficients, e.g. Black Arrow, get no SP); AP shown when AP_ROLE >= 0.5 (`EP:AttackPower`: learned melee hit ->
  (hit/speed - dps) x 14, else gear ap + half the level guess, else guess). `PM:Crit` = base 5% + assumed "all" crit talents
  (user 12-04: vanilla crit is base + talents until 60, then gear-dependent, not modelled); for future use (not in estimates yet).
- UI RULE (user 12-04): no explanations of our inference math inside the addon; facts only (values + short source).
  The ability tooltips are the only detailed view.
- Standings show only the role's rank (`Inspector.StandingRole`): healing >= 50% of dmgTotal+healTotal = healer.
- Hover preview (`UI/AbilityTooltip.lua`, user 12-07: NOT tooltip text): hovering our spell (Spell tooltip
  post-call, `Tip.IsOurSpell`: IsPlayerSpell misses talent/override spells (log 12-08 Arcane Blast/Wrath), so also IsSpellKnownOrOverridesKnown, C_SpellBook, learned my:; #showtooltip macros (user 12-08) never reach the post-calls with an id: hooksecurefunc(GameTooltip, "SetAction") -> `Tip.ActionSpell` (GetActionInfo macro -> GetMacroSpell), plus an AllTypes fallback; ends on GameTooltip hide / item / unit tooltip) -> provider "hoverpreview" draws one
  cast (seg.preview) on the target frame/plate/its group frame: harmful+attackable -> OwnSpellEstimate + DoT part
  (Classes DotParts); helpful -> max(myheal:, tooltip) or OwnShield on an assistable target, else on player.
  Items (Item post-call): `Tip.ParseItemHeal` on the "Use:" line (else the item spell's description): bandage
  "Heals N damage over" -> friendly target else us; "N to M health" / "N life" -> us; mana-only -> nothing.
  Memo 0.2 s. Setting `abilityTooltip`. Group frame match uses UnitIsUnit (secret in instances: then not drawn).
- Channeled heals (bandages: First Aid "Heals 144 damage over 6 sec.", log 12-07 parsed as a DoT): Priors treats
  "Heals N damage" as a heal (HoT, no direct); Providers/Casts draws total x time left / duration on `rec.destTok`
  while channeling; OwnHots skips channels (they break on damage).
- Mana (`Model/Mana.lua`, user 12-07) -> our mana bar (`Overlay` key "power:player", `o.power`, mirrored from
  PlayerFrame ManaBarArea.ManaBar / PlayerFrameManaBar; `Overlay:UpdatePower`): gains right of the mana edge
  (colors.manaGain), the hovered spell's cost left of it (manaCost, C_Spell.GetSpellPowerCost). Regen effects from
  tooltips ("mana regeneration ... by N%", Evocation 1500%, Innervate 400%) = what they ADD (`Mana:ExtraRegen`:
  base x (1+N/100) - the rate we get anyway: casting rate in combat, base out of combat) x seconds left; the base is
  NOT re-read while a boost runs (log 12-09: GetManaRegen likely includes the buff -> Innervate ~25x; a `regen during
  a xN boost reads` line says whether Forever includes it): Evocation = our channel, Innervate = our cast on us (destTok player / no friendly
  target) or an out-of-combat aura scan. Drinking: SUCCEEDED of a spell "N mana over S sec" -> total x time left, dropped when its aura is gone (out-of-combat scan). Evocation description has no duration (log 12-08): `secsOf` reads "N sec cast" from C_TooltipInfo.GetSpellByID. Hover: items "N to M mana" / any "N mana" (drinks "1344.6 mana over 27 sec", food+drink), Life Tap "into N Mana". Regen never read (cast within 5 s): Classic spirit fallback (13 + spirit/4) per 2 s. `mana hover` log lines show gain/cost/regen. Setting
  `manaPrediction`. UNCONFIRMED: GetManaRegen / UnitPower in combat, mana bar path, Forever item wording.
- What to predict = grid `profile.show[row][col]` (user 12-07), read ONLY via `ns.Show(row, col)`. Rows = SOURCE
  (`Config.SHOW_ROWS`: player, pet, party, raid, allies = ungrouped friendly players, enemies; `Units:SourceRow(unit)`),
  cols = casts/autos/dots/hots. `Config.SHOW_DONE` = cells implemented (others greyed in Options). Migration v14 moved
  the old showMy*/showHots/includeMelee/showEnemy* keys in. `showAllyHits` (guessed next hit) stays a separate switch.
  Incoming grid `profile.showOn` (`ns.ShowOn`, `Config.SHOW_ON_DONE`): RECEIVER row = `Units:SourceRow(unit being drawn)`,
  applied centrally at the end of `Estimator:Predict` with `Config.SegmentCol(seg)` (seg.col, else by kind). Drawn only
  when both grids allow it.
- Not done yet: enemy heals (imported, unused), pet abilities.

## Class modules (user 12-07)
- RULE (user 12-08): EVERYTHING specific to one class lives in `Classes/<Class>.lua`, so it is easy to find:
  `PROFILE` (armor type, spellPower / attackPower roles, busy, base60 stats, signature spells; `Classes:Define`
  copies them into EnemyPower.ROLE_SP/ROLE_AP, Mitigation.CLASS_GROUP, PlayerModel.BUSY_CLASS/BASE60, Spec.SIGNATURE,
  which are empty in their own files), the generated "talent trees" and "talent effects" blocks (between
  `BEGIN/END GENERATED` lines, written by tools/spec/talenttrees.lua and talentmods.lua via tools/spec/classfile.lua,
  -> `Classes:SetData` -> ns.TalentTrees / ns.TalentMods), mechanics hooks, and its Exceptions entries (Bloom in
  Druid, Ignite in Mage; Model/Exceptions.lua loads before Classes). Data/TalentMods.lua, Data/TalentTrees.lua and
  Model/Exceptions/ are gone. Shared, not per class: Data/SpellTrees.lua, SpellRanks.lua (large spell tables).
- One module per CLASS for its quirks, never per spell: `Classes/<Class>.lua` registered with
  `ns.Classes:Define("PALADIN", mod)`. Core code calls generic hooks through `ns.Classes` (`Call(name, ...)`,
  `MeleeBonus(unit)`, `SpellBonus(id, unit)`): CastEstimate, MeleeBonus, SpellBonus, OnMeleeHit, LearnMeter,
  Refresh. The player's class module answers; other classes answer nothing. Swing/DamageMeter/Providers must
  not name class mechanics (seals, judgements) directly. Other units' class quirks: `Classes:For(unit)` (not yet).
- Every class has a module (user 12-08). Shared: `Classes/Finishers.lua` (combo-point rows + "each extra point of
  rage/energy into N" excess, resource read before the drop, `myfin:<id>`; Rogue/Druid/Warrior modules inherit it
  via `setmetatable(__index = ns.Finishers)`), `Classes:Consume(tracker, unit, match)` (drop our DoTs/HoTs a spell
  eats), `Classes.UnitKey`, `Classes.SpellPower(school)`, hooks `OnCastLanded(rec)` (ID_CAST_LANDED) and
  `HealEstimate(id, unit)` (AbilityTooltip Tip:Heal). Warlock: Shadow and Flame +4%/rank Shadow (after Conflagrate) / Fire (after Shadowburn) for 20 s via the
  `SpellMult(id, unit)` hook (own direct estimates + DoT ticks). Druid: Swiftmend (heal = the HoT's whole total; does NOT consume it on Forever despite the tooltip, user 12-08).
  Warrior: Execute. Warlock: Conflagrate eats Immolate unless Shadow and Flame.
  Talents in class modules: each lists the ones it reads in `mod.TALENTS` (tests: `Classes:CheckTalents` against the talent trees block: `talents[name] = { node, max, level }`); rank via `Classes:Talent(name)`: saved node
  ranks (`chars[me].talents`, ALL nodes, PlayerModel:ReadOwnTalents; read but absent = 0), else live node, else full
  rank when our spec is that tree and level allows (assumed). Number-only talents: the "talent effects" block. Hunter: one Sting per hunter. Shaman: weapon imbues as
  MeleeBonus (`myimbue:<name>` = meter total / swings; WhatTheDamageCharDB.imbue). Priest: SW:D backlash drawn on
  our bar (cast pending or hovered). Mage: Winter's Chill stacks per target -> Cone of Cold (per-stack reading and
  15 s UNCONFIRMED).
- Rogue (`Classes/Rogue.lua`, user 12-07): finishers = tooltip per-point rows ("N point(s): X-Y damage" / "N damage over
  M secs") at our combo points (UnitPower ComboPoints, else GetComboPoints; the count before a drop kept 1 s since cast
  events may come after it). Learned `myfin:<id>` = meter total as % of the summed rows of this fight's casts. Hooks
  `DotParts` (Rupture total/length into OwnDots, `d.total`; hover preview). "Attack Power" in a tooltip no longer
  means weapon-based (it made Garrote/Eviscerate weapon strikes). Readability of combo points in combat UNCONFIRMED.
- DoT tick interval (`Priors:TickInterval`): override, else tooltip duration / `SpellRanks.byId[id][5]` ticks (Agony,
  Fireball burn, Holy Fire, Insect Swarm 2 s; Mind Flay, Starshards 1 s), else 3 s. Ramping DoTs (tooltip "slowly at
  first" / "builds up": Agony): ONE tick shape for everything = `Priors:TickWeight` / `RemainingShare` /
  `IsRamping` (Classic thirds at 0.5x/1x/1.5x, UNCONFIRMED), used by Providers/Dots (auras), Providers/OwnDots and
  Casts' per-cast learning (replaced name-matched "Agony" copies). Aura `points` is the CURRENT tick, so per tick x
  ticks left collapsed for ramps (log 12-08: 70 -> 35): ramps use tooltip total x remaining share.
- Talent effects beyond % damage (user 12-08), all in the "talent effects" block of each class file (generator `tools/spec/talentmods.lua`, with node IDs):
  `stat` (+% Intellect...), `power` (sp/heal/ap = % of Intellect/Spirit/level: Champion of the Light, Careful Aim,
  Predatory Strikes), `dur` (+N sec: Nature's Splendor, Blood Splatter, Imp. SW:P, Call of Flame). `PM:Build(name)` =
  our characters' ranks read from talent nodes (`chars[name].talents`, out of combat) else the spec's default build.
  `PM:Stats` = class base (PROFILE.base60, Classic, UNCONFIRMED) + inspected item stats (gear.int...) x talent %, our own =
  character sheet (`gear.sheet`). `PM:TalentPower` is added to inspected gear sp/heal/ap in EnemyPower (not to the level
  curve: it was fitted on sheet values). Durations: `Priors.DurationBonus` hook (our talents) -> `Priors.Extend` (tooltip
  base vs already lengthened decided by SpellRanks tick count; `baseDot/baseOver` kept for EP:Base and TickInterval);
  others via `PM:TalentMult` periodic x (base+N)/base. Rupture rows extended in Rogue `DotParts`.
- Death Mark (`Classes/Rogue.lua`, class hook `Collect` -> provider "class"): mark on cast (points, tooltip row
  "N% stored, M damage cap", else the reference formula with AP/crit), our hits on the marked target stored (direct
  casts, melee hits, own DoTs x2 as they tick), drawn as one "Death Mark" hit until the 6 s burst. Learned `mydm` =
  meter total % of predicted. Rendered tooltip wording UNCONFIRMED.
- Crits (user 12-09): target UNIT_COMBAT flag "CRITICAL" IS readable in combat (SV 12-09: 272 lines). `Track/Crits.lua` ->
  ID_OWN_CRIT(kind, id, hand): our swing (Swing:TargetCombat now returns the hand) or our cast due to land then
  (cast end + Timing:Flight, result window). Class hooks OnCrit / OnTargetCombat / DotBonus / PetBonus / PetFightMult.
  `OwnDots:AddEffect` = talent DoTs without a cast (Ignite rolls, Deep Wounds, Lacerating Strikes). Wrack = 2x tick
  speed of Corruption/Siphon Life/Bane of Agony while channeled (channels never reach OnCastLanded: CHANNEL_START).
  Overload: faded half bar, kept until a 2nd target hit / instant same-name cast after landing, else deleted (logs
  "overload seen/none"). Spearing Strike mounted targets: not detectable.
- spells.tsv + classes/*.md descriptions are built from the LIVE CLIENT tables since 12-09 (user: Wowhead's 11-03 text
  was outdated, Wrack). `python tools/reference/apply-client.py <wago csv dir>` (tables in tools/reference/clientdata.py,
  https://wago.tools/db2/<Table>/csv?build=<wowf build>) renders the templates: talents per rank from the rank curves
  (TraitDefinitionEffectPoints -> CurvePoint; no curve = template x rank), abilities at level 60 (MaxLevel cap,
  whole numbers). Originals kept as spells-wowhead-2026-11-03.tsv / classes-wowhead-2026-11-03/. Then re-run
  tools/spec/talentmods|talenttrees|spelltrees.lua. `diff-client.py` -> client-diff.md (what changed);
  `check-coefs.py` = SpellRanks coefficients vs client (12-09: 588 match). Re-do all of it after a client patch.
- OTHER CLIENT LANGUAGES (user 12-09): `Priors.ParseText` (English words) is the ONE parser; non-English clients
  (`GetLocale`) read our spells' tooltips by number order via `Data/SpellText.lua` (GENERATED: `python tools/locale/slots.py
  <enUS wago dir> deDE=<dir> ...` (localized Spell.csv: wago `&locale=deDE`) -> slots.tsv, then `tools/locale/build.lua` runs
  ParseText on each English template with test numbers to learn which slot feeds which part; other languages = slot order).
  `Data/SpellTextParse.lua` (`ns.SpellText:Parse`): count must match the template (else nil), durations/literals fixed from
  the table. `tools/locale/check.lua` (test.bat) compares both readers on spells.tsv (12-09: 770 same; ~12 diffs are ENGLISH
  parser decimal misreads, "57.6 damage" -> 6).
  NAMES: class/spec/talent code compares ENGLISH names via `ns.Util.EnName(id)` (Data/SpellNames.lua, GENERATED by
  `python tools/locale/names.py <enUS wago dir>`: player spells + their triggered spells + meter-only names (Judgement of,
  Seal of, imbue attacks...)); `ns.Util.EnIds(name)` for name -> IDs (Spec:Has). Meter names reach LearnMeter as EnName(id).
  Use SpellName only for DISPLAY. Spearing Strike: translated UnitCreatureType table (UNCONFIRMED).
  SENTENCES: every tooltip read goes through `Priors:DescriptionText(id)`: on other languages it returns the ENGLISH
  template (SpellText `t`) with the live numbers put in (`SpellText:English`), so the English sentence readers (finisher
  rows, seals, judgements, Crusader, SW:D backlash, imbues, Mana, item heals) work unchanged. Item spells (drinks, food,
  potions, bandages: ItemEffect.csv, slots.py) are in the table too. Never call C_Spell.GetSpellDescription elsewhere.
  SpellText.lua (530 KB) returns early on English clients. Still English only: Inspect gear tooltip text (GetItemStats is
  fine), Mana's full-tooltip "N sec cast" (castTime used first), item "Use:" line fallback, NPC spell tooltips.
  Re-run after a client patch. Italian ships English text (skipped).
- Our DoTs/HoTs share one store (`Track/OwnEffects.lua`): trackers only define who an effect is on (`isOn`).

## Timing (user 12-07: measured, never guessed)
- `Track/Timing.lua`: delays of OUR cast results, anchored on our UNIT_SPELLCAST_SUCCEEDED (an instant's
  SUCCEEDED is client-side (log 12-07), its debuff and hit/miss follow ~one round trip later). Kinds:
  `melee:aura`, `melee:result` (instant melee-range spells, `Timing:IsMeleeSpell`), `sent:success` (round trip).
  `Timing:Window(kind)` = ping + worst measured delay capped at 1.5x the median of the LATE (> 0) readings (log 12-08: on-time results are stored as 0, the plain median was 0 and pinned spell:result at the floor), min 50 ms (user 12-07) (>= 5 samples, saved in `WhatTheDamageDB.timing`), else
  200 ms (user 12-07). Per-fight `timing` log lines (kept at the default level) list every delay: check them.
- Ranged: `Timing:Flight(rec)` (0 for melee / SpellSpeed hitscan, else `Casts:TravelOf(id, band)`); a miss
  matches our DoT between its cast and landAt + `Window("spell:result")` (`OwnDots:Recent`, replaced Misses'
  fixed 0.8 s). "spell:result" = first target UNIT_COMBAT after the EXPECTED landing of a direct-damage spell
  (0.3 s early allowed, counted as 0), so flight and server reply are measured apart.
- New "wait for our result" windows go through Timing. Still hardcoded guesses to move over: Casts HITSCAN_WINDOW 0.3 / STALE_GRACE, AuraDelta BIND_WINDOW 1.5, OwnHots
  VERIFY_GRACE 1, OwnDots SYNC/WITNESS windows, Ticks TICK_WINDOW, Providers/Casts MISSED_HIT_GRACE.
- Log 12-07 (24 ms ping): SENT -> SUCCEEDED = 0 ms for every instant (same frame: SUCCEEDED is client-side,
  NOT the server's answer), so an instant's debuff / hit report come about one round trip AFTER SUCCEEDED.
  Melee-range spells report maxRange 0 (`IsMeleeSpell` required > 0 before: nothing was measured).
- OPEN (user 12-07): hit is rolled at cast completion; is the MISS/RESIST report delivered at launch or at impact?
  `timing avoid X while <spell> flies: cast end +N ms, expected landing +/-M ms` lines answer it. Until then
  matching assumes impact (spell:result ignores reports > 0.3 s before the landing).
- A miss report arriving BEFORE our SUCCEEDED is not matched to the DoT (negative delay): check the logs.

## Casts, channels, flight (0.16.0)
- TERM "hitscan" = no travel time: the hit lands at cast end (Track/Casts `ownHitscan`, hit kind "hitscan",
  `Data/SpellSpeed.lua` `hitscan[id]`). It says nothing about cast time: Immolate and Corruption have cast bars and
  are hitscan (user 12-07). "instant" is reserved for 0 cast time (`rec.instant`, talents' "instant spells").
- Names: in Forever the "realm" part of a name is the character's surname. Use `ns.Util.FullName(unit)`.
- Channels whose hits are another spell ID (Arcane Missiles 8416 -> missile 8419, each with its own SUCCEEDED):
  `WhatTheDamageDB.channelChild[child] = channel`. Learned as `mychanfull:<id>` (one whole cast). A proc halves
  the channel but keeps every hit (log22: 2.5s casts did 5 x tooltip). Hits per cast = `Priors.CHANNEL_BASE`
  (Classic, UNCONFIRMED) or the longest channel seen (`channelBase`). FAILED never ends a channel (key spam).
- Own cast destination: UNIT_SPELLCAST_SENT target name -> `Units:ResolveName` (target, mouseover, focus, player,
  pet, party, raid, nameplates) at cast START (instants: at SUCCEEDED), stored as rec.destTok/destGUID/destKnown.
  `targetsTarget`, OwnDots (guid) and OwnHots (recipient) use it, so mouseover/focus/self casts and target
  switches mid-cast go to the right unit. Secret/no name (instance combat): pinned to the target at cast start
  when the spell fits it (harmful+hostile, helpful+friendly), else the old fallbacks (friendly target / self).
  A harmful cast at a non-target mob is drawn on its nameplate (`Casts:OwnHeadingTo` attaches the plate overlay;
  the target's own plate is skipped, plate:target draws it). In instance combat GUIDs and UnitIsUnit are secret:
  casts (rec.destPlate) and own DoTs (d.plate) are tied to the nameplate FRAME (`Units:PlateOf`, comparable),
  plate-only DoTs drop when their plate goes away (frames are reused).
- Pushback: UNIT_SPELLCAST_DELAYED / CHANNEL_UPDATE re-read endT; the pace stays from the start length.
- Flight: travel learned cast end -> next UNIT_HEALTH on target, also per range band (`Track/Range.lua`, from our
  own spells' `IsSpellInRange`; in-combat readability UNCONFIRMED). Cap `travelTime` 1.5s; bias/linger/fade are
  General settings. In-flight segments are pinned to an HP snapshot (hidden StatusBar in the overlay); a missile
  landing during the pin becomes an invisible `spacer` segment.
- `myratio:<id>` = own per cast as % of the tooltip at cast time (tooltips move with buffs and mana).
- Player frame rect can be misreported by a few px after a character switch (log24); `nudge` settings + `rect chain`
  diagnostics. Cause: after /reload Blizzard moves the bar ~2s after load (397,769 -> 400,765) and reports it; after a
  character switch it draws the new spot but keeps reporting the old one. `Overlay` learns the move (`db.rectFix`) and
  applies it when a session still reports the old rect 6s after load.
- `release.bat` must use Windows' `tar.exe`: Git's GNU tar writes a tar named .zip.

## Art
- `art/icon-source.png` (1254px original) and `art/icon-400.png` (CurseForge upload). In-game icon:
  `WhatTheDamage/Media/icon.tga` (64x64, uncompressed 32-bit). Regenerate the TGA with PIL if the art changes.

## Learned data (never lose it)
- Learned data is in SavedVariables (`WhatTheDamageDB.samples`, `.damaging`, `.travel`). WoW writes it only on
  /reload, logout or a clean exit. A crash loses the session since the last write.
- `deploy.bat` backs it up to `data/backups/WhatTheDamage-<stamp>.lua` and `data/WhatTheDamage-latest.lua`
  before every deploy.
- Only schema migrations in Config.lua may delete samples, and only provably bad data (v15, user 12-08: Arcane Missiles flights > 0.8 s learned one hit late; v3/v4 dropped melee
  samples learned with broken formulas). Mention any such migration to the user.
- Exception, by design: `Model/Prune.lua` (each login, queued jobs) drops entries/players/npcSpells unseen for
  `keepDays` (default 365, 0 = never), shared copies older than 180 days, and caps samples at `Prune.MAX_KEYS`
  (5000, oldest first) and npcSpells at 4000. Entries without `lastSeen` are stamped, never dropped on first sight.

## Scale / longevity
- `tools/sim/stress.lua` (run by test.bat): 20k keys with 5 sharers each, 2000 players. Checks the prune frame
  cost, saved size, share part cost, per-tick predict cost and the log cap. Re-run after touching stores.
- Share sends parts of 250 keys, one encoded per frame, deflate level 3 (level 9 took 4.6 s for 8000 keys).
- Explorer: rows cached per category+search (`BaseRows`), 200 per page, search debounced 0.3 s.
- Own weapon-based spells (Aimed Shot "increases ranged damage by 40"): `Priors:ForMySpell` = bonus + our weapon
  hit (`UnitRangedDamage`/`UnitDamage` average, cached when secret). Their % of tooltip is `myratiow:<id>`
  (`Priors:RatioKey`); old `myratio:` values for them were measured against the bonus alone.
- Ranged autos (`Priors.RANGED_AUTO`: wand Shoot 5019, Auto Shot 75, Shoot 3018, Throw 2764): each shot is its own
  SUCCEEDED; prior = ranged weapon hit, ratio under `myratiow:`. Auto Shot firing SUCCEEDED on Forever is UNCONFIRMED.
- Own auto-attacks (`Track/Swing.lua` + `Model/Providers/Autos.lua`): next ranged auto = last shot's SUCCEEDED + ranged
  weapon speed (`UnitRangedDamage`, cached), only while auto-repeat is on and the previous shot has landed. Melee: on/off
  = PLAYER_ENTER/LEAVE_COMBAT; swings seen = on-next-swing SUCCEEDED (Raptor/Heroic Strike, Cleave, Maul: fires AT the
  swing) or a target UNIT_COMBAT within 0.35s of due; next = last + `UnitAttackSpeed` (cached). Queued next-swing ability
  (`C_Spell.IsCurrentSpell`) replaces the swing. Hardcasts (user 12-09): no swing while we cast/channel (START..STOP), hidden for swing/2 after, timer restarts at the cast's end (Swing dueAfter). Overdue <= one swing = due now, more = hidden (out of range) until a hit resyncs; target hits during our casts or out of range never count as our swing. Auto-attack on = PLAYER_ENTER_COMBAT and `C_Spell.IsCurrentSpell(6603)` ~= false. Range: `Swing:InMeleeRange` = on-next-swing ability, else Auto Attack 6603, else CheckInteractDistance 10 yd (false only); readability in combat UNCONFIRMED (devMode `melee range via` line).
  Melee-range abilities (maxRange 1-5) and on-next-swing ones don't wait for a flight. All UNCONFIRMED.
- Dual wield (user 12-07): off-hand timer = `UnitAttackSpeed` 2nd return (`Swing:OffSpeed`, cached per form, false =
  none); a target hit goes to the hand closest to its due time (`Swing:TargetCombat`). Off-hand hit = off sheet
  (`UnitDamage` 3rd/4th, capped at the main sheet: only the main hand gains from AP, user 12-07) x the main hand's learned armor % (`Priors:OffHandHit`). The meter's one Attack total is
  learned as a MAIN-hand hit: total x main / (main x nMain + off x nOff). UNCONFIRMED in game.
- Weapon % fallback (user 12-07): a level band with no data uses `myweapeff:<kind>` (% relative to the armor curve
  at the learned level) x this level's armor, never the raw all-levels %. Wands (5019) = kind `wand`, magic, no armor.
- Weapon-based own spells (Raptor Strike, Aimed Shot, autos) = tooltip bonus (0 for autos) + weapon hit. The weapon hit is
  sheet (`UnitDamage`/`UnitRangedDamage`, cached out of combat; no armor) x learned `myweappct:<melee|ranged>[:<band>]` =
  % of the sheet real hits did (meter: perCast - bonus, or Attack total / swings counted) per 5-level mob band (mob armor;
  also glancing/misses; per mob NAME too: `myweapmob:<kind>:<name>` from fights where every swing/cast hit one mob name,
  used for our target from `Priors.WEAPON_MOB_MIN` (2) fights, log 12-09: low-armor mobs took 74-79% vs the band's 56%), else over all levels, blended with one prior sample = `Mitigation:MobArmorFactor(level)` (60 armor/level). Mob fights only. `my:`/`myratiow:` unused for them.
- Paladin seals (`ns.Paladin:Seal/SealPerHit`, Classes/Paladin.lua): active seal = own "Seal of" cast (30s) or buff scan out of combat. Meter
  lists seal damage under the seal's name (Righteousness proc 25740, no cast): learned `myseal:<name>` = total /
  (auto swings + melee weapon strikes). Added to Auto Attack and to weapon strikes. Prior: tooltip flat number (Fury).
  Crusader (40% faster swings) is not modeled.
- Judgement (`Classes/Paladin.lua`, core, not an Exception: baseline ability): effect = active seal's "Unleashing..."
  tooltip text. Damage judgements learned as `myjudge:<seal>` = meter "Judgement of X" total / our Judgement casts
  with that seal. Crusader judgement: +N Holy per Holy hit on that target (seal procs of every-hit seals, Holy Strike,
  Judgement damage), 40s refreshed by our melee hits; learned seal values have the bonus subtracted. Justice/Light/
  Wisdom judgements replace it. Tracked from our casts (target auras unreadable); bonus "up to N" taken as N (UNCONFIRMED).
- `rangeSpells` is account-wide: `Range:Band` tries every spell per range and skips ones this character can't use
  (nil); before that a mage always got band nil and long-range missiles used the close-range flight time.
- Missile hits (Track/Casts `plausibleHit`): UNIT_HEALTH fires for anyone's damage, so a change counts as our missile
  only if not earlier than the channel's measured flight (`rec.flyObs`, latest hit, minus `MOVE_DRIFT` for a mob
  closing in) and not within 0.4x the fire interval of the previous hit. Segments drop on hits seen (`rec.hitsSeen`);
  time (+0.5s grace once hits were seen) is the fallback. Hard bounds (`Casts:FlightBounds`, startup + distance/speed):
  `flightExt[id].r` keeps the last 40 accepted flights; earliest = shortest - 0.2 (point blank, wide: a refused real hit shifts the channel), latest = longest +
  20 yd (blink) at (longest-shortest)/maxRange s/yd, cap 4s; wide defaults (0.05..2.5) until 8 flights.
  One target health change = ONE of our hits (`onHealth`): oldest missile, our hitscan harmful cast
  (`ownHitscan`, 0.3s window: Fire Blast) or our own in-flight projectile, whichever is closest to its expected time. Single in-flight casts still take the first health change.
- `Log.KEEP` categories (learn, fight, cast, spec, share, prune, exception, core) are logged at the default level 2
  so released users' logs are debuggable. Keep those to a few lines per cast/fight.
- Log levels: `logLevel` (1 errors, 2 + warnings = default, 3 everything) and 1000 lines for released installs;
  devMode logs everything and keeps `logLines` (Developer "Log size", default 60000 = ~3 h of BG, ~300 lines/min in combat) ONLY on deploy.bat installs (`ns.devInstall`); a release with devMode ticked keeps 3000 and hides the slider. `Log:Note` is always kept (session header).
- Mock frames are 1/30 s: `M.advance` steps shorter than that run no OnUpdate (no queued jobs).

## Options / developer mode
- `UI/Options.lua` has two pages. **General** is for anyone who installs the addon. **Developer** (sub-page) holds
  diagnostics, model tuning, experimental and not-yet-implemented switches.
- `deploy.bat` writes `ns.devInstall = true` into the deployed Build.lua, and Config.lua then forces devMode on.
  `release.bat` writes its own Build.lua without that flag, so released zips are unaffected.
- General = only what a player would want to change. Workarounds for automation (bar nudge/inset, hit timing),
  saved-data/log settings and tuning go on Developer. Missed-spell removal is always on (no toggle).
- `UI/Preview.lua`: while an options page is shown (out of combat, `preview` setting), `Estimator:Predict` returns
  example segments for player/target built with the live Colors/settings. Add new visual options to it.
- Share UI: `share.to` (multi-select targets), `share.channels` (custom channels from GetChannelList minus
  EnumerateServerChannels), player box = `UI/NameInput.lua` (AceGUI widget `WTD_NameInput` with Blizzard's
  AutoComplete, UNCONFIRMED on Forever), "Send now" -> `Share:SendMany` (queued one after another).
- `devMode` (default false; on for the developer's profile via migration v6) gates the log button, auto probes,
  `bar` composition lines and `perf` lines. Put new diagnostics behind it, and new user-facing settings on General.

## Logs from the user
- The user pastes in-game logs into `logs/*.txt`. Each paste starts with `## WhatTheDamage vX build Y` and each
  session starts with `==== session start: ... ====`.
- `logs/CURRENT_BUILD.txt` (written by deploy.bat) holds the latest deployed build. Ignore lines from older
  builds when diagnosing, and say so if a log only contains old builds.

## Performance
- RULE (user 12-07, whole addon): eventual correctness is fine, lagging the game is not. Values that change
  rarely (gear, tooltips, spell info, talents, per-person indexes) are cached, never recomputed per event or
  redraw: `ns.Util.Memo(fn, ttl[, keyFn])` -> wrapped, clear (Core.lua; caches nil too). Long work never runs in
  one frame: `ns.Util.Async(fn[, inCombat])` runs a coroutine within a shared 3 ms/frame budget, call
  `ns.Util.Yield()` inside loops (WoW has no threads: spreading over frames is the only "async"). Small
  fire-and-forget post-combat jobs: `ns.Util.Queue`. A slightly stale prediction beats a hitch.
- Bursts of re-detection events (combat end, SPELLS_CHANGED, talent events) go through `ns.Util.Later(key, fn)`:
  one queued run, never in the same frame as everything else. Settings changes stay immediate.
- Shared helpers live in Core (`ns.Util.SpellName` (memoized), `BaseName`, `Median`, `ClassName`, `FullName`): don't
  copy them into modules. Module map + wrong-way dependencies: `design/module-map.html` (rebuild from
  `design/module-map.template.html` with `python tools/map/build.py` when modules change).
- `Util/Perf.lua` times every `ns:Fire` dispatch (`event:<name>`), every `ns.Util.Ticker` (`tick:<name>`), every
  queued job (`job`) and the log window refresh (`ui:logwindow`). Calls over 8ms are logged as `[W] perf spike`,
  and a `perf ---- fight + post-combat` summary is logged 12s after each fight. `/wtd perf` reports on demand.
- UI windows are timed too: `Perf:WrapModule` wraps every function of Inspector/Explorer/Options at login
  (`ui:inspector:<fn>` etc.), so spikes while using them are logged. Never wrap modules on the combat path.
- Blank watch (devMode, user 12-14: "all predictions vanished for 1 frame", below the 0.15 s redraw the log sees):
  `Overlay` OnUpdate checks every FRAME that a bar with drawn segments (`o.drawn`) has one visible (IsVisible,
  GetEffectiveAlpha, texture width/position when readable; spacers and hit fade-outs excluded). `flicker ... BLANK
  frame N` = reasons + last pin event (`Overlay:NoteEvt`: HP snapshot / pin landed / foreign health) + redraw age.
  Same bar+reasons+event again is only counted: `BLANK repeated: N times` at combat end / every 30 s.
- Overlay tick (user 12-14): 0.15 s in combat or while `Overlay:Busy()` (casting, `Casts:Busy()` = any cast/projectile:
  the HP pin is taken on a redraw, hover preview, `Overlay:Wake` after target/config change), else every 3rd tick.
  Segments + Predict lists are POOLED: `Estimator:Recycle()` at each tick start reuses last tick's tables, so nothing
  may keep a segment past its tick. `LogChange` returns before building strings unless devMode.
- Never scan `store.samples` from a redraw/provider path: use an index (`PlayerHits` per-person index, kept by `Samples:Add` -> `NoteKey`, rebuilt on `ClearCache`) or rebuild out of combat (`EP:OwnTooltipRatio`). Log 12-06: these scans were 9-18 ms overlay spikes every ~5 s.
- Rules: use `ns.Util.Ticker` (not raw C_Timer.NewTicker), do post-combat work via `ns.Util.Queue`, and don't
  build strings or tables per event or tick in hot paths.

## Local testing (no game needed)
- `test.bat` runs a `luac5.1 -p` syntax check, `luacheck` (config in `.luacheckrc`) and the scenario sim.
  `test.bat deploy` also deploys if everything passes. Always run it before asking the user to /reload.
- **After every change, always deploy to the game** (`test.bat deploy`) — don't leave it to the user.
- The tools are in `tools/bin/` (Lua 5.1.5, luac, luacheck 1.2.0).
- `tools/sim/wowmock.lua` is a mock client: a virtual clock, C_Timer, frames/events, unit state, and secret
  values that error on compare/math/concat. `tools/sim/run.lua` holds the scenarios. Add one for each new behavior.
- `tools/sim/inspect.lua <SV file> [category] [maxRows]` loads a real SavedVariables file (copy it to `data/live/`)
  into the mock, with spell names/tooltips from reference/forever/spells.tsv, and dumps every Explorer panel plus
  health counts (empty panels, rows without class, unnamed spells, wide spreads). Use it to check UI/data issues.
- Main data window = `UI/Inspector.lua` (Details-style; minimap left-click, `/wtd`, `/wtd data`, `/wtd inspect <name>`):
  tabs Enemy players / Allies / Mobs / My characters; left = one bar per source (names merged "Name-Surname" ==
  "Name Surname"), ranked by biggest per hit/cast, then per fight, then per second (never mixed); players from the
  players/allies stores without data listed greyed after. Right = header + spell bars; click = Explorer:DetailText.
  The flat table (Explorer) is "Raw data" / `/wtd raw`. Pure data: `Inspector:Sources(mode, filt)`,
  `:Breakdown(s, spec, {totals}, mode)` (sections Damage / Healing / Predicted / Totals; ranks merged, newest shown;
  per fight / per second rows hidden unless "Totals" is ticked), `:TooltipLines(r, mode, s, alt)`. Predicted rows =
  every class family (SpellRanks.families) at their level not seen yet, via EnemyPower. Tabs: My characters first.
  Filters per tab (class/level/seen; mobs zone/type; allies friend/guild from `players|allies[name].friend/.guild`).
  Window resizable (size in `db.inspector.w/h`). Check it offline with tools/sim/inspect.lua (prints every tab).
  Not done (phase 2): per-player stat inference module (spec, gear, AP, crit) feeding predictions; crit split
  (no crit data from the meter); per fight -> per hit conversion needs cast counts (unknown for enemies).
- Explorer hides empty categories on open (`NonEmptyCats`; My spells / Everything always shown). Class is a filter
  (dropdown), not a category. Mob categories (`mob = true`) leave out known players.
- `tools/sim/validate.lua <SV file>` = REAL-DATA invariants: loads a real SavedVariables file + every Forever tooltip
  (reference/forever/spells.tsv, effect text only, "(18.8 * 1)" rendered) and checks rules that must always hold
  (spell base > 0, class predictions bounded at every level, own values vs tooltip, no self/duplicate people,
  no players in mob panels, every Inspector row/tooltip sane, implied power plausible, player hits vs model).
  test.bat runs it on data/WhatTheDamage-latest.lua (deploy.bat's copy) when that and the reference exist.
  run.lua scenarios use data we wrote, so they share our assumptions; add a validate.lua check for every
  "the real data looked different" bug (meter names, BG sessions, Thorns procs, HoT tooltips, Renew wording).
- The mock only knows what we taught it. Real API behavior still has to be confirmed in game via the probe/log.

## Releases (CurseForge / Wago)
- Before each CurseForge release, regenerate the shipped starter data from the newest SavedVariables:
  `tools\bin\lua5.1.exe tools\seed\build-seed.lua "<WTF>\Account\<acct>\SavedVariables\WhatTheDamage.lua" [more files...]`
  This writes `WhatTheDamage/Data/Seed.lua` (generated, don't hand-edit). It merges any number of SV files (other
  players' files too; the copy with the most samples wins), skips `my:` keys (own spells, gear-dependent), and keeps
  the newest 10 values per key. On load, `applySeed` in Config.lua adds only keys the user hasn't learned
  (marked `seeded = true`), and runs again only when `Seed.version` is newer than `db.seedVersion`.
- **Changelog is written as we go**: every user-visible change gets a line under `## Unreleased` at the top of
  `CHANGELOG.md` in the same turn as the change (player-facing wording).
- **Every deploy** (`deploy.bat`, so `test.bat deploy`) runs `release.bat snapshot`: rebuilds `releases/next/`
  (gitignored) = zip of the deployed code at the CURRENT version + the Unreleased changelog section.
- **Version bumps ONLY when the user says they are uploading to CurseForge**: then regenerate the seed, run
  `release.bat bump [patch|minor|major]` (default minor). It bumps `## Version:` in the .toc, renames
  `## Unreleased` to `## <version>`, runs test.bat and writes `releases/<version>/` (zip, changelog section,
  manifest); refuses if that folder exists. Then commit, `git tag v<version>`, add a fresh `## Unreleased`.
- `releases/<version>/` is committed. Never edit or overwrite a released folder; ship a new version instead.
- Upload the zip manually on authors.curseforge.com with game version **WoW Forever**, and paste the
  changelog. CurseForge project ID 1841157 (in the .toc as `X-Curse-Project-ID`); add `## X-Wago-ID:` if published on Wago.
  Moving to the BigWigs packager + GitHub Action later is optional.
- Fresh installs start at `SCHEMA` in Config.lua, so migrations only run for existing installs. Bump `SCHEMA`
  with every new migration. (Without this, v6 turned devMode on for every new user.)
- Only files inside `WhatTheDamage/` ship. Keep dev data (logs, samples, tools) outside it.
  Public users get `devMode = false`.

## Project conventions
- Design docs are in `design/`. Read `design/00-feasibility.md` before you write combat code.
- SavedVariables: `WhatTheDamageDB` (account-wide) and `WhatTheDamageCharDB`.
- Gate every combat-data read with `issecretvalue` and degrade gracefully.
- Keep math modules free of WoW globals so they can be unit-tested offline with busted.

## Spec + exceptions
- `Track/Spec.lua` detects the spec: spec API -> talent tree with most points -> signature spells (`Spec.SIGNATURE`,
  Classic deep talents, known via IsPlayerSpell or seen cast). Which path works on Forever is UNCONFIRMED (log `spec:`).
- Own learned keys (`my*`, `tick:`) are written as `<key>@<spec token>` (`Samples:WriteKey`); reads use the spec's
  entry once it has data, else the plain key (pre-spec data). Use `Samples:Get(key)`, not `store.samples[key]`, for own keys.
- `Model/Exceptions.lua`: talent/proc effects (entries in their class's file, `Exceptions:Define`). Detectors:
  `ranks`/`spells` known or seen cast, or custom `detect`. Re-run on talent/spec events and the first cast of any spell.
  `ns.db.exceptions[id] = "on"|"off"` overrides. `/wtd exceptions` lists them. Bloom and Ignite values are UNCONFIRMED.
- Class/talent/spell reference: `reference/forever/` (classes/*.md, spells.tsv; README lists sources and licenses). The sshillyer dumps and the generated files are
  gitignored (no license): on a fresh clone re-download them (URLs in the README) and run the build script. Exception
  predictions run only in devMode until finished (design/todo.md).
  Forever talents use ONE spell ID for all ranks; read the rank from the talent node (Exceptions.NodeRank).
- Talents/spec may be secret in combat: detection runs out of combat and is saved in `WhatTheDamageCharDB.spec` /
  `.exceptions`; in combat the saved answer is used, else an estimate (def.tree == spec and level >= def.level).
  Everything re-detects on PLAYER_REGEN_ENABLED.
- Enemy player spec: a `Spec.SIGNATURE` spell seen cast with a readable ID sets `players[name].spec`. Their keys are
  then written as `plr:<name>@<spec>:id` / `plrfight:` / `sp:plr:<name>@<spec>` (`Units:PlayerKey`); reads try the
  spec key, then the plain name. Explorer has a Spec column (`Spec:Label`: tree name saved per class in
  `WhatTheDamageDB.specNames` on detection, "Hybrid A / B" when the 2nd tree has >= 2/3 of the top tree's points
  (token `h<a>-<b>`, own data kept apart), else "Talent tree N").
- Own spec detection, first: Forever node talents. the talent trees block of each class file (GENERATED by `tools/spec/talenttrees.lua`
  from reference/forever/classes/*.md; re-run after a client patch) maps tree -> node IDs; points per tree via
  C_Traits (UNCONFIRMED, logged as `talent points:`). Tokens `r<n>` / `r<a>-<b>` (hybrid). Saved `s<id>` specs
  (class-wide API, pre-filter) are ignored; data learned under them shows as "Not detected".
- The square draggable button was removed (minimap icon + addon compartment + /wtd remain).
