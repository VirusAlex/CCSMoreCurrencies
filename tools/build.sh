#!/bin/sh
# Build NewCurrencyCore and every currency pack (currencies/<CODE>) into dist/, one folder per part laid
# out like the game folder, so that a part is installed by copying its CashCleanerSimulator folder over
# the game's:
#   dist/NewCurrencyCore/      the core: Lua mod, fonts with the currency signs, Niagara heaps, denominations table,
#                              the packs' cooked bill and pack materials
#   dist/NewCurrency<CODE>/    a pack: Mods/NewCurrencyCore/Currencies/<CODE>, its tags pak, its story pak
# Usage: sh tools/build.sh [--deploy]   (--deploy also copies every part into the game)
# Every executable runs through the hidden-desktop host (no windows on the user's screen).
set -e
. "$(dirname "$0")/env.sh"
REPAK="$TOOLS/repak/repak.exe"
DIST="$P/dist"
MODS="Binaries/Win64/ue4ss/Mods"
PAKS="Content/Paks/~mods"

pak() { tool "$REPAK" pack --version V11 --mount-point ../../../ -q "$1" "$2"; echo "  $(basename "$2")"; }

# The paks with changed copies of the game's assets (Blueprints, tables, heap effects) are made from the templates in
# build/ that were taken from one game build (core/.../pak_build.lua). After a Steam update those templates are old:
# say so loudly (the core warns in the game too) until the paks are rebuilt from the new build.
if ! python -I "$P/tools/game_build.py" "$GAME/.." --check "$P/core/ue4ss/NewCurrencyCore/Scripts/pak_build.lua"; then
    echo "WARNING: the game was updated after the paks were made; their copies of the game's assets are old."
    echo "         Run python -I tools/after_update.py (it rebuilds them from the new build's assets)."
fi

# A pak tools/after_update.py could not rebuild for the installed game build is left out until it can be:
# build/zen/<name>.disabled says why. A copy left in dist/ from an earlier build is moved aside, not deployed.
enabled() {
    [ -f "$P/build/zen/$1.disabled" ] || return 0
    echo "  $1: left out ($(head -1 "$P/build/zen/$1.disabled"))"
    for f in "$DIST"/NewCurrencyCore/CashCleanerSimulator/Content/Paks/~mods/$1.*; do
        [ -e "$f" ] || continue
        mkdir -p "$P/build/disabled-dist"
        mv "$f" "$P/build/disabled-dist/"
    done
    return 1
}

# ---------------------------------------------------------------- core
C="$DIST/NewCurrencyCore/CashCleanerSimulator"
mkdir -p "$C/$PAKS" "$C/$MODS/NewCurrencyCore/Currencies"
echo "NewCurrencyCore"
if enabled NewCurrencyCore_P; then pak "$P/core/pak/NewCurrencyCore_P" "$C/$PAKS/NewCurrencyCore_P.pak"; fi
# the heaps need a spare Niagara renderer per denomination of the packs: the pak is rebuilt when they have more
if enabled NewCurrencyCore_Niagara_P; then
    NEED=$(python -I "$P/tools/niagara_count.py" "$P")
    HAVE=$(cat "$P/build/zen/NewCurrencyCore_Niagara_P.count" 2>/dev/null || echo 0)
    if [ ! -f "$P/build/zen/NewCurrencyCore_Niagara_P.utoc" ] || [ "$NEED" -gt "$HAVE" ]; then
        echo "Niagara heaps: $NEED denominations, the pak has $HAVE spare renderers: rebuilding"
        sh "$P/tools/build_niagara.sh"
    fi
    for ext in pak utoc ucas; do cp "$P/build/zen/NewCurrencyCore_Niagara_P.$ext" "$C/$PAKS/"; done
fi
# the packs' denominations in the game's own table (FL_InteractiveObject): rebuilt when the packs' list changes
if enabled NewCurrencyCore_Denoms_P; then
    python -I "$P/tools/gen_denoms.py" "$P/currencies" "$P/build/denoms/wanted.json" > /dev/null
    if ! cmp -s "$P/build/denoms/wanted.json" "$P/build/zen/NewCurrencyCore_Denoms_P.json"; then
        echo "denominations table: the packs changed, rebuilding"
        sh "$P/tools/build_denoms.sh"
    fi
    for ext in pak utoc ucas; do cp "$P/build/zen/NewCurrencyCore_Denoms_P.$ext" "$C/$PAKS/"; done
fi
# the packs' bill and pack materials as cooked assets (textures, material instances, FL_Visual's tables):
# rebuilt when a pack texture or the packs' list changes (its manifest goes into the core's Scripts)
if enabled NewCurrencyCore_Materials_P; then
    python "$P/tools/gen_materials.py" "$P/currencies" "$P/core/ue4ss/NewCurrencyCore/Scripts/vanilla.lua" "$P/build/materials" > /dev/null
    if ! cmp -s "$P/build/materials/manifest.json" "$P/build/zen/NewCurrencyCore_Materials_P.json"; then
        echo "materials: the packs' textures changed, rebuilding"
        sh "$P/tools/build_materials.sh" "$P/currencies"
    fi
    for ext in pak utoc ucas; do cp "$P/build/zen/NewCurrencyCore_Materials_P.$ext" "$C/$PAKS/"; done
fi
# Prebuilt against the matching stock quest generator by StoryBuilder perf-orders.
if [ -f "$P/build/zen/NewCurrencyCore_PerfOrders_P.utoc" ] && enabled NewCurrencyCore_PerfOrders_P; then
    for ext in pak ucas utoc; do cp "$P/build/zen/NewCurrencyCore_PerfOrders_P.$ext" "$C/$PAKS/"; done
fi
# Prebuilt against the matching inventory widget by StoryBuilder perf-inventory-hints.
if [ -f "$P/build/zen/NewCurrencyCore_PerfInventoryHint_P.utoc" ] && enabled NewCurrencyCore_PerfInventoryHint_P; then
    for ext in pak ucas utoc; do cp "$P/build/zen/NewCurrencyCore_PerfInventoryHint_P.$ext" "$C/$PAKS/"; done
fi
# Prebuilt against the matching money pack Blueprint by perf-pack-init then perf-pack-batch (legacy result kept in
# build/perfpack/legacy-production-20261121), then perf-pack-wet: tools/build_perfpack.sh.
if [ -f "$P/build/zen/NewCurrencyCore_PerfPackInit_P.utoc" ] && enabled NewCurrencyCore_PerfPackInit_P; then
    for ext in pak ucas utoc; do cp "$P/build/zen/NewCurrencyCore_PerfPackInit_P.$ext" "$C/$PAKS/"; done
fi
# Prebuilt against the matching coin roll Blueprint by StoryBuilder perf-coin-roll.
if [ -f "$P/build/zen/NewCurrencyCore_PerfCoinRoll_P.utoc" ] && enabled NewCurrencyCore_PerfCoinRoll_P; then
    for ext in pak ucas utoc; do cp "$P/build/zen/NewCurrencyCore_PerfCoinRoll_P.$ext" "$C/$PAKS/"; done
fi
cp -r "$P/core/ue4ss/NewCurrencyCore/." "$C/$MODS/NewCurrencyCore/"
: > "$C/$MODS/NewCurrencyCore/enabled.txt"
cp "$P/README.md" "$C/$MODS/NewCurrencyCore/README.md"

# ---------------------------------------------------------------- currency packs
for dir in "$P"/currencies/*/; do
    CODE=$(basename "$dir")
    O="$DIST/NewCurrency$CODE/CashCleanerSimulator"
    L="$O/$MODS/NewCurrencyCore/Currencies/$CODE"
    mkdir -p "$O/$PAKS" "$L/Textures"
    echo "NewCurrency$CODE"
    pak "$dir/pak/NewCurrency${CODE}_P" "$O/$PAKS/NewCurrency${CODE}_P.pak"
    if [ -d "$dir/story" ]; then
        [ -f "$P/build/zen/NewCurrency${CODE}_Story_P.utoc" ] || sh "$P/tools/build_story.sh" "$CODE"
        cp "$P/build/zen"/NewCurrency${CODE}_Story_P.* "$O/$PAKS/"
    fi
    cp "$dir/currency.lua" "$L/"
    [ -f "$dir/story_data.lua" ] && cp "$dir/story_data.lua" "$L/"
    cp "$dir/Textures"/*.png "$L/Textures/"
    tool "$PYTHON" -I \
        "$P/tools/build_fast_textures.py" "$dir/Textures" "$L/Textures/Fast"
done
echo "built into $DIST"

if [ "$1" = "--deploy" ]; then
    # the game keeps its paks open: deploying into a running game would copy only part of the mod
    if tasklist //FI "IMAGENAME eq CashCleanerSim-Win64-Shipping.exe" 2>/dev/null | grep -q CashCleaner; then
        echo "the game is running: not deployed (close it and run again)"; exit 2
    fi
    for part in "$DIST"/NewCurrency*/; do
        cp -r "$part/CashCleanerSimulator/." "$GAME/"
        echo "deployed $(basename "$part")"
    done
    # the first version of the ruble was a mod of its own: it would register the ruble a second time, and
    # its Niagara pak would hide the core's. The mod is switched off, the pak moved next to the game.
    if [ -f "$GAME/$MODS/NewCurrencyRUB/enabled.txt" ]; then
        mv "$GAME/$MODS/NewCurrencyRUB/enabled.txt" "$GAME/$MODS/NewCurrencyRUB/enabled.txt_"
        echo "old mod NewCurrencyRUB switched off (enabled.txt renamed to enabled.txt_)"
    fi
    for f in "$GAME/$PAKS"/NewCurrencyRUB_Niagara_P.*; do
        [ -f "$f" ] || continue
        mkdir -p "$GAME/../NewCurrency-legacy"
        mv "$f" "$GAME/../NewCurrency-legacy/"
        echo "old $(basename "$f") moved to NewCurrency-legacy next to the game folder"
    done
    echo "deployed into $GAME"
fi
