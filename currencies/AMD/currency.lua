-- Currency pack AMD (Armenian dram) for NewCurrencyCore. Restart the game after editing.
-- The pack is this folder (ue4ss/Mods/NewCurrencyCore/Currencies/AMD) plus NewCurrencyAMD_P.pak (its gameplay
-- tags) and NewCurrencyAMD_Story_P (story quests, clients, validation rules) in Content/Paks/~mods.
return {
    -- Currency code used in the game's tags: Object.Property.Denomination.<code>.<value>.
    -- It is written into save files: do not change it once you have such bills in a save.
    code = 'AMD',
    name = 'Armenian dram',
    -- Position on the XXL counter currency button among the packs (smaller first).
    order = 30,
    -- Symbol shown by counters and quest texts (the sign is in NewCurrencyCore's fonts).
    symbol = '֏',
    -- Units of this currency per 1 USD (the game uses EUR 1, GBP 1, JPY 100).
    ratePerUSD = 385,
    -- Bill denominations: the six notes of the Central Bank of Armenia's 2018 series and the 100 000 note
    -- of 2009. Textures are Textures/AMD_<value>.png and Textures/AMD_<value>_UV.png (1024x1024, same
    -- layout as the game's bills), the counter icon Textures/AMD_Sign.png.
    denominations = {1000, 2000, 5000, 10000, 20000, 50000, 100000},
    -- Vanilla bill whose materials (normal, fake, rare) are reused with our textures.
    baseDenomination = 'Object.Property.Denomination.EUR.50',
    -- Pack band (paper strap) colours, sRGB hex: a cream band (tapeBase) with a stripe in the colour of
    -- the bill. The scanner badge of a bill uses the same colours. One palette for all packs (COLORS.md
    -- next to the art): the bills of one currency far apart, no near twins across currencies; the
    -- drawings are tinted to it.
    tapeBase = 'F6EDBC',
    tapeColors = {
        [1000] = '3F8074',   -- grey teal
        [2000] = '97555D',   -- dusty rose
        [5000] = 'E56861',   -- coral
        [10000] = '76399F',  -- violet
        [20000] = '4FB68B',  -- mint
        [50000] = 'CA9D24',  -- gold
        [100000] = '005585', -- deep blue
    },
    -- Stand-ins for heaps of bills when NewCurrencyCore_Niagara_P is missing or out of free renderers:
    -- each denomination is drawn as the vanilla bill of a similar colour (game suffix after Denomination.).
    pileLookalike = {
        [1000] = 'GBP.5',     -- turquoise
        [2000] = 'GBP.50',    -- crimson rose
        [5000] = 'GBP.10',    -- peach
        [10000] = 'JPY.1000', -- lilac
        [20000] = 'EUR.100',  -- light green
        [50000] = 'JPY.5000', -- cream yellow
        [100000] = 'EUR.20',  -- light blue
    },
    -- Let clients add this currency as the "other currency" in mixed money.
    allowInCurrencyMix = true,
    -- Root of the gameplay tags that keep the XXL counter choice in saves (declared in the pack's tags ini).
    xxlTagRoot = 'NewCurrencyAMD',
    -- Story chain and then endless dram orders (story_data.lua in this folder, assets in
    -- NewCurrencyAMD_Story_P). startReputation: level that starts it.
    story = {enabled = true, startReputation = 19},
}
