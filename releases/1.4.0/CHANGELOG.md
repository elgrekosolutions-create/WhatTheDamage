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

