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

