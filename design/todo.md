Also we need some way to share db data with others, i think addons can use their own channels for that. Have that be an option to grab data from others that have the addon in guild or community or directly

## Sharing (do last)
- Use existing libraries, no custom protocol: AceComm-3.0 (addon channel, chunking, GUILD/PARTY/WHISPER), LibSerialize + LibDeflate (encode). Check for an existing data-sharing lib before writing glue.

Can we make the addon settings a circle attached to the map like other addons

wands


What's left
Waiting on in-game checks

Target switching: check that DoTs stay on each mob across target changes, including on non-target enemy nameplates during combat. Log20 has no target switch with DoTs up.
Pets: your pet and party pets getting predictions under real attack.
Spell schools: check that a Fireball learns school=Fire resist=…. Spells with no tooltip text, like Throw, still have no school. I could treat throw/shoot-type spells as physical.
Data quality

Old under-counted melee samples (Bloodsail Mage 2–3, Embi Horncut 2, Raider 2/3/13) are being pushed out slowly, as you chose. They're also in the starter data for new users.
The armor and resistance formulas are the Classic ones. Nobody has confirmed them for Forever, and the armor check lines need more fights to judge.
Fights where a mob both casts and melees still fall back to the time-based hit count, which is unreliable.
More classes, levels and zones are needed. That will come from your play, and later from sharing.
Planned features

Enemy players: class and level estimates, plus item level from inspect when out of combat.
Minimap button for settings (from your todo.md). LibDataBroker + LibDBIcon are already the planned libraries.
Sharing data with guild, party or other players, using AceComm-3.0 with LibSerialize and LibDeflate. Agreed to come last.
Ideas from the roadmap doc, not started

Time-to-death readout (HP ÷ predicted damage per second) for healers.
Mouseover tooltip on each segment listing its sources.
A combined bar of incoming heals versus incoming damage (partly there: your HoTs show green).
Housekeeping

Automated uploads to CurseForge (BigWigs packager + GitHub Action). It's optional and needs the repo on GitHub.
The Lua Taint line that appears once per fight when aura reads are refused. It's handled, but it's noisy.
## Exceptions (talents/procs) — future
Engine is in `Model/Exceptions.lua` (+ `Model/Exceptions/*.lua`), predictions only in devMode for now. Design each
exception from `reference/forever/classes/*.md` (talent text, node IDs) and `spells.tsv`.
- Ignite: crit flag is readable in combat (UNIT_COMBAT target `flag=CRITICAL`, log 2026-11-30). Build: on a CRITICAL
  WOUND within ~0.3 s of our fire spell landing, replace the expected Ignite with the real one (crit x rank x 8%,
  4 s DoT); learn Ignite per fire cast from the meter after combat. Crits could also bump the cast segment itself.
- Bloom: needs an in-game check (Rejuvenation/Regrowth expiry, spirit readable or cached).
- Talent rank: Forever talents share one spell ID per rank -> `Exceptions.NodeRank` (C_Traits), unconfirmed.
- Next candidates: go through each class's talents for "when X expires/crits/procs" effects.
