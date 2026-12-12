# Reference model of the monthly diesel price (issue #35)

The files in this folder are not part of the mod. They are the reference for the Lua tests in `tools/test/lua/FC-price-model-*_test.lua`.

- `simulate.py`: the model in Python (`Rng`, `Model`, `MonthCounter`). It prints the statistics that the stats test checks, and it made `test_vector.txt`. Run it with `python3 -I simulate.py 3000 12345`.
- `stats_common.py`: the statistics that `simulate.py` uses.
- `test_vector.txt`: seed 12345, the first 6 draws, the factor `F` of months 1 to 24, and the state after 24 steps.
- `vector_check.lua`: an independent Lua port of the month step. It gives the same 24 values.

## The month step

Each step draws exactly 6 numbers `u1..u6`, also when no event starts.

```
z = sqrt(-2 ln u1) * cos(2 pi u2)
v = 0.45 v + 0.018 z                      -- trend
x = 0.88 x + v                            -- level (log units)
each event: a = a + 1; drop it if a > b and shape(b, a) < 0.05
gate open if each event has a > b and shape(b, a) < 0.5
if gate open and u3 < 0.20:
    new event: m = 0.15 + 0.20 u4, sign + if u5 < 0.5 else -, b = 2 + floor(3 u6), a = 1

shape(b, a) = a / b                        while a <= b (linear build)
            = 0.5 ^ ((a - b) / 4)          after the peak (half-life 4 months)

F = exp(w x) * product over events of (1 + w m shape(b, a)) * (1 + S[season]), clamped to 0.60 .. 1.80
P = map DIESEL price * difficulty * F
DEF = map DEF price * P / map DIESEL price
```

`w` is the Price Movement weight: None 0, Low 0.5, Normal 1.0, High 1.25. With Market Events off, the event product is 1. With Seasonal Effects off, `S` is 0. `S`: spring +0.03, summer 0, autumn +0.02, winter -0.05. The generator is Park-Miller: `s = (s * 16807) mod 2147483647`, `u = s / 2147483647`. The products stay under 2^53, so Lua 5.1 doubles compute it exactly.

## Checks

The test files name these checks by number.

| # | Check | Test |
|---|---|---|
| 1 | The Lua generator and month step reproduce `test_vector.txt`: the first 6 draws and the 24 monthly factors, difference under 1e-9 | `FC-price-model-vector_test.lua` |
| 2 | Over 3,000 simulated years, each "Model" value in the targets table below is inside its target | `FC-price-model-stats_test.lua` |
| 3 | Driven through calendar polls at 1, 3, 15 and 28 days per month, the monthly prices are the same | `FC-price-model-calendar_test.lua` |
| 4 | Month rule: a jump of 3 periods in one frame steps 3 times, and the prices after it are the same as without the jump; period 12 to 1 steps once, also when the year number changes in a later frame; a monotonic day that goes back gives 0 steps and resyncs; the first update after `init` gives 0 steps | `FC-price-model-calendar_test.lua` |
| 5 | Save, load, next month: the price is the same as without the save and load (own XML and StateLedger) | `FC-price-model-persist_test.lua` |
| 6 | A setting change does not draw numbers or change `x`, `v`, the events or `s`; a change back gives the same price (F5 panel and SettingsHub) | `FC-price-model-settings_test.lua` |
| 7 | An old save starts at `x = v = 0`, no events, the current calendar, `baseFuelPrice` ignored, one log line; Price Volatility 1 stays 1, and 2, 3, 4 become 3 | `FC-price-model-persist_test.lua` |
| 8 | A new save on a map with DIESEL 1.50 at Realistic writes `1.50 * (1 + S[season])` at load (spring 1.545) | `FC-price-model-calendar_test.lua`, and in game |
| 9 | Months on the safety limit: under 0.5% at Normal, under 2% at High | `FC-price-model-stats_test.lua` |
| 10 | The sync carries the 4 values in `FuelPriceSyncEvent` and in the NetworkSync bridge; a client shows the status from `F`; a client shows the monthly message once for each new month counter, and not on a resend, a join or a setting change | `FC-price-model-sync_test.lua` |
| 11 | In game: at load DIESEL is the map price x season, not 1.20; after one month boundary the price changes once; a 100 L station fill charges 100 x the new price | in game |
| 12 | In game: days per month changed from 1 to 3 in the middle of a game gives no extra month step | in game |
| 13 | In game: period 12 to 1 steps once | in game |
| 14 | In game: save and reload give the same price and the same next month | in game |
| 15 | No HUD text, panel text, message or sync value contains the size, direction, age or remaining months of an event | `FC-price-model-sync_test.lua` |
| 16 | No setting is added; `baseFuelPrice` is removed | `FC-price-model-settings_test.lua` |
| 17 | On a client, a price setting change does not change the client's DIESEL price or model state; `advanceMonths` and `recompute` never run on a client | `FC-price-model-settings_test.lua` |
| 18 | With the mod disabled for 13 game months, the state steps 13 times and the map prices stay; when the mod is enabled again, the model price for that month applies | `FC-price-model-calendar_test.lua` |

## Targets

3,000 game years, seed 12345, all parts on, Price Movement Normal. "Real" gives US retail diesel (EIA, 1994 to 2026), then EU heating gas oil (EU Weekly Oil Bulletin, 2005 to 2026) in brackets.

| Statistic | Real | Target | Model |
|---|---|---|---|
| Monthly change, standard deviation, season off | 4.9% (5.7%) | 4.5 to 6.0% | 5.8% |
| Monthly change, median size, season off | 2.3% (2.8%) | 2.0 to 3.5% | 3.3% |
| Monthly change, standard deviation, all parts | 4.9% (5.7%) | at most 7% | 6.6% |
| Correlation of one monthly change with the next | 0.42 (0.32) | 0.30 to 0.50 | 0.37 |
| Price against normal, p5 and p95 | 0.78, 1.34 (0.76, 1.42) | 0.70 to 0.82, 1.25 to 1.45 | 0.74, 1.30 |
| Mean price against normal | n/a | 0.98 to 1.03 | 1.00 |
| Half-life of a move away from normal | 12 months (10) | 6 to 12 months | 9.3 months |
| Events started a year | n/a | 0.9 to 1.2 | 1.09 |
| Moves of more than 15% in 3 months, a year | 0.70 (0.96) | 0.8 to 1.4 | 1.21 |
| Range inside one game year, median | 22% (24%) | 25 to 35% | 33% |
| Season means (spring, summer, autumn, winter) | small, winter lowest | +3, 0, +2, -5 (each within 0.6 points) | +3.1, -0.1, +1.9, -4.9 |
| Months on the safety limit, Normal and High | n/a | under 0.5% and under 2% | 0.18% and 1.53% |

## Wrong builds and the check that catches each one

| Wrong build | Check |
|---|---|
| Steps each game day, or scales daily rates by days per month | 3 |
| Uses `math.random`, or draws only when an event starts | 1, 5 |
| Steps once for each PERIOD message, not once for each period crossed | 4 |
| Settings change the state, or draw again | 6 |
| Keeps 1.20 or `baseFuelPrice` as the normal price | 7, 8, 11 |
| An event compounds each month (today's shock) | 2, 9 |
| The season moves only the band limits | 2, 8 |
| Sends or shows the event internals | 15 |
| Seasons keyed on 0 to 3, not on the `Season` values | 8, 2 |
| Settings change only through the F5 panel, not SettingsHub | 6 |
| Uses the year field in the month rule | 4 |
| A client computes a price after a local setting change | 17 |
| The calendar poll comes after the `enabled` check, so the market stops while the mod is off | 18 |
| A message on each sync | 10 |
