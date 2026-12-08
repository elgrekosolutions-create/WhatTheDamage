wands, ranged autos , melee autos of player

Pets: your pet and party pets getting predictions under real attack.
Spell schools: check that a Fireball learns school=Fire resist=…. Spells with no tooltip text, like Throw, still have no school. I could treat throw/shoot-type spells as physical.

Old under-counted melee samples (Bloodsail Mage 2–3, Embi Horncut 2, Raider 2/3/13) are being pushed out slowly, as you chose. They're also in the starter data for new users.
The armor and resistance formulas are the Classic ones. Nobody has confirmed them for Forever, and the armor check lines need more fights to judge.
Fights where a mob both casts and melees still fall back to the time-based hit count, which is unreliable.
More classes, levels and zones are needed. That will come from your play, and later from sharing.
Planned features

Time-to-death readout (HP ÷ predicted damage per second) for healers.
Mouseover tooltip on each segment listing its sources.
A combined bar of incoming heals versus incoming damage (partly there: your HoTs show green).
Housekeeping

The Lua Taint line that appears once per fight when aura reads are refused. It's handled, but it's noisy.

## Exceptions (talents/procs) — future
Engine is in `Model/Exceptions.lua` (+ the entries in `Classes/<Class>.lua`), predictions only in devMode for now. Design each
exception from `reference/forever/classes/*.md` (talent text, node IDs) and `spells.tsv`.
- Ignite: crit flag is readable in combat (UNIT_COMBAT target `flag=CRITICAL`, log 2026-11-30). Build: on a CRITICAL
  WOUND within ~0.3 s of our fire spell landing, replace the expected Ignite with the real one (crit x rank x 8%,
  4 s DoT); learn Ignite per fire cast from the meter after combat. Crits could also bump the cast segment itself.
- Bloom: needs an in-game check (Rejuvenation/Regrowth expiry, spirit readable or cached).
- Talent rank: Forever talents share one spell ID per rank -> `Exceptions.NodeRank` (C_Traits), unconfirmed.
- Next candidates: go through each class's talents for "when X expires/crits/procs" effects.

plan for exceptions to also handle class and spec passive defences or procs

