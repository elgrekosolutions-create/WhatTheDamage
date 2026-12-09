## 1.11.0

Class mechanics
- Every class now has its own rules for the abilities that don't simply hit for their tooltip number:
  - Warrior: Execute counts your extra rage. Deep Wounds appears on the target after your melee crits. Spearing Strike shows its extra damage against Giants and Dragonkin.
  - Rogue: finishers count your combo points (and Ferocious Bite your extra energy for druids). Death Mark shows on the marked target what it will burst for: the share of your damage stored so far, up to its cap.
  - Mage: Ignite appears on the target when one of your Fire spells crits, and rolls into an Ignite that is already burning. Winter's Chill stacks raise your next Cone of Cold.
  - Warlock: Conflagrate removes your Immolate unless Shadow and Flame keeps it. Shadow and Flame's +4% per rank Shadow damage after Conflagrate (Fire after Shadowburn) shows on your hits and DoTs. While you channel Wrack, your Corruption, Siphon Life and Bane of Agony show the extra damage from ticking twice as fast.
  - Hunter: a new Sting replaces your Serpent Sting. Bestial Wrath raises your pet's predicted hits by 50% and no longer inflates what is learned for your pet. Lacerating Strikes adds Mongoose Bite's bleed.
  - Shaman: weapon imbues (Flametongue, Frostbrand, Windfury) add to each melee hit. Lightning Overload shows a second, faded half-damage bar while Lightning Bolt or Chain Lightning is cast or flying; it disappears as soon as it's clear the bolt didn't overload.
  - Druid: Swiftmend heals for the full Rejuvenation or Regrowth on its target, and the HoT keeps ticking.
  - Priest: Shadow Word: Death shows its backlash on your own health bar.
- Talents that lengthen DoTs and HoTs are counted, for you and for other players: Nature's Splendor (Moonfire, Insect Swarm, Rejuvenation, Regrowth), Blood Splatter (Rupture, Garrote), Improved Shadow Word: Pain, Call of Flame (Flame Shock).
- Talent data rebuilt from the current WoW Forever client. The earlier data predated the November hotfixes (for example, Aggression is now 30% and Mental Dexterity 100% of Intellect).

Stats page
- The player stats page (Inspector, "Stats and talents") is laid out like the game's character stats: Attributes, Spell, Melee and Gear sections with hover details.
- Talents that add stats (Champion of the Light, Mental Quickness, Careful Aim, Predatory Strikes, +Intellect/Spirit/Agility talents and more) show as a green + on the player's gear once their spec is known, and count in their predictions.

Fixes
- Innervate (and Evocation) showed far too much mana on your mana bar: your regen was read again after the buff was on you and multiplied a second time. The bar now shows only the mana the effect adds on top of your normal regen.
- Caster mobs that cast only now and then (Defias Evoker) showed their melee on you between casts while standing at range, and their melee was learned wrong after the fight. A mob that hardcasts now only shows melee when it is within 10 yards of you, never while casting or for half a swing after.
- Your own melee swing showed on your target while you cast from range. It now hides while you cast, for half a swing after (the swing timer restarts), when auto-attack is off, when the target is out of melee range (when the game tells us), and once your swings stop landing.
- Bane/Curse of Agony on your target showed far too little after its first second (70, then 35). It now shows the damage still to come, growing ticks included. DoTs that tick faster than every 3 sec (Agony, Fireball's burn, Holy Fire, Insect Swarm, Mind Flay) use their real tick rate.
- Allies' DoTs on your target vanished mid-fight in dungeons. Once the game stops letting addons read debuffs, the DoTs already seen keep counting down until they run out (or you switch target).

