# Roadmap
0. **Spike** (see the checklist in 00-feasibility). Go/no-go per module. Write results to 01-spike-results.md.
1. MVP: player frame only, DoTs on self, static DB, two colors.
2. Options panel + party/target/focus/nameplate toggles (only for units whose data is readable).
3. Learner + export/import + offline tools + HTML browser.
4. Buff/debuff modifier tracker and mitigation model.
5. Enemy cast prediction (only if cast spell and target are readable).

# Suggestions
- **Build within the restrictions, not around them.** Don't try to reconstruct secret values, for example by
  inferring health from rendered bar widths. Blizzard forbids exactly that, and it will be patched out.
- If restrictions kill live learning, seed priors from public spell data (wago.tools DB2 tables, SpellEffect
  base points) and from community-submitted exports gathered in unrestricted contexts.
- Show **confidence**: desaturate segments that come from priors, draw learned ones solid.
- Add a **time-to-death** readout (HP / predicted DPS) for healers.
- **Combine with Blizzard heal prediction**: incoming heals (green) vs incoming damage (red). The net bar is
  what healers actually want.
- Give each segment a mouseover tooltip listing its contributing sources and spells.
- Throttle updates to 10–20 Hz and pool textures. Large pulls with many nameplates get expensive.
- Unit-test the math with busted (pure-Lua modules) so tuning can happen offline.
- Version the shipped DB and give SavedVariables a schema version with migrations.
