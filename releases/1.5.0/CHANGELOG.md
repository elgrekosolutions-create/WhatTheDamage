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

