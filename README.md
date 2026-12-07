# FS25_FuelCosts — Realistic Fuel Costs

> **Diesel isn't free. Every litre counts.**

![Status](https://img.shields.io/badge/status-stable-brightgreen)
![Version](https://img.shields.io/badge/version-1.0.0-blue)
![Platform](https://img.shields.io/badge/FS25-Farming%20Simulator%2025-green)
![Multiplayer](https://img.shields.io/badge/multiplayer-supported-brightgreen)

---

## What is this?

In real farming, diesel is one of the biggest operating costs — up to 50% of variable expenses on a working farm. In Farming Simulator 25, fuel is completely free. **Realistic Fuel Costs** fixes that.

Fill up at any fuel station and pay the market rate. The price isn't fixed: it changes once a game month, starting from the map's own diesel price. It has a season effect, slow trends, and about one big market move a game year. A player who watches the market and has tank space can save money on a big dip. A player who ignores it pays about the normal bill.

One mechanic. Universal impact. No new systems to learn.

---

## Features

| Feature | Status |
|---------|--------|
| One diesel price per game month, anchored to the map's price | ✅ |
| Season effect (spring +3%, summer 0, autumn +2%, winter -5%) | ✅ |
| Market events (about one a year, 15 to 35% at the peak, build then fade) | ✅ |
| Monthly price notification | ✅ |
| Live price HUD with colour-coded status and trend indicator | ✅ |
| Fill cost notification on refuel | ✅ |
| Configurable price movement, season effect, market events and difficulty | ✅ |
| In-game settings panel (player-assigned key) | ✅ |
| Server-authoritative pricing in multiplayer | ✅ |
| Price state persists across save/load | ✅ |
| Console commands for debugging | ✅ |
| 26-language localization | ✅ |
| MarketDynamics integration (oil price world event) | 📋 Planned |

---

## How It Works

### Monthly Price Model
The price steps once per game month, so 1, 15 or 28 days per month give the same 12 prices a year. The normal price is the map's own diesel price times the difficulty. On top of it come slow trends that pull back to normal (half of a deviation is gone in about 9 months), the season effect, and market events: about one a game year, 15 to 35% up or down at the peak, building over 2 to 4 months and then fading (half gone in 4 months). The price stays between 0.60 and 1.80 times normal. DEF follows diesel by the same ratio. The server owns the price in multiplayer, and the market keeps moving while the mod is disabled. Each new month shows a short notification with the price and its ratio to normal. Nothing tells you in advance where a market event goes.

### Difficulty Multipliers
| Difficulty | Multiplier | Feel |
|------------|-----------|------|
| Simple | ×0.60 | Noticeable but forgiving |
| Realistic | ×1.00 | Real-world ballpark |
| Hardcore | ×1.50 | Fuel costs dominate your margins |

### Price Movement
| Mode | Monthly change (sd) | Price over normal, 5% to 95% of months |
|------|--------------------|----------------------------------------|
| None | 3.3% | 0.95 to 1.03 (season effect only) |
| Low | 4.3% | 0.86 to 1.15 |
| Normal | 6.6% | 0.74 to 1.30 (default) |
| High | 7.9% | 0.68 to 1.37 |

### HUD
A small persistent display shows the current diesel price per litre, colour-coded by market status, with a trend indicator showing the direction since last month:

- **Green**: at or under 80% of the normal price
- **White**: normal range
- **Red**: at or over 125% of the normal price
- **UP / DN / --**: this month against last month

The HUD hides automatically when any game menu is open.

---

## In-Game Settings Panel

Open the settings panel with the *Open Fuel Settings* action (no default key - assign one under Options > Controls > Mods). It has two tabs:

- **Fuel**: live dashboard showing the current price, this month against normal, difficulty, season effect and price movement
- **Settings** — toggle and configure all options without leaving the game

In multiplayer, settings are server-authoritative — only admins can change shared settings. HUD position and notification preferences are local per-player.

---

## Installation

1. Download the latest release zip
2. Drop into `Documents\My Games\FarmingSimulator2025\mods\`
3. Enable in the mod selection screen
4. Start a career save — fuel costs are active from first fill

---

## Console Commands

| Command | Description |
|---------|-------------|
| `FuelCostsInfo` | Show the current price, the normal price, the ratio to normal, status and season |
| `FuelCostsDebug` | Toggle debug logging |
| `FuelCostsTestNotif` | Fire a test flash notification |

---

## Settings

| Setting | Default | Description |
|---------|---------|-------------|
| Mod Enabled | ON | Master toggle |
| Difficulty | Realistic | Normal price = map price x 0.6 / 1.0 / 1.5 |
| Price Movement | Normal | Size of monthly price moves (None, Low, Normal, High) |
| Seasonal Effects | ON | Spring +3%, summer 0, autumn +2%, winter -5% |
| Market Events | ON | Big market moves, about one a year |
| Show Notifications | ON | Fill cost popup on refuel and the monthly price message |
| Show HUD | ON | Live price display overlay |
| HUD Position | Top Left | Screen corner for the HUD |

---

## Compatibility

| Mod | Status |
|-----|--------|
| FS25_MarketDynamics | Planned integration — oil price event will affect fuel price |
| FS25_WorkerCosts | Works alongside — workers burning your fuel costs more when prices spike |
| FS25_RandomWorldEvents | No conflict |
| All other mods | No known conflicts |

---

## Contributing

Issues and PRs welcome. If you find a bug or want to suggest a feature, open an issue. Check `CLAUDE.md` before writing any FS25 API calls.

---

*By TisonK*
