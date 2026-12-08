-- NewCurrencyCore settings. Restart the game after editing. The currencies themselves are packs in
-- ../Currencies/<CODE> (currency.lua there).
return {
    -- Add the packs' currencies to the XXL money counter currency button (after GBP).
    counterXXL = true,
    -- The XXL counter's currency and denomination buttons open a radial menu (the game's inventory wheel) to pick
    -- from instead of switching to the next one on every press. Mouse, keyboard and gamepad as in the inventory
    -- wheel; right click, Esc or B: cancel. false: the buttons cycle as in the game.
    xxlMenu = true,
    -- How fast that menu appears: 1 as the game's inventory wheel (0.35 s), 2 twice as fast.
    xxlMenuSpeed = 1.5,
    -- Heaps of bills and of packs keep showing a denomination after all of it was taken out (the game only
    -- redraws a heap when it is made or loaded). true: a heap is redrawn when its set of denominations changes.
    heapRestart = true,
    -- Piles of at least heapBigPile bills are read again at most every heapBigEvery seconds while bills come and go
    -- (reading a big pile on every change slowed the game), at once when their size changes by more than 5%. A new
    -- denomination in such a pile shows up to heapBigEvery seconds late. heapBigPile = 0: every change at once.
    heapBigPile = 2000,
    heapBigEvery = 2,
    -- Each pack with a banknote compendium (a board for its bills, as the game's World Banknote Compendium) sells it
    -- in the market and keeps the packs' bills out of the game's board. false: all of that off (boards already
    -- bought then look and work as the game's board).
    compendium = true,
    -- Packs to look for when the Currencies folder cannot be listed (normally every folder there is used).
    knownPacks = {'RUB', 'PLN', 'AMD', 'KZT', 'UAH', 'BYN', 'LSD'},
}
