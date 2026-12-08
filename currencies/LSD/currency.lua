-- Los Santos dollar pack for NewCurrencyCore: a parody currency of the GTA city, art drawn 2026-12-01
-- (art/drawn: both sides and the UV layer of each note).
return {
    code = 'LSD',
    name = 'Los Santos dollar',
    order = 70,
    symbol = '\u{E15D}', -- the LSD monogram crossed by two bars, only in the core's fonts (tools/font_signs.py)
    ratePerUSD = 1,
    denominations = {1, 2, 3, 5},
    baseDenomination = 'Object.Property.Denomination.EUR.50',
    tapeBase = 'F5EACD',
    -- the dark side band of each face
    tapeColors = {
        [1] = '1E473F',
        [2] = '2E4175',
        [3] = '6F2B40',
        [5] = '7A5A2E',
    },
    pileLookalike = {
        [1] = 'USD.10',
        [2] = 'EUR.20',
        [3] = 'GBP.50',
        [5] = 'EUR.50',
    },
    allowInCurrencyMix = true,
    xxlTagRoot = 'NewCurrencyLSD',
    -- orderAmount: the share of the game's amount that the orders of the pack's clients ask for (1 = as the game). The
    -- notes are 1 to 5 dollars: an order of 290 000 was some 50 000 bills to sort, so the orders ask for half.
    story = {enabled = true, startReputation = 22, orderAmount = 0.5},
}
