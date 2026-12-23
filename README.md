# More Currencies for Cash Cleaner Simulator

[![Nexus Mods](https://img.shields.io/badge/Nexus%20Mods-More%20Currencies%20and%20Performance-d98f40?logo=nexusmods&logoColor=white)](https://www.nexusmods.com/cashcleanersimulator/mods/201)
[![Version](https://img.shields.io/badge/version-1.3.12-2f80ed)](https://www.nexusmods.com/cashcleanersimulator/mods/201?tab=files)
[![Game](https://img.shields.io/badge/game-Cash%20Cleaner%20Simulator-1b2838?logo=steam&logoColor=white)](https://store.steampowered.com/app/2488370/)
[![UE4SS](https://img.shields.io/badge/requires-UE4SS-555555)](https://www.nexusmods.com/cashcleanersimulator/mods/25)
[![Code: MIT](https://img.shields.io/badge/code-MIT-3da639)](LICENSE)
[![Art: CC BY-NC 4.0](https://img.shields.io/badge/art-CC%20BY--NC%204.0-ef9421)](LICENSE-ART.md)

Currency packs and UE4SS core of [More Currencies and Performance](https://www.nexusmods.com/cashcleanersimulator/mods/201).
Performance part: [CCSPerfFix](https://github.com/VirusAlex/CCSPerfFix).

## Packs

| Code | Currency | Banknotes |
|---|---|---|
| `RUB` | Russian ruble, ₽ | 5, 10, 50, 100, 200, 500, 1000, 2000, 5000 |
| `PLN` | Polish zloty, zł | 10, 20, 50, 100, 200, 500 |
| `AMD` | Armenian dram, ֏ | 1000, 2000, 5000, 10 000, 20 000, 50 000, 100 000 |
| `KZT` | Kazakhstani tenge, ₸ | 200, 500, 1000, 2000, 5000, 10 000, 20 000 |
| `UAH` | Ukrainian hryvnia, ₴ | 1, 2, 5, 10, 20, 50, 100, 200, 500, 1000, 2000 |
| `BYN` | Belarusian ruble, Br | 5, 10, 20, 50, 100, 200, 500 |
| `LSD` | Los Santos dollar (parody, 1:1 to USD) | 1, 2, 3, 5 |

Each pack: textures, story chain, endless orders, banknote compendium. Banknotes only, no coins.

## Installation

- Requires [UE4SS for Cash Cleaner Simulator](https://www.nexusmods.com/cashcleanersimulator/mods/25).
- Release archives: [Nexus Mods](https://www.nexusmods.com/cashcleanersimulator/mods/201?tab=files) (AllInOne, or Core
  plus packs).
- From source: `sh tools/build.sh`, then copy `dist/*/CashCleanerSimulator` into the game folder. Core plus at least
  one pack.

## Repository

| Path | Content |
|---|---|
| `core/ue4ss/NewCurrencyCore/Scripts` | Core (Lua) |
| `core/ue4ss/NewCurrencyCore/OrderAsync`, `TableMerge` | Native helpers (DLL, sources in `tools/`) |
| `core/pak` | Core pak inputs: XXL tags, `fonts.txt` |
| `currencies/<CODE>` | `currency.lua`, `Textures/`, `story/`, tag pak |
| `tools` | Build tools (Python, shell, C#, C) |

## Features

- Banknotes and packs: ordinary, fake, rare, with marks and contamination.
- Exchange rates.
- Currency signs added to the game fonts (`NewCurrencyCore_P`).
- XXL counter: currency cycle, radial menu, choice saved in the save, up to 16 slots.
- Heaps and dryer: pool of Niagara effect copies (`NewCurrencyCore_Niagara_P`).
- Banknote table and materials in paks (`NewCurrencyCore_Denoms_P`, `NewCurrencyCore_Materials_P`), Lua fallback.
- Order amounts capped at 2 000 000 000 (int32 money).

## Compatibility

- Currency Framework 1.13.1-2.0.4 (including Studio 2.0.4 Beta with Core 0.14.3 and Project Packs): series tags coexist, an identical tag keeps the core's currency.
- New Banknotes, AlternateStart, Tier 3 Counter Expansion.

## Configuration

- `Scripts/config.lua`: `counterXXL`, `xxlMenu`, `xxlMenuSpeed`, `heapRestart`, `heapBigPile`, `heapBigEvery`,
  `compendium`, `knownPacks`.
- `Currencies/<CODE>/currency.lua`: `code`, `order`, `symbol`, `ratePerUSD`, `denominations`, `baseDenomination`,
  `tapeBase`, `tapeColors`, `pileLookalike`, `allowInCurrencyMix`, `xxlTagRoot`, `story` (`enabled`,
  `startReputation`, `orderAmount`).

## Build

Requirements: Windows, Git Bash, Python 3 (Pillow, numpy, fontTools), .NET SDK, MSVC,
[repak](https://github.com/trumank/repak), [retoc](https://github.com/trumank/retoc).

1. `tools/local.cfg` from `tools/local.cfg.example`: `GAME`, `TOOLS`, `USMAP` (keys: `tools/env.sh`).
2. `python -I tools/after_update.py --init`: game assets for the builders.
3. Fonts: unpack the files of `core/pak/fonts.txt` from `CashCleanerSimulator-Windows.pak`, run
   `tools/font_signs.py` into `core/pak/NewCurrencyCore_P`.
4. `sh tools/build.sh [--deploy]`. Stories: `sh tools/build_story.sh <CODE>`.

After a game update: `python -I tools/after_update.py` (`--check`, `--verify`).

Not included: game assets, fonts with signs, source drawings.

## License

Code: MIT ([LICENSE](LICENSE)). Textures, stories, portraits: CC BY-NC 4.0 ([LICENSE-ART.md](LICENSE-ART.md)).
