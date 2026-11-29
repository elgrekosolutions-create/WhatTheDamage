# Feasibility: incoming-damage prediction bar

## TL;DR
The bar is easy to **draw**, like heal prediction: an overlay texture anchored to the health bar fill.
**Getting the data is the hard part.** Under Midnight-era restrictions, which Forever has confirmed:

| Needed input | Status on Forever (verify in the spike) |
|---|---|
| Combat log (hits, DoT ticks, source/target) | **Blocked**. CLEU is not delivered to addons |
| Enemy cast spell ID + target | **Secret** in combat. Events fire with no readable payload |
| Enemy `unit.."target"` identity | Likely secret / restricted |
| Debuffs on player | Partially readable via the new aura container |
| Debuffs on allies / nameplates | Restricted ("can see own debuff, never other players'") |
| Unit health / max health | Secret in combat. Can be *displayed*, not computed with |
| Drawing overlays on frames/nameplates | Allowed |

**Verdict:** the design as described (learn per-mob damage averages from hits, predict per-DoT damage, for all
allies) is **not achievable in restricted combat** on Forever. You cannot read hits, so you cannot learn
averages. You cannot do arithmetic on health, so you cannot compute "HP after expected damage" yourself.

## What can still work
1. **Secret-safe drawing.** StatusBars accept secret values. If Blizzard exposes an incoming-damage or
   absorb calculator (Midnight added calculator-style APIs for heal prediction/absorbs), the bar can be driven
   entirely by Blizzard values. Search `/api` for damage-side equivalents.
2. **Self-only DoT bar.** If the player's own debuffs are readable (spellId, icon, duration, applications,
   maybe `points`), sum the remaining DoT ticks on *you* and draw that segment. This is the most
   realistic MVP.
3. **Unrestricted contexts.** If the secret-value rules relax in some situations (out of combat, open world vs
   instance/encounter), the learning DB can record there. Measure where the rules apply; don't assume.
4. **Static DB only.** Predictions come from a shipped table (spellID → base damage by rank/level), with no
   live learning. This still needs readable spell IDs, which is the open question.

## Spike checklist (do this first, about one evening)
Write a throwaway addon that logs `issecretvalue(...)` for each item below, in four situations: out of combat,
open-world combat, a dungeon, and a boss encounter.
- `UnitHealth("player")`, `UnitHealth("target")`, `UnitHealth("party1")`
- `UnitCastingInfo("target")` → name, spellID; `UnitIsUnit("targettarget","player")`
- `C_UnitAuras.GetAuraDataByIndex("player", 1, "HARMFUL")` fields: spellId, icon, duration, expirationTime,
  sourceUnit, points
- the same for `"party1"` and a nameplate unit
- whether `COMBAT_LOG_EVENT_UNFILTERED` registers and fires
- `/api` search: "Prediction", "Incoming", "Secret", "Calculator"

Record the results in `design/01-spike-results.md`. Every later design decision depends on that table.

Sources: kami-labs.fr (Forever addon restrictions, Sep 2026), gfinityesports.com (Forever UI guide, Sep 2026).
Both were written during the beta, so re-verify them.
