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

