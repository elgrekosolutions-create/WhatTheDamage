# Spike results (in game, build 1.60.1.71139, interface 16001, 2026-11-29)

Context: Stormwind City, out of combat, no instance. Combat and dungeon probes are still TODO.

| API | Result |
|---|---|
| `issecretvalue` | exists |
| `RegisterEvent("COMBAT_LOG_EVENT_UNFILTERED")` | **ADDON_ACTION_FORBIDDEN** (blocked-action popup). Never call it |
| `UnitHealth("player")` | **secret, even out of combat** |
| `UnitHealthMax("player")` | readable (1704) |
| `UnitHealth/Max target`, `UnitHealth party1` | secret |
| `UnitGetIncomingHeals`, `UnitGetTotalAbsorbs` (player) | secret |
| `UnitArmor("player")` | readable (40, 649, 649, 609) |
| player HELPFUL aura | readable: spellId, name, duration, expirationTime. `sourceUnit` nil, `points` nil |
| `C_DamageMeter` | present |
| UI | anchoring/creating regions on Blizzard PlayerFrame health bar → blocked-action popup in combat |

## Dungeon combat (Stormwind Stockade, v0.1.0 log)
| API | Result |
|---|---|
| `C_UnitAuras.GetAuraDataByIndex` (any unit) | **ERROR**: "Auras cannot be accessed when secret while tainted by 'IncomingDamage'" |
| `UnitArmor("player")` | secret |
| player debuff out of combat (Rend 6547) | spellId, duration, expirationTime, `points={11}` readable. `sourceUnit` nil |
| `C_DamageMeter` DamageTaken after combat | readable. Per entry: `spellID` (6603 = melee "Attack"), `totalAmount`, `amountPerSecond`, `isAvoidable`, `isDeadly`, `overkillAmount`, `combatSpellDetails = { unitName, classification, isMob, amount, unitClassFilename, isPet }`. One entry per (spell, source mob). **No hit counts** |
| `Enum.DamageMeterSessionType` | Overall=0, Current=1, Expired=2 |

→ Learning uses **rates** (amount / session duration) keyed by mob *name*, the only source identity the meter
gives. Spells are always keyed by spellID.
→ DoT segments can't be shown in instance combat (aura reads refused). The open world is still untested.

## Open world + PvP (Stranglethorn, v0.4.1 log)
- Aura reads are refused in combat **in the open world too**. So aura data is never available in combat.
- Enemy cast spell name/ID are secret in combat (`cast:nil`). Our own casts (UNIT_SPELLCAST_* on "player")
  are readable.
- Meter `DamageDone` lists our spells per spellID (Starfire 832, Moonfire 178, Insect Swarm 176).
  → damage per cast = total / our landed cast count. Own DoTs are tracked from casts + tooltip durations.
- `amountPerSecond` = total / meter session length, which is unreliable (a 12s fight was reported as 314s).
  Only trust it when total/aps ≤ our measured fight length.
- Enemy players show up as melee sources by name in the open world (Coi Kabam: Whirlwind, Bloodthirst...).

## Consequences
- **HP-delta attribution (cast lands → HP drops → store the hit) is impossible**, because current health is
  never readable. Attribution.lua stays as dormant code in case Blizzard relaxes this.
- **Learning source = post-combat `C_DamageMeter` damage-taken breakdown only.** Still to confirm: whether its
  amounts are readable after combat, and whether it gives hit counts (needed for per-hit averages).
- Drawing: max HP is readable, so segment widths (amount / maxHP · barWidth) work. Current HP is secret, so the
  overlay can't clamp to current HP. Anchoring to our ghost bar's fill (fed with secret values) still puts
  segments at the right spot.
- Player debuffs: readable for our own unit. Check in combat whether hostile DoTs have readable spellId and
  duration.
