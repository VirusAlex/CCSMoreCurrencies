-- Currency pack UAH (Ukrainian hryvnia) for NewCurrencyCore. Restart the game after editing.
-- The pack is this folder (ue4ss/Mods/NewCurrencyCore/Currencies/UAH) plus NewCurrencyUAH_P.pak (its gameplay
-- tags) and NewCurrencyUAH_Story_P (story quests, clients, validation rules, banknote compendium) in
-- Content/Paks/~mods.
return {
    -- Currency code used in the game's tags: Object.Property.Denomination.<code>.<value>.
    -- It is written into save files: do not change it once you have such bills in a save.
    code = 'UAH',
    name = 'Ukrainian hryvnia',
    -- Position on the XXL counter currency button among the packs (smaller first).
    order = 50,
    -- Symbol shown by counters and quest texts (the sign is in NewCurrencyCore's fonts).
    symbol = '₴',
    -- Units of this currency per 1 USD (the game uses EUR 1, GBP 1, JPY 100). NBU: 45.34 on 2026-11-18.
    ratePerUSD = 45,
    -- Bill denominations, as the user's scans (2026-11-17): 1, 2, 5 and 10 of the 2004-2006 design (Volodymyr,
    -- Yaroslav, Khmelnytsky, Mazepa), 20, 50, 100, 200, 500 and 1000 of the current family (Franko,
    -- Hrushevsky, Shevchenko, Lesya Ukrainka, Skovoroda, Vernadsky) and a 2000 in its style (Stus).
    -- Textures are Textures/UAH_<value>.png and Textures/UAH_<value>_UV.png (1024x1024, same layout as the
    -- game's bills), the counter icon Textures/UAH_Sign.png.
    denominations = {1, 2, 5, 10, 20, 50, 100, 200, 500, 1000, 2000},
    -- Vanilla bill whose materials (normal, fake, rare) are reused with our textures.
    baseDenomination = 'Object.Property.Denomination.EUR.50',
    -- Pack band (paper strap) colours, sRGB hex: a cream band (tapeBase) with a stripe in the colour of
    -- the bill. The scanner badge of a bill uses the same colours. One palette for all packs (COLORS.md
    -- next to the art, tools/palette.py with 0.13 0.08 for the eleven hryvnia notes).
    tapeBase = 'F6EDBC',
    tapeColors = {
        [1] = 'A2B466',     -- yellow green (ochre of the 1)
        [2] = 'BA6B4D',     -- terracotta
        [5] = '038ECF',     -- blue
        [10] = 'A62D3C',    -- crimson
        [20] = '738F69',    -- sage green
        [50] = '774A7C',    -- violet
        [100] = '775F42',   -- brown
        [200] = 'BA488F',   -- magenta
        [500] = 'BB9CA4',   -- dusty rose
        [1000] = '8E7AB2',  -- lavender
        [2000] = '316C89',  -- steel blue
    },
    -- Stand-ins for heaps of bills when NewCurrencyCore_Niagara_P is missing or out of free renderers:
    -- each denomination is drawn as the vanilla bill of a similar colour (game suffix after Denomination.).
    pileLookalike = {
        [1] = 'JPY.5000',    -- cream yellow
        [2] = 'EUR.50',      -- orange
        [5] = 'EUR.20',      -- light blue
        [10] = 'GBP.50',     -- crimson
        [20] = 'USD.20',     -- green
        [50] = 'JPY.1000',   -- lilac
        [100] = 'GBP.10',    -- peach
        [200] = 'GBP.50',    -- crimson
        [500] = 'GBP.10',    -- peach
        [1000] = 'JPY.1000', -- lilac
        [2000] = 'GBP.5',    -- turquoise
    },
    -- Let clients add this currency as the "other currency" in mixed money.
    allowInCurrencyMix = true,
    -- Root of the gameplay tags that keep the XXL counter choice in saves (declared in the pack's tags ini).
    xxlTagRoot = 'NewCurrencyUAH',
    -- Story chain "The Night Before Christmas" (after Gogol: the Dikanka blacksmith Vakula and his mother Solokha) and
    -- then endless hryvnia orders from both of them (story_data.lua in this folder, assets in NewCurrencyUAH_Story_P).
    -- startReputation: level that starts it.
    story = {enabled = true, startReputation = 20},
}
