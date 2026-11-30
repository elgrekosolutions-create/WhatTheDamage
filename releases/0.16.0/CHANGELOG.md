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

