# Changelog

Newest first. `release.bat` copies the section for the version being released into
`releases/<version>/CHANGELOG.md`, so write it before releasing.

## 0.14.0
- Ships starter data (enemy casts, melee, DoTs, spell travel times), so predictions work from the first fight
  instead of starting from rough guesses. Your own learned data always takes priority and is never overwritten.

## 0.13.0
- First public release, as **WhatTheDamage?** (formerly IncomingDamage). Slash command: `/wtd`.
- Predicts incoming damage (enemy casts, DoTs, melee) as an overlay on the player, target, nameplate and
  party/raid health bars, learned from the post-combat damage meter.
- Shows your own DoTs and HoTs on bars.
