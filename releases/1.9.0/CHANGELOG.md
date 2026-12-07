## 1.9.0
- Dual wielding (rogues, warriors, hunters, shamans): your off-hand now has its own swing timer and its own
  predicted hit (always the smaller one: only the main hand gains from attack power), and melee learning no
  longer mixes the two weapons.
- Ranged weapons (bows, guns, thrown) now take the mob's armor into account at levels you have no data for
  yet; hits learned on low-level mobs no longer carry over as if armor didn't exist. Wands are treated as
  magic (no armor) and learned separately.
- Smoother end of combat: the checks that run when a fight ends (spec, talents, weapon speed, frame
  positions, group) are now spread over the next frames instead of all at once.
- Fixed a short lag spike when targeting or mousing over other players: their gear is now read a few
  items per frame instead of all at once, and enemy players are no longer queued for inspection.
- Fixed: right after your spell landed, other damage on the target (DoT ticks, your pet) could make the
  landed spell show a second time, so the prediction jumped ahead of the health bar for a moment.
- Damage predicted while you have an absorb shield (Sacrifice, Power Word: Shield) now comes off the shield
  first instead of being shown coming off your health.
- A mob casting a heal now shows the heal on its health bar when it is the only enemy fighting you (with
  more enemies around, which one it heals can't be told, so nothing is shown). Enemy heals are no longer
  mistaken for damage aimed at you.
- Spell power guesses for other players are higher at mid and high levels (they were well below real
  characters), so predicted spell hits from players you have no data on are bigger.
- Predicted damage on a health bar is now ordered by age: the newest cast or DoT sits next to the health
  edge, the oldest furthest left. Spells already in flight stay next to the health edge.
- Pet abilities that do no damage (the Voidwalker's Torment taunt) no longer show predicted damage on the
  target's health bar.
- Other players' spec is now also recognised from the abilities they fight with (a druid using Maul and
  Claw is Feral), not only from talent spells. Specs found this way are assumptions shown with how sure
  they are (e.g. "Feral (60% sure)"), getting surer with each fight; talent spells still win when seen.
- Your own gear (spell power, healing, attack power, weapon) is now read too and shown for your characters.
- The log is now kept per character, so switching characters no longer mixes or pushes out another
  character's log.
- Fix: after inspecting a player, their abilities now use the attack power from their gear (weapon
  abilities ignored it before), and the Inspector says when a value comes from their inspected gear.
- Fix: heals cast with your self-cast key (whatever you bound it to in the game's settings) now show on you,
  not on your target. With a friendly NPC targeted, heals that land on you show on you instead of on the
  NPC (where they vanished a second later).
- Fix: Drain Life now counts down one tick at a time over the channel instead of showing one lump, and its
  healing on you is shown on your health bar while you channel.
- Fix: Immolate (and other spells with a DoT) now show only their direct hit while you cast them; the DoT
  appears when the spell lands. Before, the cast showed hit + DoT together, which looked like far too much.
- Fix: your DoTs no longer disappear when your pet's (or a groupmate's) attack is dodged or parried right
  after the DoT landed. Spells can't be dodged or parried.

