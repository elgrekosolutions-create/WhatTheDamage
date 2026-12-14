# Changelog

Newest first. Changes go under `## Unreleased` as they are made. Every deploy builds `releases/next/` from it;
`release.bat bump` turns it into the new version's section when uploading to CurseForge.

## Unreleased

## 1.13.1
- Predictions on your target's nameplate no longer blink off when another nameplate leaves the screen
- A Shadow Bolt (or other projectile) at point blank no longer drops off before it actually hits

## 1.13.0
- Lighter on the game: the bars redraw at a third of the rate out of combat when nothing is being cast, and they create about half as much throwaway memory.
- Heals stay on the player you started casting them on when you switch target mid-cast (battlegrounds and groups)
- Wild Growth (and other "target and their party" heals) now shows on every party member, not only the target
- Enemy melee on your health bar no longer blinks on and off in battlegrounds
- Fixed oversized DoT predictions after putting the same DoT on several targets (battlegrounds)
- Predictions no longer blink off for a moment when a bar is re-attached (nameplates)
- Incoming hits from your target no longer vanish from your health bar while its nameplate is off screen

## 1.12.2
- Fixed lag when turning away from a nameplate that showed predicted damage

## 1.12.1

- Pressing another spell near the end of a cast (spell queue) no longer removes the cast's prediction before it lands.

- Fixed "action blocked" errors in busy fights: the bars drawn on nameplates are no longer made part of Blizzard's nameplate frames.

## 1.12.0

- A bolt (Arcane Wrath, Shadow Bolt...) landing together with Fire Blast, Arcane Blast or a missile is no longer left on the bar after it hit.

- Spells cast at a mob in melee range (e.g. Arcane Wrath, then Fire Blast) no longer stay on the target's bar for a second after they hit.
- Arcane Missiles: when lag delays one missile and the next lands right behind it, both now count (solo). Before, the bar kept showing a missile that never came.
- Game clients in other languages (German, French, Spanish, Portuguese, Russian, Korean, Chinese): your spells' tooltips are now read by the order of their numbers, taken from the game's own texts, instead of English words. Damage, DoTs, heals and shields of your spells are predicted from the first cast instead of only after learning. Some class-specific details still need an English client (see the next updates).
- Other client languages: class rules (seals and judgements, Ignite, Wrack, Overload, Bestial Wrath, Swiftmend, Stings, imbues...), talent effects and spec detection now recognise spells by their ID instead of their English name.
- Other client languages: finisher combo-point rows, seals and judgements, Shadow Word: Death's backlash, Shaman imbues, mana regeneration effects and drinks, food, potions and bandages on hover are read from your tooltips too.
- Paladin: switching seals mid-fight made both seals learn far too little per hit (each seal's damage was spread over every hit of the fight). Each seal now counts only the hits made while it was up.
- Your auto-attacks and weapon strikes now learn each mob's own armor. Mobs with little armor for their level (spiders, ghosts) were predicted 20-25% too low; after two fights against a mob, its own value is used.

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

## 1.8.1
- Fix: instant spells like Moonfire no longer show their hit as a faded "in flight" segment for a second
  or so after you cast them. The addon now knows from the game's own data which spells have a projectile
  (and how fast it flies) and which hit right away.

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

## 1.6.0
- New main window, the Inspector (minimap button or /wtd), laid out like a damage meter. Tabs: My characters,
  Enemy players, Allies and Mobs.
  - Left: everyone you've met. Names are in class colour (mobs by type: elite, rare, boss) and levels are
    coloured by difficulty compared to you.
  - Right: their abilities in columns: average, predicted, low, high, instant, over time, samples, last seen.
    Damage and healing are listed separately, ranks of one ability are merged, and you can show one spec at a time.
  - Hover an ability to see how its number is made up (base + coefficient x spell power, or weapon hit + bonus).
    Hold Alt for recent values and where they were learned.
  - Filters: class, level, last seen; zone and type for mobs; friends and guild for allies.
  - The window can be resized. /wtd inspect <name> opens it on someone. The old table is under "Raw data" (/wtd raw).
- Enemy players: every spell of their class is now predicted from their level and estimated gear, including
  spells you haven't seen them use yet.
- Enemy players in battlegrounds: their abilities' real damage per hit is worked out from how many hits land on
  you each fight, and used for all of their predictions.
- Allies: their damage and healing per spell is learned in groups and battlegrounds. Allies are ranked by their
  standing on the damage meter (for example "top 2 damage of 10 in Warsong Gulch").
- Fixed: enemy players didn't show up after battlegrounds (the meter writes names differently).
- Fixed: in battlegrounds, enemy damage was counted again in every fight of a match. Your own damage there is now
  learned too.
- Fixed: Thorns and other "damages attackers" spells were learned as one huge hit. Old values are removed once.
- Fixed: heal-over-time spells (Rejuvenation, Renew) had no base value, so heal predictions were too low.
- Fixed: hunters' ranged abilities used their melee weapon's damage.
- Fixed: you could appear in your own ally or enemy list.
- The starter data shipped with the addon no longer contains any player names.

## 1.5.0
- Paladin seals: seal damage (Righteousness, Fury, Command) is added to auto-attacks and weapon strikes,
  learned per seal from the damage meter.
- Paladin Judgement is predicted from the active seal (Righteousness, Fury, Command damage), and Judgement of
  the Crusader adds its Holy damage bonus to your Holy hits on the judged target.
- Holy Strike (and other "% weapon damage" strikes) use the right share of your weapon hit; they no longer
  teach a far too low weapon hit. Existing paladin melee weapon data learned from them is reset once.
- Melee auto-attack prediction no longer disappears when auto-attack is started from range or a swing goes
  unseen: it shows as due now until the next hit resyncs it.

## 1.4.0
- Druid bear and cat form auto-attacks are predicted: swing speed and weapon damage are remembered per form
  (shift into each form once out of combat to record them). Shapeshifting restarts the swing timer.
- Melee abilities like Claw count as instant hits instead of waiting for a "flight".
- Your pet's melee hits are predicted on your target, learned from the damage meter after each fight.
- Curse/Bane of Agony follows its ramp: weak ticks first, strong ticks last.
- DoTs cut short (mob died, recast) no longer teach a too-low damage per cast: the learned value is scaled
  to the whole cast, so Agony, Corruption and Immolate's DoT aren't underestimated.
- Fixed: wand damage was never learned (the meter lists wand shots as Auto Shot).
- Fixed: the data window's Instant / Over time columns were empty for your own spells.
- Fixed: the log window's close (X) button did nothing.

## 1.3.0
- Your own auto-attacks are predicted on the target: the next Auto Shot / wand shot (from your ranged weapon
  speed, shown once the previous shot has landed) and your next melee swing (swing timer from your weapon speed).
- On-next-swing abilities (Raptor Strike, Heroic Strike, Cleave, Maul) show on the next swing while queued.
- Weapon-based abilities and autos are now "ability bonus + your weapon hit". The weapon hit is learned from real
  damage after each fight, per mob level range, so the target's armor is included; before that, an estimated
  mob armor for its level is used.
- Fixed: another hit landing at the moment your shot left could be taken as that shot landing instantly.
- Fixed: when the damage meter merged two pulls into one fight, your damage per cast was learned 2-3x too high.

## 1.2.0
- Wands and ranged auto-attacks (Shoot, Auto Shot, Throw) are predicted: each shot shows your ranged weapon's
  average hit while in flight, and the real damage per shot is learned after each fight.
- Arcane Missiles and other missile channels follow the real hits: segments leave the bar when their missile
  lands, including at medium and long range and when the mob runs toward or away from you mid-channel.
- Other players' damage, DoT ticks and your own instant spells (Fire Blast) landing during a channel are no
  longer mistaken for your missiles.
- Fixed: with several characters on the account, the distance to your target could stay unknown, so spells used
  close-range flight times at any range.

## 1.1.1
- Fixed: in dungeons and raids, switching target during a cast moved the predicted damage to the new target, and
  your DoTs disappeared from the mob you switched away from. Casts and DoTs now stay on the mob they were cast on
  (shown on its nameplate) and come back to the target bar when you target it again.

## 1.1.0
- Casts now show on the unit you actually cast them on: mouseover, focus and self-cast spells, and heals or
  damage where you switched target mid-cast (for example Regrowth), no longer show on your current target.
- Damage you cast at a mob that isn't your target (mouseover, focus) shows on that mob's nameplate. DoTs put on
  it this way are tracked on that mob.
- Fixed: in raids, heal predictions could appear in the wrong cells. Bars from the raid layout you aren't using
  no longer draw.
- The net HP number is no longer drawn on party and raid frames, where it covered names.

## 1.0.1
- Fixed: weapon-based abilities (Aimed Shot, Heroic Strike and similar) predicted only the tooltip bonus. They
  now predict your weapon hit plus the bonus, and learn from real hits much faster.
- The log keeps more useful information by default (what was learned after each fight, your casts, your spec),
  so problems can be reported and fixed.

## 1.0.0
- Options reorganized: the main page now only has what players need (where to show, what to predict, display,
  colors, sharing). Bar alignment fixes, hit timing, saved data and log settings moved to the Developer page.
- Live preview: while the options are open, your health bar and your target's show example predictions that
  change as you adjust the settings.
- Options open in their own window that you can drag aside (right-click the minimap icon or /wtd options), with
  General and Developer as tabs. The game's AddOns page has a button to open it.
- New settings under "What to predict": My casts and My DoTs can each be turned off.
- Missed and resisted spells are now always removed from the bar (the toggle is gone).
- Sharing redone: tick where to send (party/raid, guild, a player, channels) and press one Send button. Player
  names are suggested as you type, and channels are picked from the custom channels you have joined.
- The learned data window opens from the minimap icon (the options button for it is gone).
- Starter data refreshed.

## 0.20.0
- The learned data window has a new Spec column showing which spec each value was learned in, by talent tree name
  (for example "Fire"). Hybrid builds show both trees ("Hybrid Balance / Restoration") and are kept separate from
  pure builds. Values learned before the spec was known show "Not detected".
- Your spec is now read from your talent points on WoW Forever, so hybrids are recognized.
- Enemy players: when one casts a spell that only one talent tree has, their spec is remembered and what they do
  to you is learned separately for that spec. Their older values are kept and used until the new spec has its own.
- The square button is gone: use the minimap icon, the addon compartment menu or /wtd.
- Fixed an error message logged at every login.

## 0.19.1
- Data sharing is safer against bad actors: whispered data is accepted only from friends, guild members, your
  group and your share partner (new option to also accept it from strangers, off by default). Oversized messages
  are refused, senders that send too much are ignored until you reload, and received data is processed a little
  at a time so it can't freeze the game.

## 0.19.0
- Your own spells are now learned separately for each spec (talent tree). Switching from a healing to a damage
  spec no longer mixes their numbers. Values learned before this version are still used until the current spec
  has its own. The spec is detected from your talents and spells, and only changes outside combat.
- Groundwork for talent and proc effects (such as Ignite and Bloom). Not active yet.

## 0.18.1
- Fixed: after switching characters, predictions on the player bar could sit a few pixels off (too high and to
  the left). The addon now learns where the game really draws the bar and corrects it after a switch. Reload
  once on any character so it can learn this.
- The learned data window now lists the most recently seen entries first.

## 0.18.0
- Projectile timing now accounts for distance: each spell learns a flight time per range band, plus a startup
  time and a speed, so a range it hasn't been cast at yet still gets a sensible estimate. Odd one-off timings
  (a late health update, a lag spike) are ignored.
- Arcane Missiles: a missed health update no longer shifts every later missile by one.
- Arcane Missiles no longer runs one missile ahead of the health bar after another spell lands mid-channel, and
  pinned segments follow the health bar after Arcane Wrath (or any other cast) lands during a channel.
- Area spells (Flamestrike, Arcane Explosion, Blizzard, Cone of Cold) no longer predict several targets' damage
  on one target. They use the tooltip until the game gives a per-target number.
- Segments now stay fully visible in flight (only slightly dimmed) and fade out completely after the hit, so
  the health bar has dropped before they disappear. Your old fade settings are moved to the new defaults unless
  you changed them.
- New setting: Hide segments narrower than N pixels (default 3), so tiny hits on raid bosses don't clutter the bar.
- The log window is read-only (you can still select and copy).

## 0.17.0
- Saved data stays small over years: data not seen for a year (setting: Saved data, 0 = forever), shared copies
  older than 180 days and long-unseen enemy players are dropped at login, in small steps. The store is capped.
- Sharing no longer freezes the game: data goes out in parts, one prepared per frame.
- Learned data window: 200 rows per page, faster search.
- Log detail setting: errors and warnings by default, shorter saved log.

## 0.16.0
- Channeled spells like Arcane Missiles show the whole channel, not just one hit. The bar steps down one hit
  at a time. A proc that halves the channel time still shows every hit, just twice as fast, and pushback drops
  the hits that no longer fit.
- Projectile timing: how long your spells take to fly to the target is learned per distance band, using the
  ranges of your own spells. A finished cast stays on the bar until its hit lands, for at most 1.5 seconds.
- Spells in flight are pinned where the health bar was when they left, so other damage doesn't slide them, and
  they fade out as they fly. Each Arcane Missile in the air gets its own pinned segment.
- Your own spells learn how far off their tooltip they are, so predictions follow buffs, stacks and mana
  bonuses (for example Arcane Wrath, which hits harder than its tooltip says).
- Each spell can get its own color: a shade of your class color, its own color, your class color, or a flat
  color.
- New settings under Options > General: Hit timing (how long a segment stays after the hit, a flight-time
  offset, how far in-flight segments fade, and how long to wait for a hit) and Bar alignment (move the player or
  target overlay by a few pixels if it doesn't line up).
- The data window shows full character names including the surname.
- Fixed: pressing a key while casting or channeling no longer cancels the prediction.
- Fixed: aura errors in combat ("table expected, got secret").

## 0.15.1
- Share learned data with a player, your party or raid, your guild, or a custom channel
  (`/wtd share group | guild | whisper <name> | channel <name>`, or the options page). Data you learned
  yourself always counts most. Other players' data fills in where you have little, counts for less as it gets
  older, and fades out as your own data grows. Your own spell data isn't sent. Sharing only runs out of combat,
  and you choose which channels to accept data from (custom channels are off by default).

## 0.15.0
- New data window (click the minimap icon or `/wtd`): browse everything learned, including your spells and heals,
  enemy players, classes, mobs, melee, DoTs and zones. It has class and player filters and search, and shows
  instant and over-time parts separately. Min, max and average come from the recent samples only.
- Round minimap button (drag to move). Right-click opens the options, Shift-click opens the log. There is also a
  data broker launcher.
- New options page (Ace3), with General and Developer sections.
- Enemy players are remembered by name, and their spells are counted per cast instead of per fight.
- Enemy player damage is estimated from a spell rank and coefficient database for every class (generated from the
  Forever client data), plus a spell power guess by level. The guess is corrected with real combat data per player
  and per class and level.
- Overkill no longer lowers learned damage. Overhealed HoT casts no longer lower learned heals: HoTs and DoTs are
  learned per tick and then multiplied by the number of ticks.
- The log window has a solid background and always draws above the data window.

## 0.14.0
- Ships starter data (enemy casts, melee, DoTs, spell travel times), so predictions work from the first fight
  instead of starting from rough guesses. Your own learned data always takes priority and is never overwritten.
- Melee predictions account for your armor, so data learned on a cloth wearer fits a plate wearer and vice versa.
- Knows damage types: physical attacks and shots (hunters, warriors, rogues) use your armor, spells use your resistance
  to their school. Bear and other forms use that form's armor.
- Melee hit size is counted from hits that actually landed, so dodges and parries no longer shrink it.
- Pets: your pet and party/raid pets show incoming enemy casts and melee aimed at them (option: Pets).
- Cast-time DoTs (Immolate, Corruption, ...) are shown on the target while you cast them.
- Your DoTs stay on each mob when you switch targets: switching back shows them again, and other mobs' nameplates
  show the DoTs you left on them.
- Fixed: damage-over-time segments no longer swap places or flicker when several DoTs are up.
- New icon.
- Remembers which spells each enemy casts, so their casts are predicted even when the game hides the spell.

## 0.13.0
- First public release, as **WhatTheDamage?** (formerly IncomingDamage). Slash command: `/wtd`.
- Predicts incoming damage (enemy casts, DoTs, melee) as an overlay on the player, target, nameplate and
  party/raid health bars, learned from the post-combat damage meter.
- Shows your own DoTs and HoTs on bars.
