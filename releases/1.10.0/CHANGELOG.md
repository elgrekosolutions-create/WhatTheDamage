## 1.10.0
- Hover preview works on #showtooltip macros too.
- Fixed: hovering talent-granted spells (Arcane Blast, Arcane Wrath and others) now previews their damage too.
- Fixed: mind-controlled (or same-faction) players were saved as enemy players; such duplicates are cleaned up at login.
- Fixed: Mage Armor showed a permanent mana gain on the mana bar.
- Fixed: missed spells that travel (and the DoTs they carry) are now recognised; the wait for a miss report was stuck at 50 ms.
- Arcane Missiles flight times learned wrongly in one fight are removed once (they made later missiles match badly).
- Fixed: when a spell and an Arcane Missile landed at the same moment, the remaining missiles were matched one hit late (jumpy bar, wrong flight times learned).
- Fixed: a damage spell landing right after Counterspell (or another spell that does no damage) stayed on the bar too long.
- Fixed: hovering a spell no longer shows its mana cost as a mana gain.
- Mana prediction: while drinking, the mana still to come stays on your mana bar (gone when you stand up). Evocation hover now shows its mana.
- Mana prediction: hovering drinks (including decimal and food+drink wording) and Evocation now shows the mana they give, also before your regeneration has been read.
- Fixed: using a bandage showed no heal prediction (its "Heals 144 damage over 6 sec." was read as damage). The heal still to come now shows while you channel it, on whoever you bandage, and disappears if the bandage is interrupted.
- New: mana prediction on your mana bar. Evocation and Innervate show the mana they will still give; hovering a mana potion, mana gem or Life Tap shows its gain, and hovering a spell shows its mana cost. Option: "Mana prediction on my mana bar".
- Misses and resists are matched to your DoTs using the spell's travel time and your measured server delay, instead of a fixed 0.8 s: fewer DoTs removed by other players' misses, and long-range resists are caught.
- Fixed: Garrote (and other melee DoTs like Rend) vanished when your auto-attack missed right after it. A miss now only removes it when no debuff appeared on the target.
- Rogue: finishers (Eviscerate, Rupture) are estimated for the combo points you have, and learn from real casts. Hovering a finisher previews it at your current combo points.
- Fixed: Garrote, Rupture and Eviscerate (any ability that is "increased by Attack Power") were treated as weapon strikes, so Garrote's DoT and the finisher estimates were wrong or missing.
- New: hover one of your abilities and the damage (or healing / absorb) one cast would do is shown on your target's health bar and nameplate (and its party/raid frame for allies; heals go on you without a friendly target). Bandages, healing potions and healthstones preview their heal too: bandages on a friendly target, potions on you.
- Options: "What to predict" is now a grid. Rows are whose damage or healing (me, my pet, party, raid, other players, enemies) and columns are the kind (casts, auto-attacks, DoTs, HoTs/heals), so you can for example hide only your pet's attacks or only enemy DoTs. A second grid does the same for who receives it (me, my pet, party, raid, other friendlies, enemies), e.g. hide HoTs on raid frames or DoTs on my own bar. Your previous choices carry over.
- The data window (Inspector) no longer stutters when it updates: its lists are rebuilt only when your data
  changes instead of several times per refresh.
- Slightly lighter after each fight (your own gear is no longer re-read every time) and at login.

