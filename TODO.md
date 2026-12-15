# TODO: FS25_FuelCosts

> Ecosystem role: **Markets and Economy** · Part of the Realistic Farming connected suite
> Status: FILLED from the ecosystem audit/baseline, kept current.
> Convention: `[ ]` open · `[~]` in progress · `[x]` done · `[!]` blocked. Newest at the top of each section.

## From the ecosystem audit (Arissani)
- [x] Bedrock migration scope DECIDED: adopt all four engines (delegate-when-present), price stays a no-addMoney oracle. Built - see Cross-mod integration.
- [ ] Confirm the price-read API surface (getDisplayPrice/getTrend/getPriceStatus) is what consumers (DairyCore) need.

## Bugs
- [x] 2026-07-26 bug sweep: FuelCosts bugs fixed and merged to main. FC-001 (compounding multiplier on rolling price) and FC-006 (MP sync applying multiplier to rolling instead of base) fixed. Applied multiplier to `effectiveBase` in clamp range. All closed.

## Features / enhancements
- [ ] None scheduled. The monthly price model (#35) works as designed. Advance warnings of market events need their own proposal.

## Cross-mod integration
- [x] All four bedrock bridges LIVE (delegate-when-present; own FS25_FuelCosts.xml + sync events kept as the standalone fallback). Commits 3a9ef4b + 03d22e8:
  - StateLedger `FuelCosts_Price` (schema 2 since #35: the monthly model state; force-parseFile, overrides the XML state when present; a schema-1 block loads as an old save).
  - NetworkSync price SNAPSHOT (id `FS25_FuelCosts`, channel `FuelCosts_Sync`; since #35 the 4 values price, F, last month's price and month counter; mirrors FuelPriceSyncEvent, delegates _broadcastPrice + client join). No addMoney (price oracle).
  - MasterHUD `FuelCosts_HUD` (price HUD + settings panel; own draw stands down).
  - SettingsHub `FuelCosts` (bare name, selfPersisted, schema-walked). Owed: two-machine MP test.
- [x] Price-read API for consumers: getDisplayPrice(), getTrend(), getPriceStatus() (read-only, pcall + handle gate).

## Docs / localization
- [ ] Keep all 26 languages in step for any new setting.
- [ ] Update README/version on each release.

## Blocked / waiting on
- [x] Bedrock migration DONE - all four bridges built (commits 3a9ef4b + 03d22e8). Only the whole-wave two-machine MP test remains.

## 2026-10-14 (Fred (via Desk)): keyboard defaults (Wizard, #26)

- [x] `modDesc.xml`: FC_OPEN_SETTINGS on Right Shift + F, FC_HUD_EDIT on Right Shift + minus; `src/ui/FuelSettingsPanel.lua` reads the live key through `src/utils/FcLiveKeyLabel.lua` (new, sourced in `src/main.lua`).
- [ ] Open Fuel Settings works on foot but not in a cab (FC-23, TESTING row 18): not traced yet.
- [~] In game (owed): TESTING row 534.

## 2026-10-14 (Fred (via Desk)): build packaging (MAINTENANCE row 313)

- [x] `build.sh`: keeps the `.git` file out of the zip on both paths, and its Python fallback (taken when there is no `zip` command, as in Git Bash) names the zip `FS25_FuelCosts.zip` instead of after the folder, so `--deploy` copies the zip it just built rather than a missing or stale one.
- [x] Built from a worktree (Python fallback; this machine's Git Bash has no `zip`) before and after this change: development wrote `bf-FuelCosts.zip`, named after the folder, with 21 entries, one of them the worktree `.git` file; this branch writes `FS25_FuelCosts.zip` with 20, exactly that file removed, every other entry byte-identical (CRC), nothing added. The `zip` command path gets the same `.git` exclusion but was not run here.
- Build tooling only, no in-game check (TESTING row 575).

## 2026-12-09: settings events in multiplayer (#34)

- [x] `src/ui/FuelSettingsPanel.lua`: `requestChange` sends a shared setting to the server with `FuelSettingChangeEvent.sendToServer` on a client. On the server and in single player it calls the new `applySharedChange`, which holds the old apply code and then broadcasts `FuelSettingSyncEvent` (and the price after a Base Fuel Price or Difficulty change).
- [x] `src/network/NetworkEvents.lua`: `FuelSettingChangeEvent:run` runs only for an event from a client (the check was the wrong way round) and refuses a sender who is not a master user. `parseValue` reads the value by its schema type and refuses unknown and localOnly ids, bad text and values out of the `FuelSettings:validate` range. `execute` applies the change through `applySharedChange`. `FuelSettingSyncEvent:run` writes the value on a client and restores the map prices when the mod is disabled.
- [x] Tests: `tools/test/lua/FC-34-settings_events_test.lua` (91 checks), `tools/test/lua/fc_net_env.lua` (network test fixture), `tools/test/mutate_fc_34_settings_events.py` (15 mutants, all killed). Suite 138 passed, 0 failed.
- [~] Multiplayer on a second machine (owed). In game, single player: written, not run yet.
- [ ] A joining player does not get the current shared settings (needs the join hook of #33). "Reset all" and SettingsHub changes still change only the local copy.

## 2026-12-05: season values follow the game's season numbers (#31)

- [x] `src/config/Constants.lua`, `src/ui/FuelSettingsPanel.lua`: `SEASONAL`, `SEASON_NAMES` and `SEASON_COLORS` keyed by `Season.SPRING` to `Season.WINTER` (1 to 4), not 0 to 3. `src/FuelPriceEngine.lua` fallback `Season.AUTUMN` and panel fallback `Season.SPRING` keep the values the old `2` and `0` gave.
- [x] Tests: `tools/test/lua/FC-31-season_numbering_test.lua` (27 checks), `tools/test/mutate_fc_season_numbering.py` (13 mutants, all killed). Suite 74 passed, 0 failed.
- [x] In game, single player, all four seasons: development 4 passed, 20 failed; this branch 24 passed, 0 failed.
- [~] Multiplayer not tested.
- [ ] The season factor moves only the price band limits, not the price (separate finding, problem 3 of proposal #35).

## 2026-12-06: one diesel price for each game month, based on the map price (#35)

- [x] `src/FuelPriceEngine.lua`: the monthly model (own Park-Miller generator, 6 draws for each month step, month rule from `currentPeriod` and `currentMonotonicDay`, `computeFactor`, save and load of the state). `src/FuelCostsManager.lua`: calendar poll on the server (also while disabled), `onPriceSettingChanged`, `onPriceSync`, the monthly message, the old-save start rule. Sync of 4 values (`FuelPriceSyncEvent`, NetworkSync bridge); StateLedger schema 2; `SEASONAL` keyed by `Season.*` with the season effects.
- [x] Tests: six `FC-price-model-*_test.lua` files, `fc_model_env.lua`, `tools/test/model` (reference model, test vector, the 18 checks), six mutation batteries; the #31 test and battery follow the new season values. 427 passed, 0 failed across 9 files (on the unchanged source the new tests give 47 passed, 6 failed, and 7 files stop with a Lua error); 79 of 79 mutants killed in seven batteries.
- [~] Multiplayer (owed): a join, a client display, an admin change on a dedicated server.
- [ ] A join without NetworkSync gets no price until the next month (#33). A non-host admin's setting change does not reach the server (#34).
- [ ] The new `modDesc.xml` description and the message text in 25 languages: a native-speaker check.

## 2026-12-09: join price without NetworkSync (#33)

- [x] `src/main.lua`: the server sends the price to a joining player from `FSBaseMission.sendInitialClientState` (installed once per game session), only when NetworkSync is not active. The client no longer sends `FuelRequestSyncEvent` from `loadMission00Finished`.
- [x] `src/network/NetworkEvents.lua`: `FuelPriceSyncEvent.sendToConnection(connection)` sends the 4 sync values (`getSyncValues`) to one connection. `FuelRequestSyncEvent:run` answers only on the server (`if connection:getIsServer() then return end`, the check was the wrong way round) and uses the same function.
- [x] Tests: `tools/test/lua/FC-33-join_price_test.lua` (24 checks; it loads `main.lua` twice, as a live re-source does), `tools/test/lua/fc_net_env.lua` (network test fixture), `tools/test/mutate_fc_33_join_price.py` (12 mutants, all killed). Suite 540 passed, 0 failed.
- [~] Multiplayer join on a second machine (owed). In game, single player: the join hook check is written, not run yet.
- [ ] A joining player does not get the shared settings (the area of #34).

## 2026-12-13: money in the game's currency (FC-T8, currency part)

- [x] `src/config/Constants.lua`: `FuelConstants.formatMoney(value, decimals)` builds the money text as many base game screens do (short currency sign from `g_i18n:getCurrencySymbol(true)` in front, a non-breaking space, the game's thousands and decimal separators), with fixed decimals; a plain number (no sign) when the sign function is missing or fails. It does not call `g_i18n:formatMoney`, which drops trailing zeros. `src/FuelHUD.lua`, `src/ui/FuelSettingsPanel.lua`: the price per litre uses it (4 decimals). `src/FuelCostsManager.lua`: the fill message (new `_fillText`, also used by the `FuelCostsTestNotif` console command) and the monthly message pass the money as text (2 decimals), with an English fallback for a missing text and no error out of `update` on an old translation.
- [x] `modDesc.xml`: `fc_notification_fill` and `fc_notification_month` take the money as `%s` in all 26 languages; the fixed "$" and the dash separator are gone.
- [x] Tests: `tools/test/lua/FC-currency-format_test.lua` (37 checks), `tools/test/currency-format-check.mjs` (run by `npm test`), `tools/test/mutate_fc_currency_format.py` (21 mutants, all killed).
- [~] In game with euro and pound set; multiplayer.
- [ ] FertilizerDepot prints the Fuel Costs price with its own fixed "$" (`DepotDialog.lua:268`): its own fix.
