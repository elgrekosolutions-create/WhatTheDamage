## 1.12.0

- A bolt (Arcane Wrath, Shadow Bolt...) landing together with Fire Blast, Arcane Blast or a missile is no longer left on the bar after it hit.

- Spells cast at a mob in melee range (e.g. Arcane Wrath, then Fire Blast) no longer stay on the target's bar for a second after they hit.
- Arcane Missiles: when lag delays one missile and the next lands right behind it, both now count (solo). Before, the bar kept showing a missile that never came.
- Game clients in other languages (German, French, Spanish, Portuguese, Russian, Korean, Chinese): your spells' tooltips are now read by the order of their numbers, taken from the game's own texts, instead of English words. Damage, DoTs, heals and shields of your spells are predicted from the first cast instead of only after learning. Some class-specific details still need an English client (see the next updates).
- Other client languages: class rules (seals and judgements, Ignite, Wrack, Overload, Bestial Wrath, Swiftmend, Stings, imbues...), talent effects and spec detection now recognise spells by their ID instead of their English name.
- Other client languages: finisher combo-point rows, seals and judgements, Shadow Word: Death's backlash, Shaman imbues, mana regeneration effects and drinks, food, potions and bandages on hover are read from your tooltips too.
- Paladin: switching seals mid-fight made both seals learn far too little per hit (each seal's damage was spread over every hit of the fight). Each seal now counts only the hits made while it was up.
- Your auto-attacks and weapon strikes now learn each mob's own armor. Mobs with little armor for their level (spiders, ghosts) were predicted 20-25% too low; after two fights against a mob, its own value is used.

