## 1.3.0
- Your own auto-attacks are predicted on the target: the next Auto Shot / wand shot (from your ranged weapon
  speed, shown once the previous shot has landed) and your next melee swing (swing timer from your weapon speed).
- On-next-swing abilities (Raptor Strike, Heroic Strike, Cleave, Maul) show on the next swing while queued.
- Weapon-based abilities and autos are now "ability bonus + your weapon hit". The weapon hit is learned from real
  damage after each fight, per mob level range, so the target's armor is included; before that, an estimated
  mob armor for its level is used.
- Fixed: another hit landing at the moment your shot left could be taken as that shot landing instantly.
- Fixed: when the damage meter merged two pulls into one fight, your damage per cast was learned 2-3x too high.

