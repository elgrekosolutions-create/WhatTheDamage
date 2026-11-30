<p align="center"><img src="art/icon-400.png" width="160" alt="WhatTheDamage? icon"></p>

# WhatTheDamage?

A World of Warcraft **Forever** addon that predicts incoming damage on your health bars: enemy casts aimed at you,
melee swings, and the damage-over-time effects you've applied, drawn as segments on your player, target, party, pet
and nameplate bars.

> [!WARNING]
> **This project is vibecoded.** Almost all of the code was written by an AI assistant (Claude) under the
> author's direction, then tested in game and with a local simulator. It has not had a careful line-by-line human
> review. Expect bugs, rough edges and wrong predictions. Use it with caution, don't rely on it for anything that
> matters, and read the code before you build on it.

## Status

Beta. The addon runs on the WoW Forever client (Midnight-era API, interface 16001). That client hides most combat
data from addons ("secret values", no combat log), so the predictions are **estimates**. The addon learns them from
Blizzard's post-combat damage meter, combined with tooltip values and armor/resistance formulas. Those formulas come
from Classic and haven't been confirmed for Forever. The predictions get better the more you play.

## Install

- **CurseForge:** search for *WhatTheDamage?* (game version WoW Forever).
- **Manual:** download a zip from [`releases/`](releases/) and extract it so you get
  `<WoW install>/_forever_/Interface/AddOns/WhatTheDamage/`.

In game: `/wtd` opens the options.

## Development

| Path | What it is |
| --- | --- |
| `WhatTheDamage/` | The addon itself (the only folder that ships) |
| `tools/sim/` | A mock WoW client plus scenario tests, run with `test.bat` |
| `tools/seed/` | Builds the shipped starter data from SavedVariables |
| `design/` | Design notes and roadmap |
| `releases/` | Every released zip with its changelog and manifest |
| `CLAUDE.md` | Working notes: API findings, architecture, release steps |

- `test.bat` checks syntax, runs luacheck and the simulator. It expects Lua 5.1.5, `luac5.1` and luacheck 1.2.0 in
  `tools/bin/`. The binaries aren't in the repo, so download them yourself.
- `deploy.bat` copies the addon into your WoW install. Set `WOW_ADDONS` to your AddOns folder if it isn't
  `E:\World of Warcraft\_forever_\Interface\AddOns`.
- `release.bat` builds a release (see `CLAUDE.md`, section *Releases*).

## License

[CC BY-NC-SA 4.0](LICENSE): fork and modify it freely with credit; modified versions you share must use the same
license; no commercial use.
