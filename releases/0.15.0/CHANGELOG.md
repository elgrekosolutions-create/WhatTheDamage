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

