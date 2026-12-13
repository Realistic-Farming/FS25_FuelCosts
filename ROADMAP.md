# Roadmap: FS25_FuelCosts

> Ecosystem role: **Markets and Economy** · Part of the Realistic Farming connected suite
> Status: FILLED from the ecosystem audit/baseline.
> Forward-looking only. Shipped history lives in CHANGELOG.md and the releases.

## How to use this file
- Populate the milestones below from the audit baseline once it lands.
- Each item should be small enough to map to a `TODO.md` entry.
- Keep it honest: near-term is committed, mid-term is intended, long-term is aspirational.

## Current baseline
- Version at baseline: see modDesc.xml (price-oracle build)
- Audit reference: ecosystem-dev-tracking Point 1-3 (FS25_FuelCosts, 2026-06-29)
- Baseline date: 2026-06-29

## Near-term (next release cycle)
- [ ] Keep the price-read API stable for consumers: getDisplayPrice(), getTrend(), getPriceStatus() are the contract; do not rename.
- [x] 2026-07-26 bug sweep: FC-001 (compounding multiplier) and FC-006 (MP sync multiplier placement) fixed and merged to main.

## Mid-term (this season)
- [x] Bedrock migration scope DECIDED and built: adopted all four engines (StateLedger + NetworkSync + MasterHUD + SettingsHub, delegate-when-present; commits 3a9ef4b + 03d22e8). Price stays a no-addMoney oracle. Whole-wave two-machine MP test still owed.

## Long-term / aspirational
- [ ] Richer fuel market (regional prices, supply shocks, seasonal swings) without breaking the read API.

## Cross-mod / ecosystem dependencies
- [ ] Consumers reading the price (DairyCore and others) depend on the read API staying stable.

## Deferred / parked
- `logOperatingRun()` / an operating-cost registration API: explicitly not built. Companions compute cost from the price. Do not add it.

## 2026-10-14 (Fred (via Desk)): keyboard defaults (Wizard, #26)

- [x] Open Fuel Settings is bound to Right Shift + F (it was unbound). Toggle HUD stays on Right Shift + U; HUD edit moves from Right Shift + V (Soil's Variable Rate) to Right Shift + minus. The settings panel's close hint names the live key only when one is bound, and otherwise reads 'click X to close' (`src/utils/FcLiveKeyLabel.lua`). Open Fuel Settings not opening from a cab is a separate open report (TESTING row 18). (Wizard's #26, merged at 4d40b9a6 on 2026-10-11, one PR of his keyboard-defaults wave.)
- The in-game check is TESTING row 534. Docs by Fred's catch-up (R-51), on Tyson's word of 2026-10-14.

## 2026-10-14 (Fred (via Desk)): the build script packs only the mod (MAINTENANCE row 313)

- [x] `build.sh` keeps the `.git` file out of the zip on both paths, and its Python fallback (taken when there is no `zip` command, as in Git Bash) names the zip `FS25_FuelCosts.zip` instead of after the folder, so `--deploy` copies the zip it just built rather than a missing or stale one.
- Build tooling only, no in-game check (TESTING row 575). Found by a fleet sweep that built every mod once from development in a throwaway worktree, on Tyson's word of 2026-10-14.

## 2026-12-09: shared setting changes reach every player in multiplayer (#34)

- [x] In multiplayer, an admin (master user) who changes a shared Fuel Costs setting (Mod Enabled, Base Fuel Price, Difficulty, Price Volatility, Seasonal Effects, Market Shocks, Debug Mode) changes it for the whole server. The server checks that the sender is a master user and that the value is valid, applies it with its price effect, saves it, and sends the new value (and, after a Base Fuel Price or Difficulty change, the new price) to every player. A change by the host of a listen server now reaches the other players too. Before, a change stayed on the machine where it was made.
- [x] Unit tests: 138 passed, 0 failed (new `FC-34-settings_events_test.lua`, 91 checks; 43 passed, 39 failed on the unchanged source). Mutation battery: 15 of 15 killed.
- [~] Not proved: multiplayer on a second machine, and the in-game single player check (written, not run yet). A player who joins does not get the current shared settings yet.

## 2026-12-05: season values follow the game's season numbers (#31)

- [x] Each season uses its own fuel price factor (spring 0.97, summer 1.00, autumn 1.05, winter 1.10), and the Fuel tab shows the correct season name, percent and color. Before, each season used the factor and name of the next season, and winter used none ("?", +0%).
- [x] Unit tests: 74 passed, 0 failed (new `FC-31-season_numbering_test.lua`, 27 checks; 5 passed, 22 failed on the unchanged source). Mutation battery: 13 of 13 killed.
- [x] In game (FS25 1.25.1.0, single player, time run through all four seasons): development 4 passed, 20 failed; this branch 24 passed, 0 failed.
- [~] Not proved: multiplayer. The season factor still moves only the limits of the daily price band, not the price itself (a separate finding, problem 3 of proposal #35, not changed here).

## 2026-12-06: one diesel price for each game month, based on the map price (#35)

- [x] The diesel price changes once at the start of each game month and holds for the full month, the same at any days per month. The normal price is the map's own DIESEL price x difficulty (1.50 on Zielonka at Realistic, not the old 1.20). A slow trend, approximately one market event a year (15 to 35%, build then fade) and the season effect (spring +3%, summer 0%, autumn +2%, winter -5%) move the price, between 0.60x and 1.80x of normal. One message at each new month. Base Fuel Price, `FuelCostsSetPrice` and the force tick are removed; Price Volatility is now Price Movement.
- [x] Unit tests: 427 passed, 0 failed across 9 files (on the unchanged source the new tests give 47 passed, 6 failed, and 7 files stop with a Lua error). Mutation batteries: 79 of 79 mutants killed in seven batteries. Reference model and test vector in `tools/test/model`.
- [x] In game (FS25 1.25.1.0, single player, Zielonka, automated A/B test): development 10 passed, 19 failed (14 of the 19 only because the monthly model and its message do not exist there); this branch 30 passed, 0 failed, and 6 passed, 0 failed after a reload of its save. Not run in game: the old-save start rule.
- [~] Not proved: multiplayer (a second machine), other maps, old-style fuel pumps, the station charge on Easy and Hard, the panel and HUD on screen. The new description text in 25 languages is not checked by native speakers.

## 2026-12-09: a player who joins gets the fuel price without NetworkSync (#33)

- [x] On a server without NetworkSync, a player who joins now gets the server's fuel price (with F, last month's price and the month counter) at once. Before, the player kept the client's own start price until the next game day: the client asked once, early in its load, and the server dropped the question.
- [x] Unit tests: 540 passed, 0 failed across 11 files (new `FC-33-join_price_test.lua`, 24 checks, with a listen server and a re-sourced `main.lua`; 6 passed, 18 failed on the unchanged source). Mutation battery: 12 of 12 killed.
- [~] Not proved: a real join on a second machine (multiplayer), and the in-game single player check of the join hook (written, not run yet).

## 2026-12-13: money shows in the game's currency (FC-T8, currency part)

- [x] The fill message, the monthly price message, the HUD price and the price on the Fuel tab show money in the currency the player chose in the game settings (dollar, euro or pound), the sign in front and the game's own decimal and thousands separators, as many base game screens show money. The price per litre keeps its 4 decimals and the cost its 2. Before, three of them and the `FuelCostsTestNotif` test message showed a fixed "$", and the monthly message showed no sign. The number does not change: the game adds only the sign.
- [x] Unit tests: new `FC-currency-format_test.lua`, 37 checks, with the game's currency sign and separators; on the unchanged source 7 passed, 11 failed, and the file stopped with a Lua error. New `currency-format-check.mjs` checks every language of `modDesc.xml`: 106 problems on the unchanged source, 0 now. Mutation battery: 21 of 21 killed. Suite 577 passed, 0 failed (540 on the unchanged source plus the 37 new checks).
- [~] Not proved: in game with euro and pound set, and multiplayer.
