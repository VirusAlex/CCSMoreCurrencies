-- Currency pack PLN (Polish zloty) for NewCurrencyCore. Restart the game after editing.
-- The pack is this folder (ue4ss/Mods/NewCurrencyCore/Currencies/PLN) plus NewCurrencyPLN_P.pak (its gameplay
-- tags) and NewCurrencyPLN_Story_P (story quests, clients, validation rules) in Content/Paks/~mods.
return {
    -- Currency code used in the game's tags: Object.Property.Denomination.<code>.<value>.
    -- It is written into save files: do not change it once you have such bills in a save.
    code = 'PLN',
    name = 'Polish zloty',
    -- Position on the XXL counter currency button among the packs (smaller first).
    order = 20,
    -- Symbol shown by counters and quest texts (two letters: the zloty has no sign of its own).
    symbol = 'zł',
    -- Units of this currency per 1 USD (the game uses EUR 1, GBP 1, JPY 100).
    ratePerUSD = 3.7,
    -- Bill denominations: the six banknotes of the National Bank of Poland. Textures are
    -- Textures/PLN_<value>.png and Textures/PLN_<value>_UV.png (1024x1024, same layout as the game's bills),
    -- the counter icon Textures/PLN_Sign.png.
    denominations = {10, 20, 50, 100, 200, 500},
    -- Vanilla bill whose materials (normal, fake, rare) are reused with our textures.
    baseDenomination = 'Object.Property.Denomination.EUR.50',
    -- Pack band (paper strap) colours, sRGB hex: a cream band (tapeBase) with a stripe in the colour of
    -- the bill. The scanner badge of a bill uses the same colours. One palette for all packs (COLORS.md
    -- next to the art): the bills of one currency far apart, no near twins across currencies; the
    -- drawings are tinted to it.
    tapeBase = 'F6EDBC',
    tapeColors = {
        [10] = '88401E',  -- rust brown
        [20] = '9A3382',  -- magenta violet
        [50] = '4850AA',  -- indigo blue
        [100] = '3E8133', -- green
        [200] = 'B28000', -- amber
        [500] = '7C7482', -- grey
    },
    -- Stand-ins for heaps of bills when NewCurrencyCore_Niagara_P is missing or out of free renderers:
    -- each denomination is drawn as the vanilla bill of a similar colour (game suffix after Denomination.).
    pileLookalike = {
        [10] = 'GBP.10',   -- brown orange
        [20] = 'JPY.1000', -- lilac
        [50] = 'EUR.20',   -- blue
        [100] = 'EUR.100', -- green
        [200] = 'EUR.50',  -- orange
        [500] = 'USD.10',  -- grey green
    },
    -- Let clients add this currency as the "other currency" in mixed money.
    allowInCurrencyMix = true,
    -- Root of the gameplay tags that keep the XXL counter choice in saves (declared in the pack's tags ini).
    xxlTagRoot = 'NewCurrencyPLN',
    -- Story chain "Remont" (pani Jadwiga and the plumber Zbyszek against the Great Dwarf Wash) and then endless zloty orders from both of them
    -- (story_data.lua in this folder, assets in NewCurrencyPLN_Story_P). startReputation: level that starts it.
    story = {enabled = true, startReputation = 17},
}
