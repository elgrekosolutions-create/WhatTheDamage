# WoW Forever addon development — working notes

## Target client (verify each beta build)
- WoW Forever runs on the **modern Retail (Midnight) client**, not Classic. Guides describe it as
  "Mainline's 12.1.5-era architecture" with an API "one-for-one" with retail.
- One guide quotes interface number **16001** — unconfirmed. Check in game: `/dump select(4, GetBuildInfo())`
  and put that in `## Interface:` in the .toc.
- Classic/Era addons will not load. Build against the Mainline API only.
- The API changes with every beta build. Re-check anything in this file after a client patch.

## Addon restrictions (the most important constraint)
Blizzard has said Forever uses the **same restrictions as retail Midnight**:
- Combat-relevant data is a **"secret value"**. Addon code can pass it to Blizzard widgets
  (for example `StatusBar:SetValue`, `FontString:SetText`) to *display* it, but cannot read it,
  compare it, do arithmetic with it, or store it.
- In Midnight, `COMBAT_LOG_EVENT_UNFILTERED` is **not delivered to addons**. Assume there is no combat log.
- Unit health, names, creature IDs, and enemy cast spell/target can be secret in combat.
- `UNIT_SPELLCAST_*` events still fire for enemies, but without readable payloads.
- Aura data for units other than the player is heavily restricted.
- Things that are still unrestricted: quest/map/bag/UI-layout addons, anything out of combat, and Blizzard's own
  heal-prediction and damage-meter data.
- Use `issecretvalue(x)` (Midnight API) to guard every read. Never `if hp < x` on a possibly secret value.

## Tooling
- **Editor:** VS Code + the *WoW API* extension (Ketho's `vscode-wow-api`). It provides LuaLS annotations and
  autocompletion for Mainline. Set its flavor to Mainline.
- **Language server:** LuaLS (sumneko), Lua 5.1 semantics.
- **Linting:** `luacheck` with a WoW globals `.luacheckrc`.
- **Libraries** (embed them in `Libs/`, using the Forever/Mainline builds): Ace3 (AceAddon, AceDB, AceConfig,
  AceConfigDialog, AceGUI, AceConsole), LibStub, CallbackHandler, LibSharedMedia-3.0, LibDataBroker +
  LibDBIcon (minimap button), LibSerialize + LibDeflate (export strings).
- **Packaging:** BigWigsMods `packager` (GitHub Action) uses a `.pkgmeta` file. Publish to CurseForge/Wago with
  the "WoW Forever" game version selected.
- **In-game debugging:** `/dump`, `/fstack`, `/etrace` (event trace), `/tinspect`, BugSack + BugGrabber,
  `/console scriptErrors 1`, `/reload`.
- **API reference:** warcraft.wiki.gg (Mainline pages, plus the Patch 12.0 API changes / secret values pages).
  In-game: `/api` (Blizzard_APIDocumentation).

## Addon folder location
`<WoW install>/_forever_/Interface/AddOns/<AddonName>/`. The flavor folder name may differ; check the install
directory. CurseForge/Wago pick it automatically.

## Confirmed on this machine
- Install: `E:\World of Warcraft\_forever_\`, interface 16001.
- Details ships `parser_nocleu.lua` and uses `C_DamageMeter` (GetCombatSessionSourceFromType(sessionType,
  Enum.DamageMeterType.DamageTaken, guid) -> combatSpells[] {spellID,totalAmount,creatureName,isAvoidable,...}).
  This confirms there is no CLEU and that the damage meter is the sanctioned data source.

## IncomingDamage addon
- Source: `IncomingDamage/`. Deploy with `deploy.bat` (copies with robocopy /MIR) or `deploy.bat link` (junction). Then `/reload`.
- Logs, probes and samples are saved in `E:\World of Warcraft\_forever_\WTF\Account\*\SavedVariables\IncomingDamage.lua`
  (written on /reload or logout). Read that file directly; the user doesn't need to paste it.
- Learning model: during combat, predict from the DB only. Learn from HP deltas when health is readable, and
  from the post-combat C_DamageMeter damage-taken breakdown.
- Module layers: Util (Secret, Log) -> Data -> Config -> Track (Units, Health, Casts, Auras) -> Model
  (Mitigation, Samples, Attribution, Colors, Estimator + Model/Providers/*) -> Source (DamageMeter) -> UI.
- To add a new kind of predicted damage, add a provider file that calls `ns.Estimator:Register{ Collect = ... }`.
- Bars: our own "ghost" StatusBar positioned by coordinates over each Blizzard bar (never anchored to it).
  Segments are reverse-fill StatusBars that get secret max HP straight from the API, so the client
  computes their width. Modules talk through `ns:On/ns:Fire`
  "ID_*" events. Only Util/Secret.lua touches raw secret values.

## Learned data (never lose it)
- Learned data is in SavedVariables (`IncomingDamageDB.samples`, `.damaging`, `.travel`). WoW writes it only on
  /reload, logout or a clean exit. A crash loses the session since the last write.
- `deploy.bat` backs it up to `data/backups/IncomingDamage-<stamp>.lua` and `data/IncomingDamage-latest.lua`
  before every deploy.
- Only schema migrations in Config.lua may delete samples, and only provably bad data (v3/v4 dropped melee
  samples learned with broken formulas). Mention any such migration to the user.

## Options / developer mode
- `UI/Options.lua` has two pages. **General** is for anyone who installs the addon. **Developer** (sub-page) holds
  diagnostics, model tuning, experimental and not-yet-implemented switches.
- `devMode` (default false; on for the developer's profile via migration v6) gates the log button, auto probes,
  `bar` composition lines and `perf` lines. Put new diagnostics behind it, and new user-facing settings on General.

## Logs from the user
- The user pastes in-game logs into `logs/*.txt`. Each paste starts with `## IncomingDamage vX build Y` and each
  session starts with `==== session start: ... ====`.
- `logs/CURRENT_BUILD.txt` (written by deploy.bat) holds the latest deployed build. Ignore lines from older
  builds when diagnosing, and say so if a log only contains old builds.

## Performance
- `Util/Perf.lua` times every `ns:Fire` dispatch (`event:<name>`), every `ns.Util.Ticker` (`tick:<name>`), every
  queued job (`job`) and the log window refresh (`ui:logwindow`). Calls over 8ms are logged as `[W] perf spike`,
  and a `perf ---- fight + post-combat` summary is logged 12s after each fight. `/idmg perf` reports on demand.
- Rules: use `ns.Util.Ticker` (not raw C_Timer.NewTicker), do post-combat work via `ns.Util.Queue`, and don't
  build strings or tables per event or tick in hot paths.

## Local testing (no game needed)
- `test.bat` runs a `luac5.1 -p` syntax check, `luacheck` (config in `.luacheckrc`) and the scenario sim.
  `test.bat deploy` also deploys if everything passes. Always run it before asking the user to /reload.
- The tools are in `tools/bin/` (Lua 5.1.5, luac, luacheck 1.2.0).
- `tools/sim/wowmock.lua` is a mock client: a virtual clock, C_Timer, frames/events, unit state, and secret
  values that error on compare/math/concat. `tools/sim/run.lua` holds the scenarios. Add one for each new behavior.
- The mock only knows what we taught it. Real API behavior still has to be confirmed in game via the probe/log.

## Project conventions
- Design docs are in `design/`. Read `design/00-feasibility.md` before you write combat code.
- SavedVariables: `IncomingDamageDB` (account-wide) and `IncomingDamageCharDB`.
- Gate every combat-data read with `issecretvalue` and degrade gracefully.
- Keep math modules free of WoW globals so they can be unit-tested offline with busted.
