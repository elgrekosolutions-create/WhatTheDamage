# Changelog

Newest first. `release.bat` copies the section for the version being released into
`releases/<version>/CHANGELOG.md`, so write it before releasing.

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
