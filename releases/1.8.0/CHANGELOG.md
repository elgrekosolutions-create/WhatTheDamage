## 1.8.0
- Fix: short stutters every few seconds in group combat (the bars looked up groupmates' data the slow way).
- Fix: when combat dropped for a moment in the middle of a pull, the spells you cast before it were forgotten,
  so your damage per cast was learned wrong or thrown away (Moonfire, Insect Swarm).
- Fix: a heal self-cast (Alt or auto self-cast) while an enemy is targeted no longer shows on the enemy.
- Fix: your cast's predicted damage on the target no longer lags behind when groupmates hit it while you cast.
- Fix: Hurricane is recognised as an area spell (damage per cast over all targets).
- Fix: groupmates you once fought (duel, world PvP) no longer appear in the mob lists, and your own
  spells reflected back at you no longer make you show up as an enemy player.
- New: player model. Other players' damage now follows their spec's talents spell by spell (e.g. a Frost
  mage's Cone of Cold gets Improved Cone of Cold), their gear (groupmates and nearby friendly players are
  inspected out of combat to read their spell power, healing and weapon) and their spell power, which is now
  also worked out from whole fights of groupmates (how many casts fit the fight). Spec detection recognises
  every talent ability of a class, for groupmates too.
- Inspector: "Player model (spec, gear)" button on players shows their spec, assumed talents, gear and
  power: spell power for casters, attack power and weapon hits for physical classes, both for hybrids
  (paladin, shaman, druid), and an estimated crit chance. Hunters no longer get a spell power estimate.
- New: groupmates' next hit is drawn on the mob they target (target bar and nameplates), and enemy players'
  next hit on you or the groupmate they target (player and party frames). One hit of their main damage
  ability, from what the addon learned about them. Enemy casts aimed at a groupmate also show on its party
  frame. Groupmates' hits are off by default; enemy players' hits show only for your target or focus unless
  you turn on "...from every enemy player" in the options.
- Allies and enemy players: whole-fight totals from short or long fights are no longer thrown out as
  "outliers" (a 12-second fight and an 86-second one are both real).
- My characters: a group standing ("top 1 healing of 5 in Shadowfang Keep") is saved per character; it
  was saved once per account and showed on whichever character you were logged in on.
- Consecration: counts the extra damage to the first 4 enemies (it was predicted at a third of its real
  damage), is treated as an area spell (hits on several enemies are no longer thrown out), and a nearby
  miss no longer removes it from the bar. It ticks down once per second on the bar (was in 3-second
  steps), and learns its real damage per target from fights where it hit only one enemy.
- Debuffs on you (curses, DoTs) no longer vanish a few seconds into a fight when the game stops letting
  addons read auras; ones already seen keep counting down until they expire.
- Allies: their abilities are now shown per cast (estimated from each fight's total, its length and the
  ability's cooldown) instead of damage per second. Allies seen before this update keep a faded estimate
  until you group with them again.
- Players (allies and enemies): numbers that can't be turned into a per-cast value (seal procs,
  Consecration's ground effect, per-second-only data) are no longer listed as /s or /fight rows.

