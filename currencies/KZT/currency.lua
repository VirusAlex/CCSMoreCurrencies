-- Currency pack KZT (Kazakhstani tenge) for NewCurrencyCore. Restart the game after editing.
-- The pack is this folder (ue4ss/Mods/NewCurrencyCore/Currencies/KZT) plus NewCurrencyKZT_P.pak (its gameplay
-- tags) and NewCurrencyKZT_Story_P (story quests, clients, validation rules) in Content/Paks/~mods.
return {
    -- Currency code used in the game's tags: Object.Property.Denomination.<code>.<value>.
    -- It is written into save files: do not change it once you have such bills in a save.
    code = 'KZT',
    name = 'Kazakhstani tenge',
    -- Position on the XXL counter currency button among the packs (smaller first).
    order = 40,
    -- Symbol shown by counters and quest texts (the sign is in NewCurrencyCore's fonts).
    symbol = '₸',
    -- Units of this currency per 1 USD (the game uses EUR 1, GBP 1, JPY 100).
    ratePerUSD = 450,
    -- Bill denominations: the National Bank of Kazakhstan's notes of the 2006 design family (vertical
    -- front): 200 (2006, still legal tender, replaced by coins as it wears out), 500, 1000, 2000, 5000,
    -- 10000 and 20000. Textures are Textures/KZT_<value>.png and Textures/KZT_<value>_UV.png (1024x1024,
    -- same layout as the game's bills; the vertical front lies sideways in the front zone), the counter
    -- icon Textures/KZT_Sign.png.
    denominations = {200, 500, 1000, 2000, 5000, 10000, 20000},
    -- Vanilla bill whose materials (normal, fake, rare) are reused with our textures.
    baseDenomination = 'Object.Property.Denomination.EUR.50',
    -- Pack band (paper strap) colours, sRGB hex: a cream band (tapeBase) with a stripe in the colour of
    -- the bill. The scanner badge of a bill uses the same colours. One palette for all packs (COLORS.md
    -- next to the art): the bills of one currency far apart, no near twins across currencies; the
    -- drawings are tinted to it.
    tapeBase = 'F6EDBC',
    tapeColors = {
        [200] = '0B98A6',   -- teal
        [500] = '84B6E7',   -- sky blue
        [1000] = 'EF9964',  -- light orange
        [2000] = '759B34',  -- olive green
        [5000] = 'A85400',  -- burnt orange
        [10000] = '6A6DCD', -- periwinkle
        [20000] = '7B2F4A', -- wine (not grey: grey bands look like the game's own)
    },
    -- Stand-ins for heaps of bills when NewCurrencyCore_Niagara_P is missing or out of free renderers:
    -- each denomination is drawn as the vanilla bill of a similar colour (game suffix after Denomination.).
    pileLookalike = {
        [200] = 'GBP.5',     -- turquoise
        [500] = 'EUR.20',    -- light blue
        [1000] = 'GBP.10',   -- peach
        [2000] = 'USD.100',  -- light green
        [5000] = 'EUR.50',   -- orange
        [10000] = 'JPY.1000', -- lilac
        [20000] = 'GBP.50',  -- crimson
    },
    -- Let clients add this currency as the "other currency" in mixed money.
    allowInCurrencyMix = true,
    -- Root of the gameplay tags that keep the XXL counter choice in saves (declared in the pack's tags ini).
    xxlTagRoot = 'NewCurrencyKZT',
    -- Story chain "Baiga" (Bolat-aga and his former jockey Serik) and then endless tenge orders from
    -- both of them (story_data.lua in this folder, assets in NewCurrencyKZT_Story_P).
    -- startReputation: level that starts it.
    story = {enabled = true, startReputation = 20},
}
