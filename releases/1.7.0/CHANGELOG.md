## 1.7.0
- Inspector abilities are grouped like a talent window: a Generic section on top (auto-attacks, wands, weapon hit,
  trinkets, procs, consumables), then one section per talent tree of the class (mage: Arcane, Fire, Frost).
- Within each section, abilities you have seen (or that were worked out from real hits) come first, biggest hit
  first; predicted ones sit below them. Long area channels (Blizzard, Hurricane, Rain of Fire, Volley) sort below
  single hits and whole DoTs.
- Older ranks and old weapon data move to their own section at the bottom instead of a "+N" next to the name.
- The "n" (times seen) column is gone.
- Player list order: My characters by level (highest first); enemy players by when you last met them (newest
  first), then by how much damage they did. The number next to each name is gone.
- My characters: without dual spec there is no spec picker; abilities learned under an earlier spec (before a
  respec, or while your first talent points were elsewhere) are listed under "Older ranks and weapons".
- One row per ability: per hit is shown when known, else per fight, else per second; the other measures are in
  its tooltip (enemy players listed Moonfire three times).
- Players' abilities are shown per hit. When only a fight's total is known (enemy casts can't be counted),
  each fight is split into whole casts of the predicted hit ("~179" for an Aimed Shot that did 533 in a fight);
  abilities seen only per second show the predicted hit, faded. The totals are in the tooltip.
- Hunter shots (Arcane Shot, Serpent Sting, Auto Shot...) and other spells missing from the rank data are now
  predicted from their tooltip and the player's estimated weapon hit.
- Splitting a fight's total into casts now respects cooldowns, cast times and the global cooldown: a fight can't
  hold more casts than fit in it, so a big total in a short fight means bigger hits. (Fight lengths are saved
  from now on; older data has none.)
- Direct-damage spells without rank data are scaled by how your own characters' casts of the same spell compared
  with its tooltip (your hunter's Arcane Shot hit ~1.8x its tooltip).
- Abilities only seen as totals (per second / per fight) are listed in their normal section, after the per-hit
  ones, instead of a separate section; the "Totals" checkbox is gone.
- Generic section: potions, trinkets, procs and other non-class items leave the list after a week unseen;
  melee, ranged, wand, weapon hit and pet rows always stay.
- New button above the ability list: group sections by spec (talent trees) or by damage / healing. Remembered.
- Sections can be collapsed: click a section header. "Older ranks and weapons" starts collapsed; your choice is remembered.
- One "Melee weapon hit" row (and one ranged) instead of one per mob level band; the bands are in its tooltip.
- Ally standings only show the ranking for their role: "top 3 healing" when healing was at least half of what
  they did, otherwise their damage rank.
- Holy Strike's weapon part is Holy damage, so mob armor no longer lowers its prediction.
- Consecration (and other spells the damage meter lists under a different ID than the one you cast) is now
  matched to your casts. Area spells are shown as "per cast, all targets" on My characters.
- My characters shows each character's level, plus seals, Judgements, pet attacks and your weapon hit.
- Fixed Seal of Fury being learned as 0 damage when Judgement of the Crusader was up.
- Players whose name hadn't loaded yet are no longer saved as "Unknown", and group members are no longer listed
  as enemy players. Existing entries like that are cleaned up at login.

