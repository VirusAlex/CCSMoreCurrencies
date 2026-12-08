-- Currency pack RUB for NewCurrencyCore. Restart the game after editing.
-- The pack is this folder (ue4ss/Mods/NewCurrencyCore/Currencies/RUB) plus NewCurrencyRUB_P.pak (its gameplay
-- tags) and NewCurrencyRUB_Story_P (story quests, clients, validation rules) in Content/Paks/~mods.
return {
    -- Currency code used in the game's tags: Object.Property.Denomination.<code>.<value>.
    -- It is written into save files: do not change it once you have such bills in a save.
    code = 'RUB',
    name = 'Russian ruble',
    -- Position on the XXL counter currency button among the packs (smaller first).
    order = 10,
    -- Symbol shown by counters and quest texts (the sign is in NewCurrencyCore's fonts).
    symbol = '₽',
    -- Units of this currency per 1 USD (the game uses EUR 1, GBP 1, JPY 100).
    ratePerUSD = 100,
    -- Bill denominations. Textures are Textures/RUB_<value>.png and Textures/RUB_<value>_UV.png
    -- (1024x1024, same layout as the game's bills), the counter icon Textures/RUB_Sign.png.
    denominations = {5, 10, 50, 100, 200, 500, 1000, 2000, 5000},
    -- Vanilla bill whose materials (normal, fake, rare) are reused with our textures.
    baseDenomination = 'Object.Property.Denomination.EUR.50',
    -- Pack band (paper strap) colours, sRGB hex: a cream band (tapeBase) with a stripe in the colour of
    -- the bill. The scanner badge of a bill uses the same colours. One palette for all packs (COLORS.md
    -- next to the art): the bills of one currency far apart, no near twins across currencies; the
    -- drawings are tinted to it.
    tapeBase = 'F6EDBC',
    tapeColors = {
        [5] = '009C6F',    -- emerald
        [10] = '876D08',   -- dark olive
        [50] = '7099C4',   -- steel blue
        [100] = 'C38A6A',  -- tan
        [200] = '8BB600',  -- lime
        [500] = '925C98',  -- lilac
        [1000] = '00695A', -- dark teal
        [2000] = '086EBB', -- blue
        [5000] = 'C53F35', -- red
    },
    -- Stand-ins for heaps of bills when NewCurrencyCore_Niagara_P is missing or out of free renderers:
    -- each denomination is drawn as the vanilla bill of a similar colour (game suffix after Denomination.).
    pileLookalike = {
        [5] = 'EUR.100',   -- green
        [10] = 'JPY.5000', -- cream yellow
        [50] = 'GBP.5',    -- turquoise
        [100] = 'GBP.10',  -- peach orange
        [200] = 'USD.100', -- light green
        [500] = 'JPY.1000', -- lilac
        [1000] = 'GBP.20', -- green
        [2000] = 'EUR.20', -- blue
        [5000] = 'EUR.50', -- orange
    },
    -- Let clients add this currency as the "other currency" in mixed money.
    allowInCurrencyMix = true,
    -- Root of the gameplay tags that keep the XXL counter choice in saves (<root>.XXL.Slot<n>.<value|All>,
    -- declared in the pack's tags ini). RUB keeps the name of its first version so old saves still work.
    xxlTagRoot = 'NewCurrencyRUB',
    -- Story chain "Ivan and Nikolai" and then endless ruble orders from both of them (story_data.lua in
    -- this folder, assets in NewCurrencyRUB_Story_P). startReputation: level that starts it.
    story = {enabled = true, startReputation = 18},
}
