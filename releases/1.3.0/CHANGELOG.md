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

